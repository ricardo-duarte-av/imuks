import GomuksNetwork
import GomuksProtocol
import ImuksDatabase

/// One room's timeline as the UI sees it.
public struct TimelineSnapshot: Sendable, Equatable {
    public let roomID: String
    /// Timeline events in order, oldest first.
    public internal(set) var events: [Event] = []
    /// Every event we hold for the room by rowid: timeline events plus related ones (reply targets, edits).
    public internal(set) var eventsByRowID: [Int64: Event] = [:]
    /// Newest receipt per (user, type, thread), grouped by the event it points at.
    public internal(set) var receiptsByEventID: [String: [Receipt]] = [:]
    public internal(set) var hasMoreBefore = true
    public internal(set) var loaded = false
    public internal(set) var loadingOlder = false
    /// Shown from memory while its newest page is being fetched (the stream wasn't keeping it current).
    public internal(set) var refreshing = false
    /// Rowid → the outbox entry an event was sent as in this run of the app: what its row goes by from the
    /// moment it's written, so that it doesn't leave and come back as it's sent.
    var keys: [Int64: String] = [:]
    /// Rowid → the entry an event stands for, for those `adding` made up.
    var unsent: [Int64: OutboxEntry] = [:]
    /// Goes up with every change, so that comparing two snapshots doesn't compare every event.
    var revision = 0

    init(roomID: String) { self.roomID = roomID }

    public static func == (a: Self, b: Self) -> Bool { a.roomID == b.roomID && a.revision == b.revision }
}

/// Session-only timelines, never saved. A room is paginated once, then kept current by the live stream,
/// which only works while that stream is continuous:
/// - a catch-up means events may have been missed in the rooms it lists, a full sync in all of them: what's
///   held stays on show, unconfirmed, until the newest page is in (at once for a room on screen, on the next
///   open for the rest);
/// - `reset` for a room drops its contents;
/// - a resumed stream (gomuks replays its buffer) keeps everything;
/// - while the stream is down nothing arrives, so each room is unconfirmed until opened again.
///
/// A newest page and the stream meet without a hole: what the stream delivers for a room while its page is on
/// the way is held back and laid on top once the page is in. A page asked for before the room's contents
/// stopped being current is thrown away.
public actor TimelineStore {
    /// gomuks' `paginate`: the events before `maxTimelineID`, or the newest ones for 0. nil on failure.
    public typealias Paginator = @Sendable (
        _ roomID: String, _ maxTimelineID: Int64, _ limit: Int
    ) async -> PaginationResponse?

    private struct ReceiptKey: Hashable {
        let userID: String
        let type: String
        let threadID: String?
    }

    private final class RoomTimeline {
        let roomID: String
        nonisolated let state: CurrentValue<TimelineSnapshot>

        /// timeline rowid → event rowid. Negative ones are back-paginated history.
        var rows: [Int64: Int64] = [:]
        var events: [Int64: Event] = [:]
        var receipts: [ReceiptKey: Receipt] = [:]
        /// Our own messages gomuks accepted but sync hasn't delivered yet (its local echoes): shown after
        /// the timeline until their row arrives. They survive reloads, as no page has them until then.
        var echoes: [Event] = []
        /// See `TimelineSnapshot.keys`.
        var keys: [Int64: String] = [:]
        /// What the homeserver has deleted for us, until sync says so too.
        var redacted: Set<String> = []

        var hasMoreBefore = true
        var loaded = false
        var loadingOlder = false
        /// Kept current by the stream since it was loaded; false once the stream has dropped.
        var confirmed = false
        var refreshing = false
        /// Goes up whenever pages asked for before then no longer fit.
        var epoch = 0
        /// The epoch a newest page is being fetched for, so that only one is ever on the way.
        var fetchingFor: Int?
        /// What the stream delivered while that page was on the way.
        var arrivedMeanwhile: [SyncRoom] = []
        var revision = 0

        init(_ roomID: String) {
            self.roomID = roomID
            state = CurrentValue(TimelineSnapshot(roomID: roomID))
        }

        var isFetching: Bool { fetchingFor == epoch }
        var isWatched: Bool { state.isFollowed }

        func clear() {
            rows = [:]
            events = [:]
            receipts = [:]
        }

        /// Drops the contents.
        func invalidate() {
            clear()
            arrivedMeanwhile = []
            epoch += 1
            loaded = false
            loadingOlder = false
            refreshing = false
            hasMoreBefore = true
            publish()
        }

        /// What's held may have missed events: it stays on show until the newest page is in, which then
        /// joins on if it reaches back into it, or replaces it.
        func markStale() {
            guard loaded else { return invalidate() }
            epoch += 1
            loadingOlder = false
            refreshing = false
            confirmed = false
            arrivedMeanwhile = []
            publish()
        }

        func applyLive(_ sync: SyncRoom) {
            for event in sync.events { events[event.rowID] = event }
            for row in sync.timeline { rows[row.timelineRowID] = row.eventRowID }
            let arrived = Set(sync.timeline.map(\.eventRowID))
            echoes.removeAll { arrived.contains($0.rowID) }
            add(sync.receipts)
        }

        func add(_ page: PaginationResponse) {
            for event in page.events + page.relatedEvents { events[event.rowID] = event }
            // Only 0 means "not in the timeline".
            for event in page.events where event.timelineRowID != 0 { rows[event.timelineRowID] = event.rowID }
            let present = Set(rows.values)
            echoes.removeAll { present.contains($0.rowID) }
            add(page.receipts)
        }

        private func add(_ new: [String: [Receipt]]) {
            for receipt in new.values.joined() {
                let key = ReceiptKey(
                    userID: receipt.userID, type: receipt.receiptType, threadID: receipt.threadID.nonBlank
                )
                if let current = receipts[key], current.timestamp > receipt.timestamp { continue }
                receipts[key] = receipt
            }
        }

        func publish() {
            revision += 1
            var snapshot = TimelineSnapshot(roomID: roomID)
            snapshot.events = rows.sorted { $0.key < $1.key }.compactMap { events[$0.value] } + echoes
            snapshot.eventsByRowID = events
            for echo in echoes { snapshot.eventsByRowID[echo.rowID] = echo }
            for echo in echoes { snapshot.applyRelation(of: echo) }
            for eventID in redacted { snapshot.applyRedaction(of: eventID) }
            snapshot.keys = keys
            snapshot.receiptsByEventID = Dictionary(grouping: receipts.values, by: \.eventID)
            snapshot.hasMoreBefore = hasMoreBefore
            snapshot.loaded = loaded
            snapshot.loadingOlder = loadingOlder
            snapshot.refreshing = refreshing
            snapshot.revision = revision
            state.set(snapshot)
        }
    }

    /// Room → users typing now. Ephemeral: gomuks sends a room's whole list each time.
    public nonisolated let typing = CurrentValue<[String: [String]]>([:])

    private let paginate: Paginator
    private let pageSize: Int
    private let maxRooms: Int
    private let keepWhenClosed: Int

    /// The stream is up and continuous: what it delivers keeps the loaded timelines current.
    private var live = false
    /// Goes up each time the stream drops: a page fetched across a drop isn't confirmed by it.
    private var streamRun = 0
    private var rooms: [String: RoomTimeline] = [:]
    /// Least recently opened first.
    private var recency: [String] = []

    public init(pageSize: Int = 50, maxRooms: Int = 10, keepWhenClosed: Int = 100, paginate: @escaping Paginator) {
        self.pageSize = pageSize
        self.maxRooms = maxRooms
        self.keepWhenClosed = keepWhenClosed
        self.paginate = paginate
    }

    // MARK: For the UI

    /// The room's live snapshot; call `open` to load it. While someone follows it, it's kept current.
    public func observe(_ roomID: String) -> CurrentValue<TimelineSnapshot> { room(roomID).state }

    /// Makes the room current: from memory if that's still good, otherwise its newest page is fetched.
    public func open(_ roomID: String) async {
        let room = room(roomID)
        recency.removeAll { $0 == roomID }
        recency.append(roomID)
        evict(keeping: roomID)
        if !room.loaded || !room.confirmed { await loadNewest(roomID) }
    }

    public func loadOlder(_ roomID: String) async {
        guard let room = rooms[roomID], room.loaded, !room.loadingOlder, room.hasMoreBefore,
            let oldest = room.rows.keys.min()
        else { return }
        room.loadingOlder = true
        room.publish()
        let epoch = room.epoch
        let page = await fetch(roomID, before: oldest)
        // Gone or replaced meanwhile: an older page has nothing left to go in front of.
        guard rooms[roomID] === room, room.epoch == epoch else { return }
        room.loadingOlder = false
        if let page {
            room.add(page)
            // An empty page can't move the cursor: asking again would loop.
            room.hasMoreBefore = page.hasMore && !page.events.isEmpty
        }
        room.publish()
    }

    /// Rooms on screen that aren't current get their newest page now, rather than when the stream is back.
    public func refreshWatched() async {
        let stale = rooms.values.filter { (!$0.loaded || !$0.confirmed) && $0.isWatched }.map(\.roomID)
        await loadNewest(stale)
    }

    // MARK: From the stream

    /// The stream came up or went down. Up, rooms on screen that aren't current are fetched.
    public func streamChanged(up: Bool) async {
        live = up
        if up { return await refreshWatched() }
        streamRun += 1
        for room in rooms.values { room.confirmed = false }
        typing.set([:]) // nothing would ever say they stopped
    }

    /// Call for every frame, after the database has applied it.
    public func apply(_ frame: GomuksFrame) {
        switch frame.event {
        case .sync(let sync): apply(sync)
        case .sendComplete(let sent): if let event = sent.event { update(event) }
        case .typing(let list): typing.update { $0[list.roomID] = list.userIDs.isEmpty ? nil : list.userIDs }
        case .eventsDecrypted(let decrypted):
            guard let room = rooms[decrypted.roomID] else { return }
            for event in decrypted.events { room.events[event.rowID] = event }
            room.publish()
        default: break
        }
    }

    /// gomuks accepted what the outbox sent.
    func accepted(_ entry: OutboxEntry, answer: JSONValue) {
        if entry.command == Outbox.redactEvent {
            guard let target = (try? JSONValue(parsing: entry.params))?["event_id"]?.string,
                let room = rooms[entry.roomID]
            else { return }
            room.redacted.insert(target)
            room.publish()
        } else if let echo = try? Event(json: answer) {
            room(echo.roomID).keys[echo.rowID] = entry.localID
            addLocalEcho(echo)
        }
    }

    /// gomuks accepted one of our messages: show its local echo until sync delivers the real row.
    public func addLocalEcho(_ event: Event) {
        let room = room(event.roomID)
        // Sync can win the race against the command's own answer.
        guard !room.rows.values.contains(event.rowID) else { return room.publish() }
        room.echoes.removeAll { $0.rowID == event.rowID }
        room.echoes.append(event)
        room.publish()
    }

    /// A send finished (sent, or failed with `send_error`): update whichever copy we hold.
    private func update(_ event: Event) {
        guard let room = rooms[event.roomID] else { return }
        if let index = room.echoes.firstIndex(where: { $0.rowID == event.rowID }) { room.echoes[index] = event }
        if room.events[event.rowID] != nil { room.events[event.rowID] = event }
        room.publish()
    }

    private func apply(_ sync: SyncComplete) {
        // A full sync doesn't say what changed. A catch-up lists the rooms that did with their metadata; one
        // listed only for its account data hasn't changed.
        let stale: Set<String> =
            if sync.clearState { Set(rooms.keys) } else if sync.catchup {
                Set(sync.rooms.filter { $0.value.meta != nil }.keys)
            } else { [] }
        var reload: [String] = []
        for roomID in stale {
            guard let room = rooms[roomID] else { continue }
            room.markStale()
            if room.isWatched { reload.append(roomID) }
        }
        for (roomID, changes) in sync.rooms where !stale.contains(roomID) {
            guard let room = rooms[roomID] else { continue }
            if changes.reset {
                room.invalidate()
                if room.isWatched { reload.append(roomID) }
                continue
            }
            if room.isFetching { room.arrivedMeanwhile.append(changes) }
            guard room.loaded else { continue }
            room.applyLive(changes)
            room.publish()
        }
        for roomID in sync.leftRooms {
            rooms[roomID] = nil
            recency.removeAll { $0 == roomID }
        }
        // Not awaited: the stream goes on meanwhile.
        if !reload.isEmpty { Task { await loadNewest(reload) } }
    }

    // MARK: Loading

    private func room(_ roomID: String) -> RoomTimeline {
        if let room = rooms[roomID] { return room }
        let room = RoomTimeline(roomID)
        rooms[roomID] = room
        recency.append(roomID)
        return room
    }

    /// In its own task, so that whoever asked can go away (the room closes) without the page being lost for
    /// others waiting on it.
    private func fetch(_ roomID: String, before: Int64) async -> PaginationResponse? {
        await Task { [paginate, pageSize] in await paginate(roomID, before, pageSize) }.value
    }

    private func loadNewest(_ roomIDs: [String]) async {
        await withTaskGroup { group in
            for roomID in roomIDs { group.addTask { await self.loadNewest(roomID) } }
        }
    }

    private func loadNewest(_ roomID: String) async {
        guard let room = rooms[roomID], !room.isFetching else { return } // the one on the way serves us too
        room.fetchingFor = room.epoch
        room.arrivedMeanwhile = []
        if room.loaded, !room.refreshing {
            room.refreshing = true
            room.publish()
        }
        let (epoch, run) = (room.epoch, streamRun)
        let page = await fetch(roomID, before: 0)

        // Evicted, or outdated since it was asked for: such a page can lack what came between, and the
        // reload that made it so fetches what's current.
        guard rooms[roomID] === room, room.epoch == epoch else { return }
        room.fetchingFor = nil
        room.refreshing = false
        let meanwhile = room.arrivedMeanwhile
        room.arrivedMeanwhile = []
        guard let page else { return room.publish() }

        // Onto what's held only if it reaches back into it; otherwise it replaces it, never leaving a hole.
        let oldest = page.events.map(\.timelineRowID).filter { $0 != 0 }.min()
        var joins = false
        if room.loaded, let oldest, let newestHeld = room.rows.keys.max() { joins = oldest <= newestHeld }
        if !joins {
            room.clear()
            room.hasMoreBefore = page.hasMore
            // An older page still on the way was to go in front of what's just been replaced.
            room.epoch += 1
            room.loadingOlder = false
        }
        room.add(page)
        for changes in meanwhile { room.applyLive(changes) }
        room.loaded = true
        room.confirmed = live && streamRun == run
        room.publish()
    }

    /// Trims rooms nobody watches, and keeps at most `maxRooms`.
    private func evict(keeping kept: String) {
        for room in rooms.values where room.roomID != kept && !room.isWatched && room.rows.count > keepWhenClosed {
            for row in room.rows.keys.sorted().dropLast(keepWhenClosed) { room.rows[row] = nil }
            // Free the events too: a reply target that falls out is fetched again when needed.
            let used = Set(room.rows.values)
            room.events = room.events.filter { used.contains($0.key) }
            room.hasMoreBefore = true
            // An older page on the way was for the rows just dropped: joining it would leave a hole.
            room.epoch += 1
            room.loadingOlder = false
            room.publish()
        }
        for roomID in recency where rooms.count > maxRooms && roomID != kept {
            // One with a message on its way must keep its echo.
            guard let room = rooms[roomID], !room.isWatched, room.echoes.isEmpty else { continue }
            rooms[roomID] = nil
        }
        recency.removeAll { rooms[$0] == nil }
    }
}
