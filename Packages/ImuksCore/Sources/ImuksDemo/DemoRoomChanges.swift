import GomuksProtocol

/// What's been sent in the demo rooms.
struct DemoRoomChanges {
    private var nextRow: Int64 = 50_000_000
    /// Messages sent, and those changed since.
    private var events: [String: JSONObject] = [:]

    /// The local echo to answer with, and what sync then brings. nil for what leaves no trace.
    mutating func carryOut(
        _ command: String, _ params: JSONValue, in data: DemoData, now: Int64
    ) -> (echo: JSONValue, events: [JSONObject])? {
        guard let roomID = params["room_id"]?.string else { return nil }
        func event(_ id: String) -> JSONObject? { events[id] ?? data.event(id, in: roomID) }
        if command == "redact_event" {
            guard let id = params["event_id"]?.string, var target = event(id) else { return nil }
            target["redacted_by"] = "$gone"
            events[id] = target
            var changed = [target]
            if let relation = target["content"]?["m.relates_to"], let key = relation["key"]?.string,
                let reactedID = relation["event_id"]?.string, var reacted = event(reactedID)
            {
                count(-1, of: key, by: id, on: &reacted)
                events[reactedID] = reacted
                changed.append(reacted)
            }
            return (["event_id": "$gone"], changed)
        }
        var content = params["content"]?.object ?? params["base_content"]?.object ?? ["msgtype": "m.text"]
        if command == "send_message" {
            if let text = params["text"]?.string, !text.isEmpty { content["body"] = .string(text) }
            if let relation = params["relates_to"] {
                if relation["rel_type"]?.string == "m.replace" { content["m.new_content"] = .object(content) }
                content["m.relates_to"] = relation
            }
        } else if command != "send_event" {
            return nil
        }
        nextRow += 1
        let id = "$sent\(nextRow)"
        var new: JSONObject = [
            "rowid": .int(nextRow), "room_id": .string(roomID), "event_id": .string("~hicli-\(nextRow)"),
            "sender": .string(DemoData.me), "type": params["type"] ?? "m.room.message", "timestamp": .int(now),
            "content": .object(content), "send_error": "not sent",
            "local_content": ["edit_source": params["text"] ?? ""],
        ]
        let echo = new
        new["event_id"] = .string(id)
        new["send_error"] = nil
        new["timeline_rowid"] = .int(nextRow)
        var changed: [JSONObject] = []
        if let relation = content["m.relates_to"], let type = relation["rel_type"]?.string,
            let targetID = relation["event_id"]?.string, var target = event(targetID)
        {
            new["relation_type"] = .string(type)
            new["relates_to"] = .string(targetID)
            if type == "m.replace" { target["last_edit_rowid"] = .int(nextRow) }
            if type == "m.annotation", let key = relation["key"]?.string { count(1, of: key, by: id, on: &target) }
            events[targetID] = target
            changed.append(target)
        }
        events[id] = new
        return (.object(echo), changed + [new])
    }

    private func count(_ change: Int64, of key: String, by id: String, on event: inout JSONObject) {
        var counts = event["reactions"]?.object ?? [:]
        counts[key] = .int((counts[key]?.int64 ?? 0) + change)
        event["reactions"] = .object(counts)
        event["own_reactions"] = change > 0 ? [key: [.string(id)]] : [:]
    }
}
