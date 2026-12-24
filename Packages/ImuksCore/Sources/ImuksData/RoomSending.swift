import Foundation
import GomuksProtocol
import ImuksDatabase

/// The message a new one answers.
public struct ReplyTarget: Sendable, Equatable {
    public var eventID: String
    /// Who wrote it: they're told.
    public var sender: String
    /// The thread it's in, by its root: the answer goes there too.
    public var thread: String?

    public init(eventID: String, sender: String, thread: String? = nil) {
        self.eventID = eventID
        self.sender = sender
        self.thread = thread
    }
}

/// A picture ready to be sent.
public struct Photo: Sendable, Equatable, Identifiable {
    public let id: UUID
    public var data: Data
    public var mimeType: String
    public var name: String
    public var width: Int
    public var height: Int

    public init(data: Data, mimeType: String, name: String, width: Int, height: Int) {
        id = UUID()
        self.data = data
        self.mimeType = mimeType
        self.name = name
        self.width = width
        self.height = height
    }
}

/// Sending in a room. All but typing goes through the outbox: once it returns, it's kept until it's sent. Texts are
/// what was typed, markdown and `/me` included: gomuks makes the message.
extension AccountGraph {
    public func send(_ text: String, in roomID: String, replyingTo reply: ReplyTarget? = nil) async throws {
        let params = Self.message(text, in: roomID, reply: reply)
        try await outbox.enqueue(Outbox.sendMessage, params, in: roomID)
    }

    public func send(
        _ photo: Photo, caption: String, in roomID: String, encrypted: Bool, replyingTo reply: ReplyTarget? = nil
    ) async throws {
        var params = Self.message(caption, in: roomID, reply: reply)
        params["base_content"] = [
            "msgtype": "m.image", "body": .string(photo.name), "filename": .string(photo.name),
            "info": [
                "mimetype": .string(photo.mimeType), "size": .int(Int64(photo.data.count)),
                "w": .int(Int64(photo.width)), "h": .int(Int64(photo.height)),
            ],
        ]
        try await outbox.enqueue(
            Outbox.sendMessage, params, in: roomID, file: photo.data, encryptsFile: encrypted
        )
    }

    /// Changes one of our messages. `content` is what a file's message says now: `text` is then its caption.
    public func edit(_ eventID: String, to text: String, content: JSONObject? = nil, in roomID: String) async throws {
        var params = Self.message(text, in: roomID)
        params["relates_to"] = ["rel_type": "m.replace", "event_id": .string(eventID)]
        if let content {
            // The old caption, and what belonged to that message only.
            let old = [
                "body", "format", "formatted_body", "m.mentions", "m.relates_to", "m.new_content",
                "com.beeper.linkpreviews",
            ]
            let kept = content.filter { !old.contains($0.key) }
            var base = kept
            // Without a caption, the body is the file's name.
            let name = content["filename"] ?? content["body"] ?? ""
            let isGallery = EventContent.galleryTypes.contains(content["msgtype"]?.string ?? "")
            base["body"] = isGallery ? "" : name
            if !isGallery { base["filename"] = name }
            params["base_content"] = .object(base)
            // gomuks drops what it doesn't know from the one, not from the other.
            params["extra"] = .object(kept)
        }
        try await outbox.enqueue(Outbox.sendMessage, params, in: roomID)
    }

    public func react(_ key: String, to eventID: String, in roomID: String) async throws {
        let content: JSONValue = [
            "m.relates_to": ["rel_type": "m.annotation", "event_id": .string(eventID), "key": .string(key)]
        ]
        let params: JSONObject = ["room_id": .string(roomID), "type": "m.reaction", "content": content]
        try await outbox.enqueue(Outbox.sendEvent, params, in: roomID)
    }

    /// Deletes a message for everyone, or takes a reaction back.
    public func redact(_ eventID: String, in roomID: String) async throws {
        // It never left.
        if eventID.hasPrefix(OutboxEntry.eventIDPrefix) {
            return try await outbox.discard(String(eventID.dropFirst(OutboxEntry.eventIDPrefix.count)))
        }
        // gomuks hasn't got it to the homeserver yet: there's nothing to delete there.
        guard eventID.hasPrefix("$") else { return }
        let params: JSONObject = ["room_id": .string(roomID), "event_id": .string(eventID)]
        try await outbox.enqueue(Outbox.redactEvent, params, in: roomID)
    }

    /// The user chose to try again.
    public func resend(_ unsent: Unsent) async throws {
        switch unsent {
        case .here(let localID): try await outbox.resend(localID)
        case .atGomuks(let transactionID):
            let result = await exec.write("resend_event", ["transaction_id": .string(transactionID)])
            if case .ok(let event) = result, let echo = try? Event(json: event) { await timelines.addLocalEcho(echo) }
        }
    }

    /// Says we're typing, for this long from now; 0 says we've stopped.
    public func setTyping(_ milliseconds: Int, in roomID: String) async {
        _ = await exec.once("set_typing", ["room_id": .string(roomID), "timeout": .int(Int64(milliseconds))], nil)
    }

    private static func message(_ text: String, in roomID: String, reply: ReplyTarget? = nil) -> JSONObject {
        var params: JSONObject = ["room_id": .string(roomID), "text": .string(text)]
        if let reply {
            var relation: JSONObject = ["m.in_reply_to": ["event_id": .string(reply.eventID)]]
            if let thread = reply.thread {
                relation["rel_type"] = "m.thread"
                relation["event_id"] = .string(thread)
                relation["is_falling_back"] = false
            }
            params["relates_to"] = .object(relation)
            params["mentions"] = ["user_ids": [.string(reply.sender)]]
        }
        return params
    }

    /// Whether the room lets this user post. True when that can't be found out: the homeserver has the last word.
    public func canSend(as userID: String, in roomID: String, encrypted: Bool) async -> Bool {
        let keys = ["m.room.power_levels", "m.room.create"].map { type -> JSONValue in
            ["room_id": .string(roomID), "type": .string(type), "state_key": ""]
        }
        guard case .ok(let found) = await exec.read("get_specific_room_state", ["keys": .array(keys)]) else { return true }
        let events = (found.array ?? []).compactMap { try? Event(json: $0) }
        guard let levels = events.first(where: { $0.type == "m.room.power_levels" })?.content else { return true }
        // From room version 12 on, those who made the room outrank everyone, and aren't in the list.
        if let create = events.first(where: { $0.type == "m.room.create" }),
            Int(create.content["room_version"]?.string ?? "1") ?? 0 >= 12,
            create.sender == userID || create.content["additional_creators"]?.array?.contains(.string(userID)) == true
        { return true }
        let needed =
            levels["events"]?[encrypted ? "m.room.encrypted" : "m.room.message"]?.int ?? levels["events_default"]?.int ?? 0
        return levels["users"]?[userID]?.int ?? levels["users_default"]?.int ?? 0 >= needed
    }
}
