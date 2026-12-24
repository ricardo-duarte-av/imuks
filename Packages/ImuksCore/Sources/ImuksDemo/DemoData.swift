import GomuksProtocol

struct DemoData {
    static let me = "@robin:example.org"

    /// Room ID → its timeline, oldest first.
    private let timelines: [String: [JSONObject]]
    private let now: Int64

    init(now: Int64) {
        self.now = now
        timelines = Dictionary(
            uniqueKeysWithValues: Self.rooms.enumerated().map { index, room in
                ("!\(room.id):example.org", Self.timeline(room, base: Int64(index + 1) * 100_000, now: now))
            }
        )
    }

    func page(of roomID: String, before: Int64, limit: Int) -> JSONValue {
        let all = timelines[roomID] ?? []
        let older = before == 0 ? all : all.filter { ($0["timeline_rowid"]?.int64 ?? 0) < before }
        let page = older.suffix(limit)
        var out: JSONObject = [
            "events": .array(page.reversed().map(JSONValue.object)), "has_more": .bool(page.count < older.count),
        ]
        if roomID == "!garden:example.org", before == 0 {
            let read = page.dropLast(3).last?["event_id"]?.string ?? ""
            out["receipts"] = [
                read: .array(
                    ["@mei:example.org", "@tomás:example.org"].map {
                        ["user_id": .string($0), "receipt_type": "m.read", "event_id": .string(read), "timestamp": .int(now)]
                    }
                )
            ]
        }
        return .object(out)
    }

    func members(_ keys: [JSONValue]) -> JSONValue {
        .array(
            keys.enumerated().compactMap { index, key in
                // The one room where only a few may write.
                if key["type"]?.string == "m.room.power_levels", key["room_id"]?.string == "!radio:example.org" {
                    return [
                        "rowid": 90_999_999, "room_id": "!radio:example.org", "event_id": "$levels",
                        "sender": "@jonas:example.org", "type": "m.room.power_levels", "state_key": "",
                        "content": ["events_default": 50],
                    ]
                }
                guard let userID = key["state_key"]?.string, let roomID = key["room_id"]?.string,
                    let name = Self.names[userID]
                else { return nil }
                return [
                    "rowid": .int(90_000_000 + Int64(index)), "room_id": .string(roomID), "event_id": .string("$m\(index)"),
                    "sender": .string(userID), "type": "m.room.member", "state_key": .string(userID),
                    "content": ["membership": "join", "displayname": .string(name)],
                ]
            }
        )
    }

    private static let names: [String: String] = Dictionary(
        (rooms.map(\.sender) + ["Priya", "Mei", "Tomás", "Robin"]).map { (userID($0), $0) }, uniquingKeysWith: { $1 }
    )

    /// Older messages to scroll through, a conversation with a bit of everything where there's one, then the
    /// message that the room list shows.
    private static func timeline(_ room: DemoRoom, base: Int64, now: Int64) -> [JSONObject] {
        let last = now - room.minutesAgo * 60_000
        let script = room.id == "garden" ? DemoScript.garden : []
        let filler = room.id == "garden" ? 140 : 12
        var out: [JSONObject] = []
        func add(_ line: DemoScript.Line, id: String, at time: Int64) {
            let row = base + Int64(out.count) + 1
            var event: JSONObject = [
                "rowid": .int(row), "timeline_rowid": .int(row), "room_id": .string("!\(room.id):example.org"),
                "event_id": .string("$\(id)"), "sender": .string(userID(line.sender)), "type": .string(line.type),
                "timestamp": .int(time), "content": .object(line.content), "local_content": .object(line.local),
            ]
            event.merge(line.extra) { $1 }
            out.append(event)
        }
        let people = room.dm ? [room.name, "Robin"] : ["Priya", "Mei", "Robin", "Tomás"]
        for number in 0..<filler {
            let line = DemoScript.Line.text(people[number / 2 % people.count], DemoScript.small[number % DemoScript.small.count])
            add(line, id: "\(room.id)-old\(number)", at: last - day * 60_000 - Int64(filler - number) * 600_000)
        }
        for (index, line) in script.enumerated() {
            add(line, id: "\(room.id)-\(index)", at: last - Int64(script.count - index) * 100_000)
        }
        var final = DemoScript.Line.text(room.sender, room.text, html: room.html)
        final.type = room.type
        if room.type == "m.sticker" {
            final.content = ["body": "Waving", "url": "mxc://example.org/sticker", "info": ["w": 256, "h": 256]]
        }
        add(final, id: room.id, at: last)
        return out
    }

    private struct DemoRoom {
        var id: String
        var name: String
        var minutesAgo: Int64
        var sender: String
        var text: String
        var html: String?
        var type = "m.room.message"
        var dm = false
        var messages = 0
        var notifications = 0
        var highlights = 0
    }

    private static let day: Int64 = 24 * 60

    private static let rooms: [DemoRoom] = [
        .init(id: "garden", name: "Community Garden", minutesAgo: 2, sender: "Priya", text: "**Saturday** at 10, bring gloves", html: "<strong>Saturday</strong> at 10, bring gloves", messages: 7, notifications: 3, highlights: 1),
        .init(id: "sam", name: "Sam Okafor", minutesAgo: 9, sender: "Sam Okafor", text: "Did you get the tickets?", dm: true, messages: 2, notifications: 2),
        .init(id: "book", name: "Book Club", minutesAgo: 34, sender: "Mei", text: "I didn't see that ending coming at all, and I've read it twice now", messages: 12),
        .init(id: "robinfam", name: "Family", minutesAgo: 71, sender: "Robin", text: "On my way, ten minutes"),
        .init(id: "swift", name: "Swift Developers", minutesAgo: 150, sender: "Jonas", text: "Try `swift test` first", html: "Try <code>swift test</code> first"),
        .init(id: "lena", name: "Lena Fischer", minutesAgo: 260, sender: "Lena Fischer", text: "", type: "m.sticker", dm: true),
        .init(id: "climb", name: "Climbing on Thursdays", minutesAgo: day + 40, sender: "Ana", text: "Wall's booked 🧗"),
        .init(id: "secret", name: "Surprise Party", minutesAgo: day + 300, sender: "Mei", text: "", type: "m.room.encrypted"),
        .init(id: "photo", name: "Photography", minutesAgo: 2 * day, sender: "Tomás", text: "Golden hour from the bridge"),
        .init(id: "omar", name: "Omar", minutesAgo: 3 * day, sender: "Robin", text: "Thanks again for the lift!", dm: true),
        .init(id: "board", name: "Board Games", minutesAgo: 5 * day, sender: "Ana", text: "Who has the expansion?"),
        .init(id: "cook", name: "Cooking Without a Recipe", minutesAgo: 12 * day, sender: "Priya", text: "More garlic"),
        .init(id: "radio", name: "Local Radio", minutesAgo: 40 * day, sender: "Jonas", text: "New schedule is up"),
        .init(id: "bikes", name: "Bike Repair", minutesAgo: 400 * day, sender: "Tomás", text: "It was the bottom bracket"),
    ]

    static func userID(_ name: String) -> String {
        "@\(name.split(separator: " ")[0].lowercased()):example.org"
    }

    func event(_ eventID: String, in roomID: String) -> JSONObject? {
        timelines[roomID]?.first { $0["event_id"]?.string == eventID }
    }

    /// New in a room: those with a place in its timeline, and those that only changed.
    static func live(_ roomID: String, _ events: [JSONObject], frame: Int64) -> JSONValue {
        let rows = events.compactMap { event -> JSONValue? in
            guard let row = event["timeline_rowid"], row.int64 != 0 else { return nil }
            return ["timeline_rowid": row, "event_rowid": event["rowid"] ?? 0]
        }
        return Self.frame(
            "sync_complete", frame,
            ["rooms": [roomID: ["events": .array(events.map(JSONValue.object)), "timeline": .array(rows)]]]
        )
    }

    func stream() -> [JSONValue] {
        var synced: JSONObject = [:]
        for (index, room) in Self.rooms.enumerated() {
            let id = "!\(room.id):example.org"
            let timeline = timelines[id] ?? []
            guard let last = timeline.last else { continue }
            let member = Int64(index + 1) * 100_000 + 90_000
            let sender = Self.userID(room.sender)
            var preview = last
            preview["local_content"] = .object(
                (last["local_content"]?.object ?? [:]).merging(["preview_text": .string(room.text)]) { $1 }
            )
            var meta: JSONObject = [
                "room_id": .string(id), "name": .string(room.name), "name_quality": 3,
                "preview_event_rowid": last["rowid"] ?? 0, "sorting_timestamp": last["timestamp"] ?? 0,
                "unread_messages": .int(Int64(room.messages)), "unread_notifications": .int(Int64(room.notifications)),
                "unread_highlights": .int(Int64(room.highlights)),
            ]
            if room.dm { meta["dm_user_id"] = .string(Self.userID(room.name)) }
            let read = timeline.dropLast(room.messages).last?["event_id"] ?? ""
            synced[id] = [
                "meta": .object(meta),
                "events": [
                    .object(preview),
                    [
                        "rowid": .int(member), "room_id": .string(id), "event_id": .string("$\(room.id)-member"),
                        "sender": .string(sender), "type": "m.room.member", "state_key": .string(sender),
                        "content": ["membership": "join", "displayname": .string(room.sender)],
                    ],
                ],
                "state": ["m.room.member": .object([sender: .int(member)])],
                "account_data": ["m.fully_read": ["type": "m.fully_read", "content": ["event_id": read]]],
            ]
        }
        let spaces: [(id: String, name: String, rooms: [String])] = [
            ("neighbourhood", "Neighbourhood", ["garden", "book", "board", "radio"]),
            ("hobbies", "Hobbies", ["climb", "photo", "cook", "bikes", "swift"]),
        ]
        var edges: JSONObject = [:]
        for space in spaces {
            let id = "!\(space.id):example.org"
            synced[id] = [
                "meta": ["room_id": .string(id), "name": .string(space.name), "creation_content": ["type": "m.space"]]
            ]
            edges[id] = .array(space.rooms.map { ["child_id": .string("!\($0):example.org")] })
        }
        return [
            Self.frame("run_id", 0, ["run_id": "demo", "listener_id": 1]),
            Self.frame(
                "client_state", 0,
                ["is_logged_in": true, "is_verified": true, "user_id": .string(Self.me), "device_id": "DEMO", "displayname": "Robin"]
            ),
            Self.frame(
                "sync_complete", -1,
                [
                    "server_timestamp": .int(now), "clear_state": true, "rooms": .object(synced),
                    "space_edges": .object(edges),
                    "top_level_spaces": .array(spaces.map { .string("!\($0.id):example.org") }),
                ]
            ),
            Self.frame("init_complete", 0, [:]),
        ]
    }

    private static func frame(_ command: String, _ id: Int64, _ data: JSONValue) -> JSONValue {
        ["command": .string(command), "request_id": .int(id), "data": data]
    }
}
