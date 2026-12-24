import Foundation
import GomuksProtocol
import Testing

@testable import ImuksData

/// Ported from xmuks.
final class TimelineItemBuilderTests {
    private static let start: Int64 = 1_790_000_000_000 // 2026-09-21 14:13 UTC
    private var row: Int64 = 0

    private func event(
        _ content: JSONObject = ["msgtype": "m.text", "body": "hi"], from sender: String = "@bob:x",
        type: String = "m.room.message", state: String? = nil, at offset: Int64 = 0,
        _ change: (inout Event) -> Void = { _ in }
    ) -> Event {
        row += 1
        var event = Event(rowID: row, roomID: "!r", eventID: "$e\(row)", sender: sender, type: type)
        event.timelineRowID = row
        event.stateKey = state
        event.timestamp = Self.start + offset
        event.content = content
        change(&event)
        return event
    }

    private func reaction(to event: Event, _ key: String, from sender: String) -> Event {
        self.event(
            ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(event.eventID), "key": .string(key)]],
            from: sender, type: "m.reaction"
        )
    }

    private func reply(to eventID: String) -> Event {
        event(["msgtype": "m.text", "body": "re", "m.relates_to": ["m.in_reply_to": ["event_id": .string(eventID)]]])
    }

    private func snapshot(_ events: [Event], extra: [Event] = [], receipts: [Receipt] = []) -> TimelineSnapshot {
        var snapshot = TimelineSnapshot(roomID: "!r")
        snapshot.events = events
        for event in events + extra { snapshot.eventsByRowID[event.rowID] = event }
        snapshot.receiptsByEventID = Dictionary(grouping: receipts, by: \.eventID)
        return snapshot
    }

    private func build(
        _ events: [Event], extra: [Event] = [], receipts: [Receipt] = [], members: [String: MemberProfile] = [:],
        _ set: (inout TimelineOptions) -> Void = { _ in }
    ) -> [TimelineItem] {
        var options = TimelineOptions()
        set(&options)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return TimelineItemBuilder(me: "@me:x", options: options, calendar: calendar)
            .build(snapshot(events, extra: extra, receipts: receipts), members: members)
    }

    private func messages(_ items: [TimelineItem]) -> [MessageItem] {
        items.compactMap { if case .message(let item) = $0 { item } else { nil } }
    }

    private func changes(_ items: [TimelineItem]) -> [StateChangeItem] {
        items.compactMap { if case .stateChange(let item) = $0 { item } else { nil } }
    }

    private func hidden(_ items: [TimelineItem]) -> [HiddenItem] {
        items.compactMap { if case .hidden(let item) = $0 { item } else { nil } }
    }

    // MARK: What shows

    @Test func reactionsEditsAndRedactionsShowOnlyAsHiddenEvents() {
        let message = event()
        let events = [
            message, reaction(to: message, "👍", from: "@me:x"),
            event(["msgtype": "m.text", "body": "* x"]) { $0.relationType = "m.replace" },
            event([:], type: "m.room.redaction"), event([:], type: "com.beeper.message_send_status"),
        ]
        let items = build(events)
        #expect(messages(items).map(\.eventID) == [message.eventID])
        #expect(
            hidden(items).map(\.type)
                == ["m.reaction", "m.room.message", "m.room.redaction", "com.beeper.message_send_status"]
        )
        #expect(hidden(items)[0].isMine)
        #expect(hidden(build(events) { $0.showsHidden = false }).isEmpty)
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func messagesGroupBySenderAndProfileWithinFiveMinutesAndDaysAreSeparated() {
        let minute: Int64 = 60_000
        let items = build([
            event(), event(at: minute), event(at: 10 * minute),
            event(["msgtype": "m.text", "body": "b", "m.per_message_profile": ["id": "other"]], at: 11 * minute),
            event(at: 1440 * minute),
        ])
        #expect(messages(items).map(\.isFirstInGroup) == [true, false, true, true, true])
        #expect(messages(items).map(\.isLastInGroup) == [false, true, true, true, true])
        let days = items.filter { if case .day = $0 { true } else { false } }
        #expect(days == [.day(Date(timeIntervalSince1970: 1_789_948_800)), .day(Date(timeIntervalSince1970: 1_790_035_200))])
        #expect(items.first == days.first)
    }

    @Test func midnightStartsANewDayAndEndsTheGroup() {
        let midnight: Int64 = 1_790_035_200_000 - Self.start
        let items = build([event(at: midnight - 1), event(at: midnight)])
        #expect(items.count == 4)
        #expect(messages(items).map(\.isFirstInGroup) == [true, true])
    }

    @Test func anEmoteStandsAlone() {
        let shown = messages(
            build([event(), event(["msgtype": "m.emote", "body": "waves"], at: 1000), event(at: 2000)])
        )
        #expect(shown.allSatisfy { $0.isFirstInGroup && $0.isLastInGroup })
        #expect(shown.map(\.isEmote) == [false, true, false])
    }

    @Test func whatPreferencesLeaveOutIsAsIfItWereNotThere() {
        let join: JSONObject = ["membership": "join"]
        let renamed: JSONObject = ["membership": "join", "displayname": "Annie"]
        let items = build([
            event(),
            event(join, from: "@ann:x", type: "m.room.member", state: "@ann:x", at: 1000),
            event([:], at: 2000) { $0.redactedBy = "$x" },
            event(renamed, from: "@ann:x", type: "m.room.member", state: "@ann:x", at: 3000) {
                $0.unsigned = ["prev_content": .object(join)]
            },
            event(at: 4000),
        ]) {
            $0.showsRedacted = false
            $0.showsMembership = false
            $0.showsProfileChanges = false
            $0.showsDays = false
        }
        #expect(items.count == 2)
        #expect(messages(items).map(\.isFirstInGroup) == [true, false])
        #expect(messages(items).map(\.isLastInGroup) == [false, true])
    }

    // MARK: Content

    @Test func anEditedMessageShowsItsLatestContent() {
        let edit = event([
            "msgtype": "m.text", "body": "* fixed",
            "m.new_content": ["msgtype": "m.text", "body": "fixed", "m.mentions": ["user_ids": ["@me:x"]]],
        ]) {
            $0.relationType = "m.replace"
            $0.localContent = LocalContent()
            $0.localContent?.sanitizedHTML = "<b>fixed</b>"
        }
        let original = event(["msgtype": "m.text", "body": "fxied"]) { $0.lastEditRowID = edit.rowID }
        let answer = reply(to: original.eventID)
        let shown = messages(build([original, answer], extra: [edit]))
        #expect(shown[0].content == .text(FormattedText(body: "fixed", html: "<b>fixed</b>")))
        #expect(shown[0].isEdited)
        #expect(shown[0].mentionsMe)
        #expect(shown[1].reply?.content == .text(FormattedText(body: "fixed", html: "<b>fixed</b>")))
    }

    @Test func sanitisedHTMLWinsThenTheSendersThenPlain() {
        let formatted: JSONObject = [
            "msgtype": "m.text", "body": "x", "format": "org.matrix.custom.html", "formatted_body": "<i>raw</i>",
        ]
        let shown = messages(
            build([
                event(formatted) {
                    $0.localContent = LocalContent()
                    $0.localContent?.sanitizedHTML = "<i>clean</i>"
                    $0.localContent?.wasPlaintext = true
                },
                event(formatted), event(),
            ])
        )
        #expect(
            shown.map(\.content) == [
                .text(FormattedText(body: "x", html: "<i>clean</i>", isPlain: true)),
                .text(FormattedText(body: "x", html: "<i>raw</i>")), .text(FormattedText(body: "hi")),
            ]
        )
    }

    @Test func mediaRedactionsUndecryptableAndUnknown() {
        let shown = messages(
            build([
                event([
                    "msgtype": "m.image", "body": "look at this", "filename": "cat.jpg", "file": ["url": "mxc://x/enc"],
                    "info": ["w": 800, "h": 600, "mimetype": "image/jpeg", "xyz.amorgan.blurhash": "LEHV"],
                ]),
                event { $0.redactedBy = "$r" },
                event(["algorithm": "m.megolm.v1.aes-sha2"], type: "m.room.encrypted") { $0.decryptionError = "no session" },
                event(["msgtype": "org.example.odd", "body": "fallback"]),
                event(["msgtype": "org.example.odd"]),
                event(["msgtype": "m.image", "body": "tracker.png", "url": "https://evil.example/x.png"]),
                event(["body": "Lunch?\n1. Yes"], type: "org.matrix.msc3381.poll.start"),
            ])
        ).map(\.content)
        let media = Media(
            mxc: "mxc://x/enc", isEncrypted: true, mimeType: "image/jpeg", width: 800, height: 600, blurhash: "LEHV",
            name: "cat.jpg"
        )
        #expect(shown[0] == .image(media, caption: FormattedText(body: "look at this")))
        #expect(shown[1] == .redacted)
        #expect(shown[2] == .undecryptable(reason: "no session"))
        #expect(shown[3] == .text(FormattedText(body: "fallback")))
        #expect(shown[4] == .unsupported(type: "org.example.odd", body: nil))
        #expect(shown[5] == .unsupported(type: "m.image", body: "tracker.png"))
        #expect(shown[6] == .text(FormattedText(body: "Lunch?\n1. Yes")))
    }

    @Test func galleriesKeepTheirItemsInOrderWithTheirKeys() throws {
        let gallery = event([
            "msgtype": "dm.filament.gallery", "body": "holiday",
            "itemtypes": [
                ["itemtype": "m.image", "body": "a.jpg", "url": "mxc://x/a", "info": ["thumbnail_url": "mxc://x/at"]],
                [
                    "itemtype": "m.video", "body": "b.mp4",
                    "file": ["url": "mxc://x/b", "key": ["k": "K"], "iv": "IV", "hashes": ["sha256": "H"]],
                ],
                ["itemtype": "m.unknown", "body": "?"], ["itemtype": "m.file", "body": "c.pdf", "url": "mxc://x/c"],
            ],
        ])
        let empty = event(["msgtype": "m.gallery", "body": "", "itemtypes": []])
        let shown = messages(build([gallery, empty]))
        guard case .gallery(let items, let caption) = shown[0].content else { throw CancellationError() }
        #expect(items.compactMap(\.media?.mxc) == ["mxc://x/a", "mxc://x/b", "mxc://x/c"])
        #expect(items[0].media?.thumbnail == "mxc://x/at")
        #expect(items[1].media?.keys == Media.Keys(key: "K", iv: "IV", sha256: "H"))
        #expect(caption?.body == "holiday")
        #expect(shown[1].content == .unsupported(type: "m.gallery", body: nil))
    }

    @Test func voiceMessagesScaleTheirWaveformToTheLoudest() {
        let voice = event([
            "msgtype": "m.audio", "body": "v.ogg", "url": "mxc://x/v", "info": ["duration": 1500],
            "org.matrix.msc1767.audio": ["waveform": [0, 128, 256]], "org.matrix.msc3245.voice": [:],
        ])
        guard case .audio(let audio) = messages(build([voice]))[0].content else { return #expect(Bool(false)) }
        #expect(audio.waveform == [0, 0.5, 1])
        #expect(audio.durationMs == 1500)
        #expect(audio.isVoice)
    }

    @Test func linkPreviewsNeedMoreThanTheirLink() {
        let message = event([
            "msgtype": "m.text", "body": "x",
            "com.beeper.linkpreviews": [
                ["matched_url": "https://a.org", "og:title": "A", "og:image": "mxc://x/i", "og:image:width": 10],
                ["matched_url": "https://b.org"], ["matched_url": "https://c.org", "og:image": "https://c.org/track.png"],
            ],
        ])
        let previews = messages(build([message]))[0].linkPreviews
        #expect(previews.map(\.url) == ["https://a.org"])
        #expect(previews[0].image?.width == 10)
        #expect(messages(build([message]) { $0.showsLinkPreviews = false })[0].linkPreviews.isEmpty)
    }

    // MARK: People

    @Test func namesComeFromTheMessageThenTheRoomThenTheID() {
        let shown = messages(
            build(
                [
                    event([
                        "msgtype": "m.text", "body": "a",
                        "com.beeper.per_message_profile": ["id": "cat", "displayname": "Cat", "avatar_url": "mxc://x/cat"],
                    ]),
                    event(at: 1), event(from: "@stranger:x", at: 2),
                ],
                members: ["@bob:x": MemberProfile(displayName: "Bob", avatar: "mxc://x/bob")]
            )
        )
        #expect(shown.map(\.sender.shownName) == ["Cat", "Bob", "stranger"])
        #expect(shown.map(\.sender.userName) == ["Bob", "Bob", "stranger"])
        #expect(shown.map(\.avatar) == ["mxc://x/cat", "mxc://x/bob", nil])
    }

    @Test func memberEventsInTheTimelineAreNewerThanTheMemberList() {
        let joined = event(["membership": "join", "displayname": "New"], type: "m.room.member", state: "@bob:x")
        let shown = messages(build([joined, event()], members: ["@bob:x": MemberProfile(displayName: "Old")]))
        #expect(shown[0].sender.userName == "New")
    }

    @Test func aMessageMentionsUsByNameAsTheRoomOrByAKeywordNeverOurOwn() {
        func mentioning(_ mentions: JSONValue, from sender: String = "@bob:x") -> Event {
            event(["msgtype": "m.text", "body": "x", "m.mentions": mentions], from: sender)
        }
        let shown = messages(
            build([
                mentioning(["user_ids": ["@me:x"]]), mentioning(["room": true]), mentioning(["user_ids": ["@ann:x"]]),
                event(), mentioning(["room": true], from: "@me:x"), event { $0.unreadType = 0b0110 },
                event { $0.unreadType = 0b0010 },
            ])
        )
        #expect(shown.map(\.mentionsMe) == [true, true, false, false, false, true, false])
    }

    @Test func reactionsAreSortedOursMarkedAndGoneOnesLeftOut() {
        let message = event { $0.reactions = ["👍": 1, "mxc://x/parrot": 3, "🎉": 1, "🔵": 0] }
        let mine = reaction(to: message, "👍", from: "@me:x")
        let reactions = messages(build([message, mine]))[0].reactions
        #expect(reactions.map(\.key) == ["mxc://x/parrot", "🎉", "👍"])
        #expect(reactions.map(\.myEventID) == [nil, nil, mine.eventID])
        #expect(reactions[0].isImage)
    }

    // MARK: Receipts

    private func read(_ event: Event, by user: String, at timestamp: Int64, thread: String? = nil) -> Receipt {
        Receipt(userID: user, receiptType: "m.read", eventID: event.eventID, timestamp: timestamp, threadID: thread)
    }

    @Test func aReceiptOnSomethingUnseenCountsForTheMessageBeforeOncePerPerson() {
        let (first, second) = (event(), event())
        let after = reaction(to: second, "👍", from: "@ann:x")
        let receipts = [
            read(first, by: "@ann:x", at: 1), read(after, by: "@cat:x", at: 2), read(after, by: "@dan:x", at: 3),
            read(after, by: "@me:x", at: 4), read(second, by: "@bob:x", at: 5), read(first, by: "@cat:x", at: 9, thread: "main"),
            read(second, by: "@eve:x", at: 6, thread: "$thread"),
        ]
        for showsHidden in [true, false] {
            let shown = messages(build([first, second, after], receipts: receipts) { $0.showsHidden = showsHidden })
            #expect(shown.map { $0.readBy.map(\.userID) } == [["@ann:x"], ["@dan:x", "@cat:x"]])
        }
        #expect(messages(build([first], receipts: receipts) { $0.showsReceipts = false })[0].readBy.isEmpty)
    }

    /// xmuks loses these: the receipt sits on a join that a preference leaves out.
    @Test func aReceiptOnAChangeLeftOutIsNotLost() {
        let message = event()
        let join = event(["membership": "join"], from: "@ann:x", type: "m.room.member", state: "@ann:x")
        let receipts = [read(join, by: "@cat:x", at: 1)]
        #expect(changes(build([message, join], receipts: receipts))[0].readBy.map(\.userID) == ["@cat:x"])
        let quiet = build([message, join], receipts: receipts) { $0.showsMembership = false }
        #expect(messages(quiet)[0].readBy.map(\.userID) == ["@cat:x"])
    }

    // MARK: Replies and threads

    @Test func repliesShowTheOriginalOrThatItIsNotLoaded() {
        let original = event(["msgtype": "m.text", "body": "question?"], from: "@ann:x")
        let shown = messages(build([reply(to: original.eventID), reply(to: "$gone")], extra: [original]))
        #expect(shown[0].reply?.sender?.shownName == "ann")
        #expect(shown[0].reply?.content == .text(FormattedText(body: "question?")))
        #expect(shown[1].reply == ReplyPreview(eventID: "$gone"))
    }

    @Test func aReplyToSomethingWithoutTextSaysWhatItWas() {
        let originals = [
            reaction(to: event(), "👍", from: "@bob:x"),
            event(["membership": "join"], from: "@ann:x", type: "m.room.member", state: "@ann:x"),
            event(["pinned": ["$x"]], type: "m.room.pinned_events", state: ""),
            event([:], type: "m.room.power_levels", state: ""), event([:], type: "org.example.thing"),
            event { $0.redactedBy = "$r" }, event([:], type: "m.room.encrypted"),
            event(["msgtype": "m.file", "body": "a.pdf", "url": "mxc://x/a"]),
        ]
        let shown = messages(build(originals.map { reply(to: $0.eventID) }, extra: originals)).map(\.reply?.content)
        #expect(
            shown.dropLast() == [
                .reaction("👍"), .change(.joined), .pinsChanged, .permissionsChanged, .other(type: "org.example.thing"),
                .redacted, .undecryptable,
            ]
        )
        guard case .media(let file) = shown.last else { return #expect(Bool(false)) }
        #expect(file.media?.name == "a.pdf")
    }

    @Test func threadsCountTheirMessagesAndFallbackRepliesAreNotReplies() {
        let root = event { $0.unsigned = ["m.relations": ["m.thread": ["count": 1]]] }
        func inThread(fallback: JSONValue) -> Event {
            event([
                "msgtype": "m.text", "body": "t",
                "m.relates_to": [
                    "rel_type": "m.thread", "event_id": .string(root.eventID), "is_falling_back": fallback,
                    "m.in_reply_to": ["event_id": .string(root.eventID)],
                ],
            ]) {
                $0.relationType = "m.thread"
                $0.relatesTo = root.eventID
            }
        }
        let shown = messages(build([root, inThread(fallback: true), inThread(fallback: false)]))
        #expect(shown.map(\.threadReplies) == [2, 0, 0])
        #expect(shown.map(\.thread?.eventID) == [nil, root.eventID, root.eventID])
        #expect(shown.map(\.reply?.eventID) == [nil, nil, root.eventID])
    }

    // MARK: Changes

    @Test func membershipChanges() {
        func member(_ content: JSONObject, by sender: String, was: JSONValue? = nil) -> Event {
            event(content, from: sender, type: "m.room.member", state: "@ann:x") {
                if let was { $0.unsigned = ["prev_content": was] }
            }
        }
        let ann: JSONObject = ["membership": "join", "displayname": "Ann", "avatar_url": "mxc://x/1"]
        let annie: JSONObject = ["membership": "join", "displayname": "Annie", "avatar_url": "mxc://x/1"]
        let items = build([
            member(ann, by: "@ann:x"), member(annie, by: "@ann:x", was: .object(ann)),
            member(annie, by: "@ann:x", was: .object(annie)),
            member(["membership": "leave", "reason": "spam"], by: "@mod:x", was: .object(annie)),
            member(["membership": "ban"], by: "@mod:x"),
            member(["membership": "leave"], by: "@mod:x", was: ["membership": "ban"]),
            member(["membership": "invite"], by: "@mod:x"), member(["membership": "leave"], by: "@ann:x"),
        ])
        #expect(
            changes(items).map(\.change) == [
                .joined, .profile(name: .init(old: "Ann", new: "Annie"), avatar: nil), .kicked("Annie", reason: "spam"),
                .banned("Annie", reason: nil), .unbanned("Annie"), .invited("Annie"), .left,
            ]
        )
        #expect(hidden(items).count == 1, "a join that changed nothing")
    }

    @Test func roomChanges() {
        let items = build([
            event(["name": "Den"], type: "m.room.name", state: ""),
            event(["replacement_room": "!new", "body": "moved"], type: "m.room.tombstone", state: ""),
            event([:], type: "m.room.encryption", state: ""),
            event(["name": "not state"], type: "m.room.name"),
        ])
        #expect(changes(items).map(\.change) == [.roomName("Den"), .replaced(room: "!new", message: "moved"), .encryptionEnabled])
    }

    // MARK: Ours

    @Test func whereASendStands() {
        let shown = messages(
            build([
                event(from: "@me:x") { $0.eventID = "~txn"; $0.sendError = "not sent" },
                event(from: "@me:x") { $0.sendError = "not sent" },
                event(from: "@me:x") { $0.eventID = "~txn2"; $0.sendError = "M_FORBIDDEN" },
                event(from: "@me:x") { $0.pending = true },
            ])
        )
        #expect(shown.map(\.sendState) == [.sending, .sent, .failed("M_FORBIDDEN"), .sending])
    }

    @Test func onlyOurOwnTextAndCaptionsAreEditable() {
        let image: JSONObject = ["msgtype": "m.image", "body": "x.png", "url": "mxc://x/y"]
        let shown = messages(
            build([
                event(["msgtype": "m.emote", "body": "waves"], from: "@me:x") {
                    $0.localContent = LocalContent()
                    $0.localContent?.editSource = "/me waves"
                },
                event(from: "@me:x"), event(image, from: "@me:x"),
                event(["msgtype": "m.file", "body": "notes", "filename": "a.pdf", "url": "mxc://x/f"], from: "@me:x"),
                event(["msgtype": "m.audio", "body": "x.ogg", "url": "mxc://x/z"], from: "@me:x"),
                event(from: "@me:x") { $0.redactedBy = "$r" }, event(), event(image),
            ])
        )
        #expect(shown.map(\.editSource) == ["/me waves", "hi", "", "notes", nil, nil, nil, nil])
    }

    @Test func softFailedEventsAreMarked() {
        let shown = messages(build([event { $0.unsigned = ["io.element.synapse.soft_failed": true] }, event()]))
        #expect(shown.map(\.isSoftFailed) == [true, false])
    }
}
