import GomuksNetwork
import GomuksProtocol
import Synchronization
import Testing

@testable import ImuksData

/// Ported from xmuks.
struct TimelineStoreTests {
    /// Opens once, for any number of waiters.
    actor Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func open() {
            isOpen = true
            for waiter in waiting { waiter.resume() }
            waiting = []
        }
        func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    }

    /// Each room has timeline rowids `oldest`...`newest` (event rowid = timeline rowid + 1000).
    final class FakeGomuks: Sendable {
        struct State {
            var newest: Int64 = 120
            var oldest: Int64 = 1
            var calls: [String] = []
            /// The next page is worked out only once this opens: a request still on the way.
            var gate: Gate?
        }
        let state = Mutex(State())

        var calls: [String] { state.withLock(\.calls) }
        func set(newest: Int64) { state.withLock { $0.newest = newest } }
        func holdNext() -> Gate {
            let gate = Gate()
            state.withLock { $0.gate = gate }
            return gate
        }

        func paginate(_ roomID: String, _ before: Int64, _ limit: Int) async -> PaginationResponse? {
            let gate = state.withLock { state in
                state.calls.append(roomID)
                defer { state.gate = nil }
                return state.gate
            }
            await gate?.wait()
            let (newest, oldest) = state.withLock { ($0.newest, $0.oldest) }
            // Row 0 doesn't exist: history before the first sync goes on below it, at -1.
            var ids: [Int64] = []
            var next = before == 0 ? newest : before - 1
            while next >= oldest, ids.count < limit {
                if next != 0 { ids.append(next) }
                next -= 1
            }
            var page = PaginationResponse()
            page.events = ids.map { event(roomID, $0) }
            page.hasMore = (ids.last ?? oldest) > oldest
            return page
        }
    }

    static func event(_ roomID: String, _ row: Int64) -> Event {
        var event = Event(rowID: row + 1000, roomID: roomID, eventID: "$e\(row)", sender: "@b:x", type: "m.room.message")
        event.timelineRowID = row
        return event
    }

    let gomuks = FakeGomuks()
    let store: TimelineStore

    init() { store = TimelineStore(pageSize: 50, maxRooms: 3, keepWhenClosed: 20, paginate: gomuks.paginate) }

    // MARK: Helpers

    private func frame(_ event: GomuksEvent) -> GomuksFrame { GomuksFrame(command: "x", requestID: -1, event: event) }

    private func sync(_ rooms: [String: SyncRoom], catchup: Bool = false, clear: Bool = false) -> GomuksFrame {
        var sync = SyncComplete()
        sync.rooms = rooms
        sync.catchup = catchup
        sync.clearState = clear
        return frame(.sync(sync))
    }

    private func catchup(_ roomIDs: String...) -> GomuksFrame {
        var rooms: [String: SyncRoom] = [:]
        for id in roomIDs {
            rooms[id] = SyncRoom()
            rooms[id]?.meta = Room(roomID: id)
        }
        return sync(rooms, catchup: true)
    }

    private func live(_ roomID: String, _ row: Int64) -> GomuksFrame {
        var room = SyncRoom()
        room.events = [Self.event(roomID, row)]
        room.timeline = [TimelineRowTuple(timelineRowID: row, eventRowID: row + 1000)]
        return sync([roomID: room])
    }

    private func snapshot(_ roomID: String = "!a") async -> TimelineSnapshot { await store.observe(roomID).value }

    private func rows(_ roomID: String = "!a") async -> [Int64] { await snapshot(roomID).events.map(\.timelineRowID) }

    /// Follows the room as a screen would, until cancelled.
    private func watch(_ roomID: String) async -> Task<Void, Never> {
        let state = await store.observe(roomID)
        let task = Task { for await _ in state.values() {} }
        while !state.isFollowed { await Task.yield() }
        return task
    }

    private func eventually(
        _ comment: Comment? = nil, _ condition: @Sendable () async -> Bool, line: SourceLocation = #_sourceLocation
    ) async {
        for _ in 0..<300 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record(comment ?? "Didn't happen within 3 s", sourceLocation: line)
    }

    // MARK: Loading

    @Test func openedOnceThenServedFromMemoryWhileTheStreamIsUp() async {
        await store.streamChanged(up: true)
        await store.open("!a")
        await store.open("!a")
        #expect(gomuks.calls.count == 1)
        #expect(await rows() == Array(71...120))
    }

    @Test func whileTheStreamIsDownEveryOpenAsks() async {
        await store.open("!a")
        await store.open("!a")
        #expect(gomuks.calls.count == 2)
    }

    @Test func liveEventsAppendAndNewerCopiesReplaceOlderOnes() async {
        await store.open("!a")
        var reacted = Self.event("!a", 120)
        reacted.reactions = ["👍": 2]
        var room = SyncRoom()
        room.events = [Self.event("!a", 121), reacted]
        room.timeline = [TimelineRowTuple(timelineRowID: 121, eventRowID: 1121)]
        await store.apply(sync(["!a": room]))
        let events = await snapshot().events
        #expect(events.last?.timelineRowID == 121)
        #expect(events.dropLast().last?.reactions == ["👍": 2])
    }

    @Test func olderPagesArePrependedUntilThereAreNoMore() async {
        await store.open("!a")
        await store.loadOlder("!a")
        #expect(await rows() == Array(21...120))
        await store.loadOlder("!a")
        #expect(await rows() == Array(1...120))
        #expect(await !snapshot().hasMoreBefore)
        await store.loadOlder("!a")
        #expect(gomuks.calls.count == 3, "nothing older to ask for")
    }

    /// History from before gomuks' first sync has negative rows.
    @Test func historyContinuesBelowZero() async {
        gomuks.state.withLock { $0.newest = 60; $0.oldest = -80 }
        await store.open("!a")
        for _ in 0..<4 { await store.loadOlder("!a") }
        #expect(await rows() == Array(-80...60).filter { $0 != 0 })
        #expect(await !snapshot().hasMoreBefore)
    }

    @Test func atMostMaxRoomsAreKeptAndClosedOnesTrimmed() async {
        for id in ["!1", "!2", "!3", "!4"] { await store.open(id) }
        #expect(await rows("!3").count == 20)
        #expect(await !snapshot("!1").loaded, "least recently opened goes first")
    }

    /// Closing a room while older history is on its way must not leave a hole when it's trimmed.
    @Test func anOlderPageForATrimmedRoomIsDropped() async {
        await store.open("!a")
        let gate = gomuks.holdNext()
        let older = Task { await store.loadOlder("!a") }
        await eventually { gomuks.calls.count == 2 }
        await store.open("!b") // trims !a to 101...120
        await gate.open()
        await older.value
        #expect(await rows() == Array(101...120))
        #expect(await !snapshot().loadingOlder)
    }

    // MARK: Gaps in the stream

    @Test func aCatchUpRefreshesTheRoomsItListsTheOpenOneAtOnce() async {
        await store.open("!open")
        await store.open("!closed")
        let watcher = await watch("!open")
        gomuks.set(newest: 130)
        await store.apply(catchup("!open", "!closed"))
        await eventually { await rows("!open").last == 130 }
        // The newest page reached back into what was held (trimmed to 101...120): joined on.
        #expect(await rows("!open") == Array(81...130))
        #expect(await rows("!closed").last == 120, "unwatched rooms keep what's held until opened")
        await store.open("!closed")
        #expect(await rows("!closed") == Array(71...130))
        watcher.cancel()
    }

    @Test func aCatchUpKeepsRoomsItDoesNotListAndThoseListedOnlyForAccountData() async throws {
        await store.streamChanged(up: true)
        for id in ["!changed", "!quiet", "!marked"] { await store.open(id) }
        let held = await rows("!changed")
        var changed = SyncRoom()
        changed.meta = Room(roomID: "!changed")
        let marked = try SyncRoom(json: ["account_data": ["m.fully_read": ["type": "m.fully_read"]]])
        await store.apply(sync(["!changed": changed, "!marked": marked], catchup: true))
        #expect(await rows("!changed") == held, "nothing is dropped")
        for id in ["!changed", "!quiet", "!marked"] { await store.open(id) }
        #expect(gomuks.calls.dropFirst(3) == ["!changed"])
    }

    @Test func aFullSyncRefreshesEverythingHeld() async {
        await store.streamChanged(up: true)
        await store.open("!a")
        await store.open("!b")
        let held = await rows()
        await store.apply(sync([:], clear: true))
        #expect(await rows() == held, "nothing is dropped")
        await store.open("!a")
        await store.open("!b")
        #expect(gomuks.calls.dropFirst(2) == ["!a", "!b"])
    }

    @Test func aRoomResetDropsOnlyThatRoom() async {
        await store.open("!a")
        await store.open("!b")
        var reset = SyncRoom()
        reset.reset = true
        await store.apply(sync(["!a": reset]))
        #expect(await !snapshot("!a").loaded)
        #expect(await snapshot("!b").loaded)
    }

    @Test(arguments: [(Int64(130), Array(Int64(71)...130)), (Int64(300), Array(Int64(251)...300))])
    func afterADropTheNewestPageJoinsOnOrReplaces(newest: Int64, expected: [Int64]) async {
        await store.streamChanged(up: true)
        await store.open("!a")
        await store.streamChanged(up: false)
        gomuks.set(newest: newest)
        await store.open("!a")
        #expect(await rows() == expected)
    }

    @Test func anOlderPageOnTheWayWhenTheRoomIsReplacedIsDropped() async {
        await store.open("!a")
        let gate = gomuks.holdNext()
        let older = Task { await store.loadOlder("!a") }
        await eventually { gomuks.calls.count == 2 }
        gomuks.set(newest: 300)
        await store.open("!a")
        await gate.open()
        await older.value
        #expect(await rows() == Array(251...300))
        #expect(await !snapshot().loadingOlder)
    }

    @Test func aRoomOnScreenIsRefreshedOnReturnTheOthersWait() async {
        await store.streamChanged(up: true)
        await store.open("!a")
        let watcher = await watch("!a")
        await store.open("!b")
        await store.streamChanged(up: false)
        gomuks.set(newest: 125)
        await store.refreshWatched()
        #expect(await rows("!a") == Array(71...125))
        #expect(await rows("!b") == Array(71...120))
        watcher.cancel()
    }

    @Test func whatTheStreamBringsWhileTheNewestPageIsOnTheWayIsKept() async {
        await store.streamChanged(up: true)
        let gate = gomuks.holdNext()
        let opening = Task { await store.open("!a") }
        await eventually { gomuks.calls.count == 1 }
        await store.apply(live("!a", 121))
        await store.apply(live("!a", 122))
        await gate.open()
        await opening.value
        #expect(await rows() == Array(71...122))
    }

    @Test func aPageAskedForBeforeACatchUpIsThrownAway() async {
        await store.streamChanged(up: true)
        await store.open("!a")
        await store.streamChanged(up: false)
        let watcher = await watch("!a")
        // Back on: the refresh goes out and stalls…
        let gate = gomuks.holdNext()
        let stalled = Task { await store.refreshWatched() }
        await eventually { gomuks.calls.count == 2 }
        // …meanwhile the stream returns with a catch-up, the reload lands, live messages follow.
        gomuks.set(newest: 200)
        await store.apply(catchup("!a"))
        await eventually { await rows().last == 200 }
        await store.apply(live("!a", 201))
        gomuks.set(newest: 120) // what the stalled request saw back then
        await gate.open()
        await stalled.value
        #expect(await rows() == Array(151...201))
        watcher.cancel()
    }

    @Test func closingTheRoomDoesNotLoseThePageForTheNextToOpenIt() async {
        await store.streamChanged(up: true)
        let gate = gomuks.holdNext()
        let opening = Task { await store.open("!a") }
        await eventually { gomuks.calls.count == 1 }
        opening.cancel()
        await gate.open()
        await opening.value
        await store.open("!a")
        #expect(await rows() == Array(71...120))
        #expect(gomuks.calls.count == 1)
    }

    // MARK: Echoes, receipts, typing

    @Test func ourMessageShowsAtOnceAndOnlyOnceWhenSyncDeliversIt() async throws {
        await store.streamChanged(up: true)
        await store.open("!a")
        var echo = Self.event("!a", 121)
        echo.timelineRowID = 0
        echo.pending = true
        await store.addLocalEcho(echo)
        #expect(await snapshot().events.last?.pending == true)
        var failed = echo
        failed.sendError = "no permission"
        let done = try SendComplete(json: ["error": "x"])
        var complete = done
        complete.event = failed
        await store.apply(frame(.sendComplete(complete)))
        #expect(await snapshot().events.last?.sendError == "no permission")
        await store.apply(live("!a", 121))
        #expect(await rows() == Array(71...121))
        // The command's own answer can come after sync has delivered the message.
        await store.addLocalEcho(echo)
        #expect(await rows() == Array(71...121))
    }

    @Test func receiptsKeepTheNewestPerUser() async {
        await store.open("!a")
        for (event, ts) in [("$e110", Int64(10)), ("$e120", 20), ("$e100", 5)] {
            var room = SyncRoom()
            room.receipts = [event: [Receipt(userID: "@b:x", receiptType: "m.read", eventID: event, timestamp: ts)]]
            await store.apply(sync(["!a": room]))
        }
        #expect(await Array(snapshot().receiptsByEventID.keys) == ["$e120"])
    }

    @Test func typingFollowsGomuksListAndGoesWithTheStream() async throws {
        func typing(_ users: JSONValue) throws -> GomuksFrame {
            frame(.typing(try Typing(json: ["room_id": "!a", "user_ids": users])))
        }
        await store.apply(try typing(["@b:x", "@c:x"]))
        #expect(store.typing.value == ["!a": ["@b:x", "@c:x"]])
        await store.apply(try typing([]))
        #expect(store.typing.value.isEmpty)
        await store.apply(try typing(["@b:x"]))
        await store.streamChanged(up: false)
        #expect(store.typing.value.isEmpty)
    }
}
