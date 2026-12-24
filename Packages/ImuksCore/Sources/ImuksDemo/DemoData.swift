import GomuksProtocol

enum DemoData {
    static let me = "@robin:example.org"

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

    private static func userID(_ name: String) -> String {
        "@\(name.split(separator: " ")[0].lowercased()):example.org"
    }

    static func stream(now: Int64) -> [JSONValue] {
        var synced: JSONObject = [:]
        for (index, room) in rooms.enumerated() {
            let id = "!\(room.id):example.org"
            let row = Int64(index * 10 + 1)
            let sender = userID(room.sender)
            let time = now - room.minutesAgo * 60_000
            var local: JSONObject = ["preview_text": .string(room.text)]
            var content: JSONObject = ["msgtype": "m.text", "body": .string(room.text)]
            if let html = room.html {
                local["sanitized_html"] = .string(html)
                content["format"] = "org.matrix.custom.html"
                content["formatted_body"] = .string(html)
            }
            var meta: JSONObject = [
                "room_id": .string(id), "name": .string(room.name), "name_quality": 3,
                "preview_event_rowid": .int(row), "sorting_timestamp": .int(time),
                "unread_messages": .int(Int64(room.messages)), "unread_notifications": .int(Int64(room.notifications)),
                "unread_highlights": .int(Int64(room.highlights)),
            ]
            if room.dm { meta["dm_user_id"] = .string(userID(room.name)) }
            synced[id] = [
                "meta": .object(meta),
                "events": [
                    [
                        "rowid": .int(row), "timeline_rowid": .int(row), "room_id": .string(id),
                        "event_id": .string("$\(room.id)"), "sender": .string(sender), "type": .string(room.type),
                        "timestamp": .int(time), "content": .object(content), "local_content": .object(local),
                    ],
                    [
                        "rowid": .int(row + 1), "room_id": .string(id), "event_id": .string("$\(room.id)-member"),
                        "sender": .string(sender), "type": "m.room.member", "state_key": .string(sender),
                        "content": ["membership": "join", "displayname": .string(room.sender)],
                    ],
                ],
                "state": ["m.room.member": .object([sender: .int(row + 1)])],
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
            frame("run_id", 0, ["run_id": "demo", "listener_id": 1]),
            frame(
                "client_state", 0,
                ["is_logged_in": true, "is_verified": true, "user_id": .string(me), "device_id": "DEMO", "displayname": "Robin"]
            ),
            frame(
                "sync_complete", -1,
                [
                    "server_timestamp": .int(now), "clear_state": true, "rooms": .object(synced),
                    "space_edges": .object(edges),
                    "top_level_spaces": .array(spaces.map { .string("!\($0.id):example.org") }),
                ]
            ),
            frame("init_complete", 0, [:]),
        ]
    }

    private static func frame(_ command: String, _ id: Int64, _ data: JSONValue) -> JSONValue {
        ["command": .string(command), "request_id": .int(id), "data": data]
    }
}
