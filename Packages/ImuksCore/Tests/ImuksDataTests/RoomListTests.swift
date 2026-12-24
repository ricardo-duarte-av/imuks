import Foundation
import GomuksNetwork
import GomuksProtocol
import ImuksDatabase
import ImuksRichText
import Synchronization
import Testing

@testable import ImuksData

/// Ported from xmuks.
struct RoomListTests {
    let database: CacheDatabase
    let ingestor: SyncIngestor

    init() throws {
        database = try CacheDatabase()
        ingestor = SyncIngestor(database: database)
    }

    private func room(_ id: String, _ change: (inout Room) -> Void = { _ in }) -> SyncRoom {
        var room = SyncRoom()
        room.meta = Room(roomID: id)
        room.meta?.name = id
        change(&room.meta!)
        return room
    }

    private func apply(_ rooms: [SyncRoom], _ change: (inout SyncComplete) -> Void = { _ in }) async throws {
        var sync = SyncComplete()
        for room in rooms { sync.rooms[room.meta!.roomID] = room }
        change(&sync)
        try await ingestor.apply(GomuksFrame(command: "sync_complete", requestID: -1, event: .sync(sync)))
    }

    private func list() async throws -> RoomList { try await database.writer.read(RoomList.fetch) }

    ///  top ─┬─ sub ─┬─ a
    ///       │       └─ b
    ///       ├─ b            (reachable twice: counted once)
    ///       └─ loop ─ top   (a cycle)
    private func spaces() async throws {
        func space(_ id: String) -> SyncRoom { room(id) { $0.creationContent = ["type": "m.space"] } }
        func edges(_ children: (String, String)...) throws -> [SpaceEdge] {
            try children.map { try SpaceEdge(json: ["child_id": .string($0.0), "order": .string($0.1)]) }
        }
        let edges = try [
            "!top": edges(("!b", ""), ("!loop", ""), ("!sub", "a")), "!sub": edges(("!a", ""), ("!b", "")),
            "!loop": edges(("!top", "")),
        ]
        try await apply([
            space("!top"), space("!sub"), space("!loop"),
            room("!a") { $0.sortingTimestamp = 3; $0.unreadMessages = 2; $0.unreadNotifications = 2 },
            room("!b") { $0.sortingTimestamp = 5; $0.unreadMessages = 1; $0.unreadHighlights = 1 },
            room("!c") { $0.sortingTimestamp = 9 },
            room("!dm") { $0.sortingTimestamp = 7; $0.dmUserID = "@bob:x"; $0.unreadMessages = 4 },
        ]) {
            $0.spaceEdges = edges
            $0.topLevelSpaces = ["!top", "!notjoined"]
        }
    }

    @Test func spacesHoldTheirRoomsThroughSubspacesOnceEachDespiteCycles() async throws {
        try await spaces()
        let list = try await list()
        #expect(list.rooms(in: "!top").map(\.id) == ["!b", "!a"])
        #expect(list.subspaces(of: "!top").map(\.id) == ["!sub", "!loop"])
        #expect(list.spaces.map(\.id) == ["!top"])
        #expect(list.spaces[0].rooms == 2)
    }

    @Test func unreadCountsRooms() async throws {
        try await spaces()
        let list = try await list()
        func counts(_ unread: RoomsUnread) -> [Int] { [unread.any, unread.notifying, unread.mentioning] }
        #expect(counts(list.chatsUnread) == [3, 2, 1])
        #expect(counts(list.dmsUnread) == [1, 0, 0])
        #expect(counts(list.spacesUnread) == [2, 2, 1])
        #expect(counts(list.spaces[0].unread) == [2, 2, 1])
    }

    @Test func chatsIncludeDMsNewestFirst() async throws {
        try await spaces()
        let list = try await list()
        #expect(list.rooms.map(\.id) == ["!c", "!dm", "!b", "!a"])
        #expect(list.directMessages.map(\.id) == ["!dm"])
    }

    @Test func badges() {
        #expect(Unread().badge == nil)
        #expect(Unread(messages: 3).badge == .dot)
        #expect(Unread(isMarked: true).badge == .dot)
        #expect(Unread(messages: 3, notifications: 2).badge == .count(2))
        #expect(Unread(messages: 3, notifications: 2, highlights: 1).badge == .mention(2))
    }

    @Test func aPreviewHasItsSendersCurrentNameAndItsFormatting() async throws {
        func member(_ row: Int64, _ name: String) -> Event {
            var event = Event(rowID: row, roomID: "!r", eventID: "$\(row)", sender: "@bob:x", type: "m.room.member")
            event.stateKey = "@bob:x"
            event.content = ["displayname": .string(name)]
            return event
        }
        var message = Event(rowID: 10, roomID: "!r", eventID: "$m", sender: "@bob:x", type: "m.room.message")
        message.content = ["msgtype": "m.text", "format": "org.matrix.custom.html"]
        message.localContent = LocalContent()
        message.localContent?.previewText = "**hi**"
        message.localContent?.sanitizedHTML = "<b>hi</b>"
        var first = room("!r") { $0.previewEventRowID = 10 }
        first.events = [message, member(11, "Bob")]
        first.state = ["m.room.member": ["@bob:x": 11]]
        try await apply([first])
        var shown = try await list().rooms[0]
        #expect(shown.previewSender == "Bob")
        guard case .text(let text) = shown.preview else { return #expect(Bool(false)) }
        #expect(text.runs.map(\.text) == ["hi"])
        #expect(text.runs[0].attributes.style == .bold)

        var renamed = SyncRoom()
        renamed.events = [member(12, "Robert")]
        renamed.state = ["m.room.member": ["@bob:x": 12]]
        try await apply([]) { $0.rooms["!r"] = renamed }
        shown = try await list().rooms[0]
        #expect(shown.previewSender == "Robert")
    }

    @Test func tagsMarkFavouritesAndLowPriority() async throws {
        var tagged = room("!a")
        tagged.accountData["m.tag"] = try AccountData(json: ["type": "m.tag", "content": ["tags": ["m.favourite": [:]]]])
        try await apply([tagged, room("!b")])
        let rooms = try await list().rooms
        #expect(rooms.map(\.isFavourite) == [true, false])
        #expect(rooms.allSatisfy { !$0.isLowPriority })
    }

    @Test func observingFollowsTheSync() async throws {
        var seen = RoomList.observe(database).makeAsyncIterator()
        #expect(try await seen.next()?.isComplete == false)
        try await apply([room("!a")]) { $0.serverTimestamp = 5 }
        let next = try await seen.next()
        #expect(next?.rooms.map(\.id) == ["!a"])
        #expect(next?.isComplete == true)
    }
}

struct MediaStoreTests {
    final class Files: HTTPTransport {
        let urls = Mutex<[String]>([])
        let status = Mutex(200)
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            urls.withLock { $0.append("\(request.url)") }
            try await Task.sleep(for: .milliseconds(20))
            return HTTPResponse(status: status.withLock(\.self), body: [UInt8](repeating: 1, count: 1000))
        }
        func open(_ request: HTTPRequest) async throws -> LineResponse { throw CancellationError() }
    }

    struct Session: SessionStore {
        func credentials() -> Credentials? {
            Credentials(server: URL(string: "https://g.example.org")!, username: "u", password: "p")
        }
        func token() -> String? { "t" }
        func saveToken(_ token: String?) {}
    }

    let files = Files()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("imuks-media-\(UUID())")

    private func store(limit: Int = 1 << 20) -> MediaStore {
        MediaStore(client: GomuksClient(transport: files, store: Session()), directory: directory, limit: limit)
    }

    private var requested: [String] { files.urls.withLock(\.self) }

    @Test func aFileIsFetchedOnceEvenAcrossRestarts() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        async let first = store.data(.avatar("mxc://x.org/abc"))
        async let second = store.data(.avatar("mxc://x.org/abc"))
        #expect(try await first == second)
        _ = try await self.store().data(.avatar("mxc://x.org/abc"))
        #expect(requested == ["https://g.example.org/_gomuks/media/x.org/abc?thumbnail=avatar"])
        let keys = Media.Keys(key: "k+", iv: "i", sha256: "h")
        _ = try await store.data(MediaRequest(mxc: "mxc://x.org/abc", isEncrypted: true, keys: keys))
        #expect(requested.last?.hasSuffix("?encrypted=true&crypto_version=v2&crypto_key=k%2B&crypto_iv=i&crypto_hash=h") == true)
    }

    @Test func failuresAreNotAskedForAgainAtOnceNorKept() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        files.status.withLock { $0 = 404 }
        let store = store()
        for _ in 0..<2 {
            await #expect(throws: MediaError(status: 404)) { try await store.data(.avatar("mxc://x.org/abc")) }
        }
        #expect(requested.count == 1)
        await #expect(throws: MediaError.self) { try await store.data(.avatar("mxc://x.org/../../etc")) }
        #expect(requested.count == 1)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func theOldestGoWhenItIsFull() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store(limit: 5000)
        for number in 0..<20 { _ = try await store.data(MediaRequest(mxc: "mxc://x.org/\(number)")) }
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect((3...5).contains(kept.count))
        #expect(kept.contains { $0.contains("19") })
    }
}
