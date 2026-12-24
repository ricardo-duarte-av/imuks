import GRDB
import GomuksProtocol
import ImuksDatabase

/// How far a room had been read, and how many messages came after.
public struct UnreadMarker: Sendable, Equatable {
    public var eventID: String
    public var count: Int
}

/// What an open room needs besides its timeline.
extension AccountGraph {
    /// nil when nothing's unread.
    public func unreadMarker(in roomID: String) async -> UnreadMarker? {
        let found = try? await cache.writer.read { db -> (Int, String)? in
            guard let count = try Int.fetchOne(db, sql: "SELECT unreadMessages FROM rooms WHERE roomID = ?", arguments: [roomID]),
                count > 0,
                let read = try String.fetchOne(
                    db, sql: "SELECT content FROM account_data WHERE roomID = ? AND type = 'm.fully_read'",
                    arguments: [roomID]
                )
            else { return nil }
            return (count, read)
        }
        guard let (count, read) = found ?? nil, let eventID = try? JSONValue(parsing: read)["event_id"]?.string else {
            return nil
        }
        return UnreadMarker(eventID: eventID, count: count)
    }

    /// The members we know. They may be out of date: a catch-up only brings those the room list needs.
    public func cachedMembers(of roomID: String) async -> [String: MemberProfile] {
        let rows = try? await cache.writer.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT s.stateKey, e.content FROM room_state s JOIN events e ON e.rowID = s.eventRowID
                    WHERE s.roomID = ? AND s.type = 'm.room.member'
                    """,
                arguments: [roomID]
            )
            .map { ($0["stateKey"] as String, $0["content"] as String) }
        }
        return Dictionary(
            (rows ?? []).compactMap { id, content in
                (try? JSONValue(parsing: content)).map { (id, MemberProfile(member: $0)) }
            },
            uniquingKeysWith: { $1 }
        )
    }

    /// These members as gomuks has them now, without those it doesn't know. nil if it couldn't be asked.
    public func fetchMembers(_ userIDs: [String], of roomID: String) async -> [String: MemberProfile]? {
        var out: [String: MemberProfile] = [:]
        for start in stride(from: 0, to: userIDs.count, by: 100) {
            let keys = userIDs[start..<min(start + 100, userIDs.count)].map { userID -> JSONValue in
                ["room_id": .string(roomID), "type": "m.room.member", "state_key": .string(userID)]
            }
            guard case .ok(let events) = await exec.read("get_specific_room_state", ["keys": .array(keys)]) else {
                return nil
            }
            for event in (events.array ?? []).compactMap({ try? Event(json: $0) }) {
                if let userID = event.stateKey { out[userID] = MemberProfile(member: .object(event.effectiveContent)) }
            }
        }
        return out
    }

    /// Read up to this event, which the room's other members can see. False if gomuks couldn't be told.
    public func markRead(_ eventID: String, in roomID: String) async -> Bool {
        let params: JSONObject = [
            "room_id": .string(roomID), "event_id": .string(eventID), "receipt_type": "m.read",
        ]
        if case .ok = await exec.write("mark_read", params) { return true }
        return false
    }
}

extension MemberProfile {
    init(member content: JSONValue) {
        self.init(displayName: content["displayname"]?.string, avatar: content["avatar_url"]?.string)
    }
}
