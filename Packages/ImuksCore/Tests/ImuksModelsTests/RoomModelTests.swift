import Foundation
@testable import ImuksData
import ImuksDemo
import ImuksRichText
import Testing

@testable import ImuksModels

@MainActor
struct RoomModelTests {
    private let server = DemoServer()

    private func eventually(_ condition: () async -> Bool, at location: SourceLocation = #_sourceLocation) async {
        for _ in 0..<500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Didn't happen within 5 s", sourceLocation: location)
    }

    /// Opens a demo room, and leaves when `body` is done.
    private func open(_ id: String, _ body: (RoomModel) async throws -> Void) async throws {
        let app = AppModel(accounts: try await DemoServer.accounts(signedIn: true, on: server))
        let running = Task { await app.run() }
        defer { running.cancel() }
        await app.activate()
        await eventually { app.account?.status == .live && app.account?.rooms.isComplete == true }
        let room = RoomModel(roomID: "!\(id):example.org", account: try #require(app.account))
        let following = Task { await room.run() }
        defer { following.cancel() }
        await eventually { room.phase == .ready }
        try await body(room)
    }

    private func messages(_ room: RoomModel) -> [MessageItem] {
        room.rows.compactMap { if case .message(let message) = $0.item { message } else { nil } }
    }

    @Test func aRoomOpensOnItsNewestMessagesWithTheirTextParsed() async throws {
        try await open("garden") { room in
            #expect(room.summary?.name == "Community Garden")
            let newest = try #require(room.rows.first)
            #expect(newest.item.eventID == "$garden")
            guard case .paragraph(let text) = newest.blocks.first else { return #expect(Bool(false)) }
            #expect(text.runs.first?.attributes.style == .bold)
            await eventually { messages(room).contains { $0.sender.userName == "Tomás" } }
            let reply = try #require(room.rows.first { $0.item.eventID == "$garden-2" })
            guard case .message(let message) = reply.item else { return #expect(Bool(false)) }
            #expect(message.reply?.eventID == "$garden-1")
            #expect(Set(messages(room).flatMap(\.readBy).map(\.name)) == ["Mei", "Tomás"])
        }
    }

    @Test func historyLoadsBeforeWhatsThere() async throws {
        try await open("garden") { room in
            let before = room.rows.compactMap(\.item.eventID)
            await room.loadOlder()
            let after = room.rows.compactMap(\.item.eventID)
            #expect(after.count > before.count + 40)
            #expect(Array(after.prefix(before.count)) == before)
            for _ in 0..<5 { await room.loadOlder() }
            #expect(!room.hasOlder)
            #expect(room.rows.last?.item.eventID == nil) // the day it all began
            #expect(Set(room.rows.map(\.id)).count == room.rows.count)
        }
    }

    @Test func newMessagesAreMarkedOffAndReadOnlyWhenSeen() async throws {
        try await open("garden") { room in
            #expect(room.newMessages == 7)
            let line = try #require(room.rows.firstIndex { $0.item == .unread })
            #expect(room.rows[..<line].compactMap(\.item.eventID).count == 7)
            #expect(server.marked.withLock(\.self).isEmpty)
            room.isReading = true
            await eventually { server.marked.withLock(\.self) == ["$garden"] }
            // Once is enough, and the line stays while the room is open.
            room.isReading = false
            room.isReading = true
            await room.loadOlder()
            #expect(server.marked.withLock(\.self) == ["$garden"])
            #expect(room.rows.contains { $0.item == .unread })
            await room.revealUnread()
            #expect(room.scrollTarget?.row == "unread")
            #expect(room.newMessages == 0)
        }
    }

    @Test func nothingNewMeansNoLine() async throws {
        try await open("climb") { room in
            #expect(room.newMessages == 0)
            #expect(!room.rows.contains { $0.item == .unread })
        }
    }

    @Test func jumpingLoadsHistoryUntilTheMessageIsFound() async throws {
        try await open("garden") { room in
            #expect(!room.rows.contains { $0.item.eventID == "$garden-old20" })
            let jump = Task { await room.reveal("$garden-old20") }
            await eventually { room.highlighted != nil }
            #expect(room.rows.first { $0.id == room.scrollTarget?.row }?.item.eventID == "$garden-old20")
            jump.cancel()
            await room.reveal("$nowhere")
            #expect(room.isOutOfReach)
        }
    }

    @Test func theUnreadLineGoesByTimeAndNeverFirst() {
        func hidden(_ time: Int64) -> TimelineItem {
            .hidden(
                HiddenItem(
                    rowID: time, eventID: "$\(time)", sender: SenderLabel(userID: "@a:x", userName: "a"), isMine: false,
                    type: "x", timestamp: time, reactions: [], isSoftFailed: false
                )
            )
        }
        let day = TimelineItem.day(Date(timeIntervalSince1970: 0))
        func marked(_ items: [TimelineItem], _ time: Int64) -> [TimelineItem] {
            var items = items
            items.markUnread(after: time)
            return items
        }
        #expect(marked([day, hidden(1), hidden(3)], 2) == [day, hidden(1), .unread, hidden(3)])
        #expect(marked([day, hidden(1), day, hidden(3)], 1) == [day, hidden(1), .unread, day, hidden(3)])
        #expect(marked([day, hidden(3)], 2) == [day, hidden(3)])
        #expect(marked([day, hidden(1)], 2) == [day, hidden(1)])
    }
}
