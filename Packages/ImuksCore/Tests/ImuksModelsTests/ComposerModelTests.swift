import Foundation
import GomuksProtocol
import ImuksDatabase
import Testing

@testable import ImuksData
@testable import ImuksDemo
@testable import ImuksModels

@MainActor
struct ComposerModelTests {
    private let server = DemoServer()

    private func eventually(_ condition: () async -> Bool, at location: SourceLocation = #_sourceLocation) async {
        for _ in 0..<500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Didn't happen within 5 s", sourceLocation: location)
    }

    private func open(_ id: String = "garden", _ body: (RoomModel, AccountModel) async throws -> Void) async throws {
        let app = AppModel(accounts: try await DemoServer.accounts(signedIn: true, on: server))
        let running = Task { await app.run() }
        defer { running.cancel() }
        await app.activate()
        await eventually { app.account?.status == .live && app.account?.rooms.isComplete == true }
        let account = try #require(app.account)
        let room = RoomModel(roomID: "!\(id):example.org", account: account)
        let following = Task { await room.run() }
        defer { following.cancel() }
        await eventually { room.phase == .ready }
        try await body(room, account)
    }

    private func newest(_ room: RoomModel) -> MessageItem? {
        if case .message(let message) = room.rows.first?.item { message } else { nil }
    }

    private func body(_ message: MessageItem?) -> String? { message?.content.text?.body }

    private func sent(_ command: String) -> [JSONValue] {
        server.received.withLock { $0.filter { $0.command == command }.map(\.params) }
    }

    @Test func aMessageShowsAtOnceAndKeepsItsRowAsItGoesOut() async throws {
        try await open { room, account in
            room.composer.text = "  On my way  "
            room.send()
            #expect(room.composer.text.isEmpty)
            await eventually { body(newest(room)) == "On my way" }
            let row = try #require(room.rows.first?.id)
            #expect(newest(room)?.sendState == .sending)
            #expect(room.scrollTarget?.row == row)
            var ids: Set<String> = []
            await eventually {
                ids.insert(room.rows.first?.id ?? "")
                #expect(room.rows.count { body($0.message) == "On my way" } == 1)
                return newest(room)?.sendState == .sent
            }
            #expect(ids == [row])
            #expect(newest(room)?.isAtServer == true)
            #expect(try await account.graph.outboxDatabase.entries(in: room.roomID).isEmpty)
            #expect(sent("send_message").count == 1)
        }
    }

    @Test func messagesGoInTheOrderTheyWereWritten() async throws {
        try await open { room, _ in
            for number in 1...5 {
                room.composer.text = "\(number)"
                room.send()
            }
            await eventually { sent("send_message").count == 5 }
            #expect(sent("send_message").map { $0["text"]?.string } == ["1", "2", "3", "4", "5"])
        }
    }

    @Test func aReplyNamesWhatItAnswersAndTellsItsAuthor() async throws {
        try await open { room, _ in
            await eventually { newest(room)?.sender.userName == "Priya" }
            room.reply(to: try #require(newest(room)))
            guard case .reply(let quote) = room.composer.mode else { return #expect(Bool(false)) }
            #expect(quote.senderName == "Priya")
            #expect(quote.text == "Saturday at 10, bring gloves")
            room.composer.text = "I'll be there"
            room.send()
            #expect(room.composer.mode == .new)
            await eventually { newest(room)?.reply?.eventID == "$garden" }
            await eventually { !sent("send_message").isEmpty }
            let params = sent("send_message")[0]
            #expect(params["relates_to"] == ["m.in_reply_to": ["event_id": "$garden"]])
            #expect(params["mentions"] == ["user_ids": ["@priya:example.org"]])
        }
    }

    @Test func anEditShowsOnItsMessageAndGivesTheDraftBack() async throws {
        try await open { room, _ in
            let mine = try #require(room.message("$garden-10"))
            room.composer.text = "half a thought"
            room.edit(mine)
            #expect(room.composer.text == "Count me in for lunch too")
            room.composer.text = "Count me out"
            room.send()
            #expect(room.composer.text == "half a thought")
            await eventually { body(room.message("$garden-10")) == "Count me out" }
            // Never back to the old text on the way, nor a message of its own.
            await eventually {
                #expect(body(room.message("$garden-10")) == "Count me out")
                return room.message("$garden-10")?.sendState == .sent
            }
            #expect(room.message("$garden-10")?.isEdited == true)
            #expect(newest(room)?.eventID == "$garden")
            #expect(sent("send_message")[0]["relates_to"] == ["rel_type": "m.replace", "event_id": "$garden-10"])
            // Changing nothing sends nothing.
            room.edit(try #require(room.message("$garden-10")))
            room.send()
            #expect(!room.composer.isEditing)
            #expect(sent("send_message").count == 1)
        }
    }

    @Test func aReactionCountsAtOnceAndCanBeTakenBack() async throws {
        try await open { room, _ in
            @MainActor func thumbs() -> Reaction? { room.message("$garden-6")?.reactions.first { $0.key == "👍" } }
            #expect(thumbs()?.count == 4)
            var counts: [Int] = []
            @MainActor func follow(until done: @MainActor () -> Bool) async {
                await eventually {
                    if let count = thumbs()?.count, counts.last != count { counts.append(count) }
                    return done()
                }
            }
            room.toggle("👍", on: try #require(room.message("$garden-6")))
            await follow { thumbs()?.myEventID?.hasPrefix("$") == true }
            room.toggle("👍", on: try #require(room.message("$garden-6")))
            await follow { thumbs()?.isMine == false }
            await eventually { sent("redact_event").count == 1 }
            for _ in 0..<40 { await follow { true }; try await Task.sleep(for: .milliseconds(10)) }
            #expect(counts.drop { $0 == 4 }.elementsEqual([5, 4]), "\(counts)")
        }
    }

    @Test func deletingShowsAtOnce() async throws {
        try await open { room, _ in
            room.delete(try #require(room.message("$garden-10")))
            await eventually { room.message("$garden-10")?.content == .redacted }
            await eventually { sent("redact_event").count == 1 }
        }
    }

    @Test func whatIsRefusedSaysSoAndCanBeForgotten() async throws {
        try await open { room, _ in
            room.composer.text = DemoServer.refused
            room.send()
            await eventually { newest(room)?.sendState == .failed("You can't say that") }
            guard case .here(let localID) = newest(room)?.unsent else { return #expect(Bool(false)) }
            room.resend(.here(localID))
            await eventually { sent("send_message").count == 2 }
            await eventually { newest(room)?.sendState == .failed("You can't say that") }
            room.discard(localID)
            await eventually { newest(room)?.eventID == "$garden" }
        }
    }

    @Test func aPhotoIsUploadedThenSentWithItsCaption() async throws {
        try await open { room, account in
            let photo = Photo(data: Data([1, 2, 3]), mimeType: "image/jpeg", name: "pond.jpg", width: 900, height: 600)
            room.composer.add(photo)
            room.composer.text = "The pond"
            room.send()
            await eventually { newest(room)?.content.media?.name == "pond.jpg" }
            #expect(body(newest(room)) == "The pond")
            // Shown from our own copy until it's up, and never fetched back.
            await eventually { newest(room)?.sendState == .sent }
            let media = try #require(newest(room)?.content.media)
            #expect(media.mxc == "mxc://example.org/sent0")
            #expect(!media.isEncrypted)
            #expect(try await account.graph.media.data(.file(media)) == photo.data)
            #expect(sent("send_message")[0]["base_content"]?["url"]?.string == media.mxc)
            #expect(try await account.graph.outboxDatabase.files().isEmpty)
        }
    }

    @Test func severalPhotosComeBeforeTheirText() async throws {
        try await open { room, _ in
            for name in ["a.jpg", "b.jpg"] {
                room.composer.add(Photo(data: Data([1]), mimeType: "image/jpeg", name: name, width: 1, height: 1))
            }
            room.composer.text = "Both of them"
            room.send()
            await eventually { sent("send_message").count == 3 }
            #expect(sent("send_message").map { $0["text"]?.string } == ["", "", "Both of them"])
            #expect(sent("send_message").map { $0["base_content"]?["body"]?.string } == ["a.jpg", "b.jpg", nil])
        }
    }

    @Test func aNewCaptionKeepsTheFile() async throws {
        try await open { room, _ in
            room.composer.add(Photo(data: Data([1]), mimeType: "image/jpeg", name: "a.jpg", width: 1, height: 1))
            room.send()
            await eventually { newest(room)?.content.media != nil && newest(room)?.isAtServer == true }
            room.edit(try #require(newest(room)))
            #expect(room.composer.mode == .edit(eventID: newest(room)!.eventID, isCaption: true))
            #expect(room.composer.text.isEmpty)
            room.composer.text = "Now with words"
            room.send()
            await eventually { body(newest(room)) == "Now with words" && newest(room)?.sendState == .sent }
            #expect(newest(room)?.content.media?.mxc == "mxc://example.org/sent0")
        }
    }

    @Test func aDraftAndItsReplyComeBack() async throws {
        try await open { room, account in
            await eventually { newest(room)?.sender.userName == "Priya" }
            room.reply(to: try #require(newest(room)))
            room.composer.text = "Not quite done"
            await room.leave()
            let again = RoomModel(roomID: room.roomID, account: account)
            let following = Task { await again.run() }
            defer { following.cancel() }
            await eventually { again.composer.text == "Not quite done" }
            guard case .reply(let quote) = again.composer.mode else { return #expect(Bool(false)) }
            #expect(quote.eventID == "$garden")
            again.send()
            await again.leave()
            #expect(try await account.graph.outboxDatabase.draft(in: room.roomID) == nil)
        }
    }

    @Test func typingIsSaidOnceInAWhileAndTakenBack() async throws {
        try await open { room, _ in
            for text in ["H", "He", "Hel"] { room.composer.text = text }
            await eventually { sent("set_typing").count == 1 }
            room.composer.text = ""
            await eventually { sent("set_typing").count == 2 }
            #expect(sent("set_typing").map { $0["timeout"]?.int } == [10_000, 0])
        }
    }

    @Test func commandsWeCannotDoAreNotSentAsMessages() {
        #expect(!ComposerModel.isSendable("/join #room:example.org"))
        #expect(!ComposerModel.isSendable("/me"))
        #expect(ComposerModel.isSendable("/me waves"))
        #expect(ComposerModel.isSendable("//not a command"))
        #expect(ComposerModel.isSendable("and/or"))
    }

    @Test func aRoomForReadingOnlySaysSo() async throws {
        try await open("radio") { room, _ in await eventually { !room.canPost } }
        try await open("garden") { room, _ in #expect(room.canPost) }
    }

    @Test func emojiAreFoundByName() {
        let catalog = EmojiCatalog.shared
        #expect(catalog.search("red heart").map(\.id) == ["❤️"])
        #expect(catalog.search("tomato").map(\.id) == ["🍅"])
        let all = catalog.groups.flatMap(\.emoji).map(\.id)
        #expect(Set(all).count == all.count)
        #expect(all.count > 600)
    }
}
