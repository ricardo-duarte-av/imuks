import GomuksProtocol
import ImuksDatabase

/// What we've sent shows at once: from the outbox, then from gomuks' local echo, until sync brings the
/// homeserver's word on it.
extension TimelineSnapshot {
    private mutating func change(_ eventID: String, _ body: (inout Event) -> Void) {
        guard var event = eventsByRowID.values.first(where: { $0.eventID == eventID }) else { return }
        body(&event)
        eventsByRowID[event.rowID] = event
        if let index = events.lastIndex(where: { $0.rowID == event.rowID }) { events[index] = event }
    }

    /// What an edit or a reaction of ours does to its target. Nothing if the target already has it.
    mutating func applyRelation(of event: Event) {
        let relation = event.effectiveContent["m.relates_to"]
        guard let target = relation?["event_id"]?.string else { return }
        if relation?["rel_type"]?.string == "m.replace" {
            change(target) { $0.lastEditRowID = event.rowID }
        } else if event.effectiveType == "m.reaction", event.sendError == nil || event.sendError == "not sent",
            let key = relation?["key"]?.string
        {
            change(target) {
                guard $0.ownReactions[key, default: []].isEmpty else { return }
                $0.ownReactions[key] = [event.eventID]
                $0.reactions = ($0.reactions ?? [:]).merging([key: 1], uniquingKeysWith: +)
            }
        }
    }

    /// Nothing if we've been told of it already.
    mutating func applyRedaction(of eventID: String) {
        let event = eventsByRowID.values.first { $0.eventID == eventID }
        guard event?.redactedBy == nil else { return }
        change(eventID) { $0.redactedBy = "~" }
        // Ours: its target counts it, whether or not we hold the reaction itself.
        let target =
            event?.effectiveContent["m.relates_to"]?["event_id"]?.string
            ?? eventsByRowID.values.first { $0.ownReactions.values.contains { $0.contains(eventID) } }?.eventID
        guard let target else { return }
        change(target) {
            let key =
                $0.ownReactions.first { $0.value.contains(eventID) }?.key
                ?? event?.effectiveContent["m.relates_to"]?["key"]?.string
            guard let key, let count = $0.reactions?[key] else { return }
            $0.ownReactions[key]?.removeAll { $0 == eventID }
            $0.reactions?[key] = count - 1
        }
    }

    /// With what's in the outbox for this room, oldest first.
    public func adding(_ entries: [OutboxEntry], me: String?) -> TimelineSnapshot {
        guard let me, !entries.isEmpty else { return self }
        var out = self
        // One gomuks has just accepted is here already, for as long as it takes to delete its entry.
        let accepted = Set(keys.values)
        for (index, entry) in entries.enumerated() where !accepted.contains(entry.localID) {
            guard let params = (try? JSONValue(parsing: entry.params))?.object else { continue }
            if entry.command == Outbox.redactEvent {
                if entry.state == .queued, let target = params["event_id"]?.string { out.applyRedaction(of: target) }
                continue
            }
            // Far below gomuks' own stand-ins, which are times.
            var event = Event(
                rowID: Int64.min + Int64(index), roomID: roomID, eventID: OutboxEntry.eventIDPrefix + entry.localID,
                sender: me, type: "m.room.message"
            )
            event.timestamp = entry.createdAt
            if entry.command == Outbox.sendEvent {
                event.type = params["type"]?.string ?? ""
                event.content = params["content"]?.object ?? [:]
                if entry.state == .queued { out.applyRelation(of: event) }
                continue
            }
            let content = Self.content(params)
            event.content = content
            event.relationType = content["m.relates_to"]?["rel_type"]?.string
            event.relatesTo = content["m.relates_to"]?["event_id"]?.string
            var local = LocalContent()
            local.editSource = params["text"]?.string
            local.bigEmoji = content["body"]?.string?.isBigEmoji ?? false
            event.localContent = local
            out.unsent[event.rowID] = entry
            out.keys[event.rowID] = entry.localID
            if event.relationType == "m.replace" {
                var new = content
                new["m.relates_to"] = nil
                event.content["m.new_content"] = .object(new)
                out.eventsByRowID[event.rowID] = event
                out.applyRelation(of: event)
            } else {
                out.eventsByRowID[event.rowID] = event
                out.events.append(event)
            }
        }
        return out
    }

    /// `send_message`'s parameters as the message they'll become. gomuks renders the markdown.
    private static func content(_ params: JSONObject) -> JSONObject {
        var content = params["base_content"]?.object ?? ["msgtype": "m.text"]
        if var text = params["text"]?.string, !text.isEmpty {
            for (prefix, type) in [("/me ", "m.emote"), ("/notice ", "m.notice")] where text.hasPrefix(prefix) {
                text.removeFirst(prefix.count)
                content["msgtype"] = .string(type)
            }
            if text.hasPrefix("//") { text.removeFirst() }
            content["body"] = .string(text)
        }
        content["m.relates_to"] = params["relates_to"]
        return content
    }
}

extension OutboxEntry {
    /// What an unsent message goes by where an event ID is asked for.
    static let eventIDPrefix = "~outbox-"
}

extension String {
    /// Nothing but a few emoji.
    fileprivate var isBigEmoji: Bool {
        let shown = filter { !$0.isWhitespace }
        return !shown.isEmpty && shown.count <= 8
            && shown.allSatisfy { character in
                let scalars = character.unicodeScalars
                return scalars.first.map { $0.properties.isEmojiPresentation } == true
                    || (scalars.count > 1 && scalars.first?.properties.isEmoji == true && scalars.contains("\u{FE0F}"))
            }
    }
}
