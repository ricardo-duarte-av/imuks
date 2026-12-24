import GomuksProtocol

/// What's said in the demo rooms.
enum DemoScript {
    struct Line {
        var sender: String
        var content: JSONObject = [:]
        var type = "m.room.message"
        var local: JSONObject = [:]
        var extra: JSONObject = [:]

        static func text(_ sender: String, _ body: String, html: String? = nil) -> Line {
            var line = Line(sender: sender, content: ["msgtype": "m.text", "body": .string(body)])
            if let html {
                line.content["format"] = "org.matrix.custom.html"
                line.content["formatted_body"] = .string(html)
                line.local["sanitized_html"] = .string(html)
            }
            return line
        }

        func replying(to index: Int) -> Line {
            var line = self
            line.content["m.relates_to"] = ["m.in_reply_to": ["event_id": .string("$garden-\(index)")]]
            return line
        }

        func with(_ reactions: JSONObject) -> Line {
            var line = self
            line.extra["reactions"] = .object(reactions)
            return line
        }
    }

    static let small = [
        "Morning!", "The new benches are in", "Has anyone watered the beans?", "Did it before work", "Thanks 🙏",
        "Rain from Thursday, apparently, so we should get the soil turned before then if we can manage it",
        "I can bring the wheelbarrow", "Perfect", "See you there", "The gate code changed, ask me in person",
    ]

    /// New from the eighth from the end on: see `DemoData.rooms`.
    static let garden: [Line] = [
        .text("Tomás", "Look what came up overnight"),
        Line(
            sender: "Tomás",
            content: [
                "msgtype": "m.image", "body": "Bed four, this morning", "filename": "beds.jpg",
                "url": "mxc://example.org/beds", "info": ["w": 900, "h": 600, "mimetype": "image/bmp", "size": 2048],
            ]
        ).with(["🌱": 3, "😍": 1]),
        .text("Robin", "Those are the tomatoes from last year!").replying(to: 1),
        .text("Robin", "I never planted any there"),
        .text("Mei", "🍅🍅").big(),
        Line(sender: "Ana", content: ["membership": "join", "displayname": "Ana"], type: "m.room.member", extra: ["state_key": "@ana:example.org"]),
        .text(
            "Priya", "Plan for Saturday",
            html: """
                <h3>Plan for Saturday</h3><p>We need <strong>four people</strong> and <em>dry weather</em>:</p>\
                <ol><li>Turn the soil in beds 1–3</li><li>Fix the fence</li><li>Lunch, see \
                <a href="https://example.org/menu">the menu</a></li></ol>\
                <blockquote><p>Bring your own mug this time</p></blockquote>
                """
        ).with(["👍": 4]),
        .text(
            "Tomás", "The watering script is just while true; do water; done",
            html: "The watering script is just<pre><code class=\"language-sh\">while true; do\n  water --beds 1-3\n  sleep 86400\ndone</code></pre>"
        ),
        .text(
            "Mei", "Robin: the surprise is a pond",
            html: "<a href=\"https://matrix.to/#/@robin:example.org\">Robin</a>: the surprise is <span data-mx-spoiler>a pond</span>"
        ),
        .text("Robin", "A pond! Then I'm in, for as long as it takes to dig it"),
        .text("Robin", "Count me in for lunch too").with(["❤️": 2]),
        Line(sender: "Mei", content: [:], extra: ["redacted_by": "$gone"]),
        .text("Tomás", "I'll bring the good spade"),
    ]
}

extension DemoScript.Line {
    func big() -> Self {
        var line = self
        line.local["big_emoji"] = true
        return line
    }
}
