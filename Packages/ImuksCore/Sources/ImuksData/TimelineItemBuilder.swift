import Foundation
import GomuksProtocol
import ImuksDatabase

/// Turns a `TimelineSnapshot` into what the screen shows. Pure: same input, same output.
///
/// Names and avatars come from, in order: the message's own per-message profile, the sender's member event in
/// this room (those in the timeline being newer than `members`), then the sender's ID.
public struct TimelineItemBuilder: Sendable {
    /// Our user ID on this account.
    public let me: String?
    public var options: TimelineOptions
    public var calendar: Calendar

    /// Not drawn yet, but they come with a text for clients that can't.
    private static let pollTypes: Set = ["m.poll.start", "org.matrix.msc3381.poll.start"]
    private static let groupGapMs: Int64 = 5 * 60 * 1000
    /// gomuks' `unread_type` bit for an event a push rule highlighted.
    private static let highlighted = 0b0100

    public init(me: String?, options: TimelineOptions = TimelineOptions(), calendar: Calendar = .current) {
        self.me = me
        self.options = options
        self.calendar = calendar
    }

    public func build(_ snapshot: TimelineSnapshot, members: [String: MemberProfile] = [:]) -> [TimelineItem] {
        let context = Context(snapshot, members, me: me)
        // What's left out is as if it weren't there: messages around it still group, and a day of nothing
        // else gets no separator.
        var shown = snapshot.events.compactMap { event -> (event: Event, item: TimelineItem)? in
            let item = item(event, context)
            return options.shows(item) ? (event, item) : nil
        }
        if options.showsReceipts { placeReceipts(snapshot, context, &shown) }

        var out: [TimelineItem] = []
        out.reserveCapacity(shown.count + 16)
        var day: DateInterval?
        var group: (key: String, timestamp: Int64, index: Int)?
        for (event, item) in shown {
            let date = Date(timeIntervalSince1970: Double(event.timestamp) / 1000)
            // An interval holds its end, which is the next day's start.
            if day.map({ date < $0.start || date >= $0.end }) ?? true {
                day = calendar.dateInterval(of: .day, for: date)
                group = nil
                if options.showsDays, let day { out.append(.day(day.start)) }
            }
            // Emotes and state changes stand alone, and end the group around them.
            guard case .message(var message) = item, !message.isEmote else {
                group = nil
                out.append(item)
                continue
            }
            let key = "\(message.sender.userID)|\(profile(event.effectiveContent)?["id"]?.string ?? "")"
            if let group, group.key == key, message.timestamp - group.timestamp < Self.groupGapMs,
                case .message(var previous) = out[group.index]
            {
                previous.isLastInGroup = false
                out[group.index] = .message(previous)
                message.isFirstInGroup = false
            }
            group = (key, message.timestamp, out.count)
            out.append(.message(message))
        }
        return out
    }

    /// What building needs to look up, gathered once.
    private struct Context {
        let snapshot: TimelineSnapshot
        var members: [String: MemberProfile]
        var byEventID: [String: Event] = [:]
        /// Our reactions we hold: target event → key → our event.
        var myReactions: [String: [String: String]] = [:]
        /// Messages held per thread. The server's own count can be larger, or behind.
        var threadSizes: [String: Int] = [:]

        init(_ snapshot: TimelineSnapshot, _ members: [String: MemberProfile], me: String?) {
            self.snapshot = snapshot
            self.members = members
            for event in snapshot.events {
                if event.relationType == "m.thread", let root = event.relatesTo { threadSizes[root, default: 0] += 1 }
                let content = event.effectiveContent
                if event.effectiveType == "m.room.member", let user = event.stateKey,
                    content["membership"]?.string == "join"
                {
                    self.members[user] = MemberProfile(
                        displayName: content["displayname"]?.string, avatar: content["avatar_url"]?.string
                    )
                }
            }
            for event in snapshot.eventsByRowID.values {
                byEventID[event.eventID] = event
                if event.sender == me, event.effectiveType == "m.reaction", event.redactedBy == nil,
                    let relation = event.effectiveContent["m.relates_to"],
                    let target = relation["event_id"]?.string, let key = relation["key"]?.string
                {
                    myReactions[target, default: [:]][key] = event.eventID
                }
            }
        }

        func name(_ userID: String) -> String { members[userID]?.displayName.nonBlank ?? localpart(userID) }
        func avatar(_ userID: String) -> String? { members[userID]?.avatar.flatMap(EventContent.mxc) }
    }

    // MARK: Items

    private func item(_ event: Event, _ context: Context) -> TimelineItem {
        if event.relationType != "m.replace" { // an edit shows in what it edits
            if event.stateKey != nil {
                if let change = change(event, context) {
                    return .stateChange(
                        StateChangeItem(
                            rowID: event.rowID, eventID: event.eventID, sender: sender(event, nil, context),
                            avatar: context.avatar(event.sender), change: change, timestamp: event.timestamp,
                            reactions: reactions(event, context), isSoftFailed: event.isSoftFailed
                        )
                    )
                }
            } else if ["m.room.message", "m.sticker", "m.room.encrypted"].contains(event.effectiveType)
                || Self.pollTypes.contains(event.effectiveType)
            {
                return .message(message(event, context))
            }
        }
        return .hidden(
            HiddenItem(
                rowID: event.rowID, eventID: event.eventID, sender: sender(event, nil, context),
                avatar: context.avatar(event.sender), isMine: event.sender == me, type: event.effectiveType,
                timestamp: event.timestamp, reactions: reactions(event, context), isSoftFailed: event.isSoftFailed
            )
        )
    }

    private func message(_ event: Event, _ context: Context) -> MessageItem {
        let edit = event.lastEditRowID.flatMap { context.snapshot.eventsByRowID[$0] }
        let content = edit?.effectiveContent["m.new_content"]?.object ?? event.effectiveContent
        let local = (edit ?? event).localContent
        let profile = self.profile(content)
        let isRedacted = event.redactedBy != nil
        let isMine = event.sender == me
        // An edit on its way says how it's going on the message it changes.
        let sending = edit.flatMap { $0.eventID.hasPrefix("~") ? $0 : nil } ?? event
        let entry = context.snapshot.unsent[sending.rowID]
        let state = entry.map(SendState.init) ?? sending.sendState
        var unsent: Unsent?
        if state != .sent {
            unsent = entry.map { .here($0.localID) } ?? .atGomuks(String(sending.eventID.drop { $0 == "~" }))
        }
        return MessageItem(
            rowID: event.rowID,
            eventID: event.eventID,
            sender: sender(event, profile, context),
            avatar: profile?["avatar_url"]?.string.flatMap(EventContent.mxc) ?? context.avatar(event.sender),
            isMine: isMine,
            timestamp: event.timestamp,
            content: Self.messageContent(event, content, local),
            reply: isRedacted ? nil : reply(content, event, context),
            reactions: reactions(event, context),
            isEdited: edit != nil && !isRedacted,
            sendState: state,
            key: context.snapshot.keys[event.rowID],
            unsent: unsent,
            editSource: isMine && !isRedacted ? Self.editSource(content, local) : nil,
            thread: event.relationType == "m.thread" ? event.relatesTo.map { preview($0, context) } : nil,
            threadReplies: max(
                context.threadSizes[event.eventID] ?? 0,
                event.unsigned?["m.relations"]?["m.thread"]?["count"]?.int ?? 0
            ),
            linkPreviews: options.showsLinkPreviews && !isRedacted ? EventContent.linkPreviews(content) : [],
            mentionsMe: !isMine && (event.unreadType & Self.highlighted != 0 || mentionsMe(content)),
            isSoftFailed: event.isSoftFailed
        )
    }

    private static func messageContent(
        _ event: Event, _ content: JSONObject, _ local: LocalContent?
    ) -> MessageContent {
        if event.redactedBy != nil { return .redacted }
        if event.type == "m.room.encrypted", event.decrypted == nil {
            return .undecryptable(reason: event.decryptionError.nonBlank)
        }
        let body = content["body"]?.string ?? ""
        if event.effectiveType == "m.sticker" {
            return EventContent.media(content).map { .sticker($0) } ?? .unsupported(type: "m.sticker", body: body)
        }
        var text = FormattedText(
            body: body, html: html(content, local), isBigEmoji: local?.bigEmoji ?? false,
            isPlain: local?.wasPlaintext == true && local?.sanitizedHTML.nonBlank != nil
        )
        let type = content["msgtype"]?.string
        switch type {
        case "m.text": return .text(text)
        case "m.notice":
            text.kind = .notice
            return .text(text)
        case "m.emote":
            text.kind = .emote
            return .text(text)
        case "m.location": return .location(body: body, geoURI: content["geo_uri"]?.string)
        case "m.image", "m.video", "m.audio", "m.file":
            let caption = EventContent.caption(content).map { asCaption(text, $0) }
            if let media = EventContent.mediaMessage(type, content, caption: caption) { return media }
        case let type? where EventContent.galleryTypes.contains(type):
            let caption = body.isBlank ? nil : asCaption(text, body)
            if let gallery = EventContent.gallery(content, caption: caption) { return gallery }
        default:
            // One we don't know still has its text for clients like us.
            if !body.isEmpty { return .text(text) }
        }
        return .unsupported(type: type ?? event.effectiveType, body: body.isEmpty ? nil : body)
    }

    private static func asCaption(_ text: FormattedText, _ body: String) -> FormattedText {
        var caption = text
        caption.body = body
        caption.isBigEmoji = false
        return caption
    }

    /// gomuks' sanitised HTML, else the sender's own: `HTMLParser` only understands harmless parts anyway.
    private static func html(_ content: JSONObject, _ local: LocalContent?) -> String? {
        if let html = local?.sanitizedHTML.nonBlank { return html }
        return content["format"]?.string == "org.matrix.custom.html" ? content["formatted_body"]?.string.nonBlank : nil
    }

    /// nil when it can't be edited. A file without a caption has an empty one to add to.
    private static func editSource(_ content: JSONObject, _ local: LocalContent?) -> String? {
        switch content["msgtype"]?.string {
        case "m.text", "m.notice", "m.emote": local?.editSource ?? content["body"]?.string
        case "m.image", "m.video", "m.file": local?.editSource ?? EventContent.caption(content) ?? ""
        case let type? where EventContent.galleryTypes.contains(type):
            local?.editSource ?? content["body"]?.string ?? ""
        default: nil
        }
    }

    // MARK: People

    private func profile(_ content: JSONObject) -> JSONValue? {
        content["com.beeper.per_message_profile"] ?? content["m.per_message_profile"]
    }

    private func sender(_ event: Event, _ profile: JSONValue?, _ context: Context) -> SenderLabel {
        let name = profile?["displayname"]?.string.nonBlank
        return SenderLabel(
            userID: event.sender, userName: context.name(event.sender),
            profileID: name == nil ? nil : profile?["id"]?.string, profileName: name
        )
    }

    private func mentionsMe(_ content: JSONObject) -> Bool {
        guard let mentions = content["m.mentions"], let me else { return false }
        return mentions["room"]?.bool == true || mentions["user_ids"]?.array?.contains(.string(me)) == true
    }

    /// Most used first. gomuks keeps keys whose reactions are all gone, at 0.
    private func reactions(_ event: Event, _ context: Context) -> [Reaction] {
        guard let counts = event.reactions, !counts.isEmpty else { return [] }
        let mine = context.myReactions[event.eventID] ?? [:]
        return counts.filter { $0.value > 0 }
            .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { Reaction(key: $0.key, count: $0.value, myEventID: mine[$0.key] ?? event.ownReactions[$0.key]?.last) }
    }

    /// Puts each reader once, on the last message (or change) shown that they've read up to: a receipt can
    /// point at an event that shows nothing, or that was left out.
    private func placeReceipts(
        _ snapshot: TimelineSnapshot, _ context: Context, _ shown: inout [(event: Event, item: TimelineItem)]
    ) {
        guard !snapshot.receiptsByEventID.isEmpty else { return }
        var seen: Set<String> = []
        var index = shown.count - 1
        var pending: [Receipt] = []
        for event in snapshot.events.reversed() {
            let receipts = (snapshot.receiptsByEventID[event.eventID] ?? []).filter {
                $0.receiptType == "m.read" && ["", "main"].contains($0.threadID ?? "") && $0.userID != me
            }
            for receipt in receipts.sorted(by: { ($1.timestamp, $0.userID) < ($0.timestamp, $1.userID) })
            where seen.insert(receipt.userID).inserted {
                pending.append(receipt)
            }
            guard index >= 0, shown[index].event.rowID == event.rowID else { continue }
            defer { index -= 1 }
            guard !pending.isEmpty else { continue }
            let readers = pending.filter { $0.userID != event.sender }.map {
                Reader(
                    userID: $0.userID, name: context.name($0.userID), avatar: context.avatar($0.userID),
                    timestamp: $0.timestamp
                )
            }
            switch shown[index].item {
            case .message(var message):
                message.readBy = readers
                shown[index].item = .message(message)
            case .stateChange(var change):
                change.readBy = readers
                shown[index].item = .stateChange(change)
            case .hidden, .day, .unread: continue // goes to the one before
            }
            pending = []
        }
    }

    // MARK: Replies

    private func reply(_ content: JSONObject, _ event: Event, _ context: Context) -> ReplyPreview? {
        // An edit's content usually doesn't repeat it, and an encrypted event has it outside.
        let candidates = [content, event.effectiveContent, event.content]
        guard let relation = candidates.lazy.compactMap({ $0["m.relates_to"] }).first(where: { !$0.isNull }),
            // In a thread, a reply to its latest message is only there for clients without threads.
            !(relation["rel_type"]?.string == "m.thread" && relation["is_falling_back"]?.bool == true),
            let target = relation["m.in_reply_to"]?["event_id"]?.string
        else { return nil }
        return preview(target, context)
    }

    private func preview(_ eventID: String, _ context: Context) -> ReplyPreview {
        guard let event = context.byEventID[eventID] else { return ReplyPreview(eventID: eventID) }
        let edit = event.lastEditRowID.flatMap { context.snapshot.eventsByRowID[$0] }
        let content = edit?.effectiveContent["m.new_content"]?.object ?? event.effectiveContent
        return ReplyPreview(
            eventID: eventID,
            sender: sender(event, profile(content), context),
            content: previewContent(event, content, (edit ?? event).localContent, context)
        )
    }

    private func previewContent(
        _ event: Event, _ content: JSONObject, _ local: LocalContent?, _ context: Context
    ) -> ReplyPreview.Content {
        if event.stateKey == nil {
            switch Self.messageContent(event, content, local) {
            case .redacted: return .redacted
            case .undecryptable: return .undecryptable
            case .text(let text) where !text.body.isBlank || text.html != nil: return .text(text)
            case .unsupported(_, let body?) where !body.isBlank: return .text(FormattedText(body: body))
            case .unsupported, .text: break
            case let media: return .media(media)
            }
        } else if event.redactedBy != nil {
            return .redacted
        }
        switch event.effectiveType {
        case "m.reaction": return .reaction(content["m.relates_to"]?["key"]?.string)
        case "m.room.pinned_events": return .pinsChanged
        case "m.room.power_levels": return .permissionsChanged
        default: return change(event, context).map { .change($0) } ?? .other(type: event.effectiveType)
        }
    }

    // MARK: Changes

    /// nil for anything that isn't one, or that changed nothing anyone would see.
    private func change(_ event: Event, _ context: Context) -> RoomChange? {
        guard event.stateKey != nil else { return nil }
        let content = event.effectiveContent
        switch event.effectiveType {
        case "m.room.member": return memberChange(event, content, context)
        case "m.room.name": return .roomName(content["name"]?.string.nonBlank)
        case "m.room.topic": return .roomTopic(content["topic"]?.string.nonBlank)
        case "m.room.avatar": return .roomAvatar
        case "m.room.create": return .roomCreated
        case "m.room.encryption": return .encryptionEnabled
        case "m.room.tombstone":
            let room = content["replacement_room"]?.string.flatMap { $0.hasPrefix("!") ? $0 : nil }
            return .replaced(room: room, message: content["body"]?.string.nonBlank)
        default: return nil
        }
    }

    private func memberChange(_ event: Event, _ content: JSONObject, _ context: Context) -> RoomChange? {
        guard let user = event.stateKey else { return nil }
        let name = content["displayname"]?.string.nonBlank ?? context.name(user)
        let previous = event.unsigned?["prev_content"]
        let was = previous?["membership"]?.string
        let reason = content["reason"]?.string.nonBlank
        switch content["membership"]?.string {
        case "join" where was != "join": return .joined
        case "join":
            func difference(_ key: String) -> RoomChange.Difference? {
                let (old, new) = (previous?[key]?.string, content[key]?.string)
                return old == new ? nil : .init(old: old, new: new)
            }
            let (name, avatar) = (difference("displayname"), difference("avatar_url"))
            return name == nil && avatar == nil ? nil : .profile(name: name, avatar: avatar)
        case "invite": return .invited(name)
        case "leave" where event.sender == user: return .left
        case "leave" where was == "ban": return .unbanned(name)
        case "leave": return .kicked(name, reason: reason)
        case "ban": return .banned(name, reason: reason)
        default: return nil
        }
    }
}

public func localpart(_ userID: String) -> String {
    String(userID.drop { $0 == "@" }.prefix { $0 != ":" })
}

extension SendState {
    fileprivate init(_ entry: OutboxEntry) {
        switch entry.state {
        case .queued: self = .sending
        case .failed: self = .failed(entry.error ?? "")
        case .unknown: self = .unknown
        }
    }
}

extension Event {
    /// Synapse's mark on an event it soft-failed, sent only when its admin lets those through.
    fileprivate var isSoftFailed: Bool { unsigned?["io.element.synapse.soft_failed"]?.bool == true }

    /// A local echo has gomuks' own `~` ID until the homeserver gives it one. "not sent" is gomuks'
    /// placeholder while it has no result.
    fileprivate var sendState: SendState {
        if let error = sendError.nonBlank, error != "not sent" { return .failed(error) }
        return pending || eventID.hasPrefix("~") ? .sending : .sent
    }
}
