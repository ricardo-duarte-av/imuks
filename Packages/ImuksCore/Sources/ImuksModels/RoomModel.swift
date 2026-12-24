import Foundation
import GomuksProtocol
import ImuksData
import Observation

/// An open room: its timeline, and how far it's been read.
@Observable
public final class RoomModel {
    public enum Phase: Equatable { case loading, failed, ready }

    /// Where the list should scroll to. A new `serial` is a new request, even for the same row.
    public struct ScrollTarget: Equatable {
        public let row: String
        public let serial: Int
    }

    public nonisolated let roomID: String
    /// Newest first.
    public private(set) var rows: [TimelineRow] = []
    public private(set) var phase = Phase.loading
    public private(set) var isLoadingOlder = false
    /// Names of whoever is typing.
    public private(set) var typing: [String] = []
    /// How many messages were new when the room was opened; 0 once they've been found.
    public private(set) var newMessages = 0
    public private(set) var scrollTarget: ScrollTarget?
    /// The row just jumped to.
    public private(set) var highlighted: String?
    /// The message to jump to is older than we're willing to load.
    public var isOutOfReach = false
    /// The newest messages are on screen, in front of the user: what's there counts as read.
    public var isReading = false {
        didSet { if isReading { markRead() } }
    }

    @ObservationIgnored private let account: AccountModel
    @ObservationIgnored private var snapshot: TimelineSnapshot?
    @ObservationIgnored private var members: [String: MemberProfile] = [:]
    /// Members that gomuks has been asked for.
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private var marker: UnreadMarker?
    @ObservationIgnored private var hasOpened = false
    @ObservationIgnored private var building: Task<Void, Never>?
    @ObservationIgnored private var isOutdated = false
    @ObservationIgnored private var marked: String?
    @ObservationIgnored private var retryOlderAt = ContinuousClock.now

    public init(roomID: String, account: AccountModel) {
        self.roomID = roomID
        self.account = account
    }

    public var summary: RoomSummary? { account.room(roomID) }

    private var graph: AccountGraph { account.graph }
    private var me: String? { account.rooms.profile?.userID }

    /// Follows the room, for as long as it's on screen.
    public func run() async {
        if !hasOpened {
            hasOpened = true
            // Before reading moves it.
            marker = await graph.unreadMarker(in: roomID)
            newMessages = marker?.count ?? 0
            members = await graph.cachedMembers(of: roomID)
        }
        async let timeline: Void = followTimeline()
        async let typing: Void = followTyping()
        async let opening: Void = open()
        _ = await (timeline, typing, opening)
    }

    /// Also for trying again.
    public func open() async {
        if phase == .failed { phase = .loading }
        await graph.timelines.open(roomID)
        if await !graph.timelines.observe(roomID).value.loaded, !Task.isCancelled { phase = .failed }
    }

    private func followTimeline() async {
        for await snapshot in await graph.timelines.observe(roomID).values() {
            await show(snapshot)
            findMembers()
        }
    }

    private func followTyping() async {
        for await typing in graph.timelines.typing.values() {
            self.typing = (typing[roomID] ?? []).filter { $0 != me }.map { members[$0]?.displayName ?? localpart($0) }
        }
    }

    private func show(_ snapshot: TimelineSnapshot) async {
        self.snapshot = snapshot
        // Nothing yet, or thrown away to be fetched again: what's on screen stays until it's in.
        guard snapshot.loaded else { return }
        await rebuild()
    }

    /// Returns once `rows` shows everything known when it was called. One at a time, so that a slow one can't
    /// undo a newer one.
    private func rebuild() async {
        isOutdated = true
        let task = building ?? Task {
            while isOutdated, let snapshot, snapshot.loaded {
                isOutdated = false
                let rows = await TimelineRow.rows(
                    snapshot, me: me, members: members, readUpTo: marker?.eventID, reusing: self.rows
                )
                if rows != self.rows { self.rows = rows }
                phase = .ready
                if isReading { markRead() }
            }
            building = nil
        }
        building = task
        await task.value
    }

    /// Asks for senders and readers we don't know, and once for those only our cache does.
    private func findMembers() {
        guard let snapshot, snapshot.loaded else { return }
        var wanted = Set(snapshot.eventsByRowID.values.map(\.sender))
        for receipts in snapshot.receiptsByEventID.values { wanted.formUnion(receipts.map(\.userID)) }
        wanted.subtract(requested)
        guard !wanted.isEmpty else { return }
        requested.formUnion(wanted)
        Task {
            guard let found = await graph.fetchMembers(wanted.sorted(), of: roomID) else {
                return requested.subtract(wanted) // asked again when something changes
            }
            guard found.contains(where: { members[$0.key] != $0.value }) else { return }
            members.merge(found) { $1 }
            await rebuild()
        }
    }

    // MARK: Reading

    private func markRead() {
        // Someone else's newest event, shown or not: up to there is everything.
        guard phase == .ready,
            let newest = snapshot?.events.last(where: { $0.eventID.hasPrefix("$") && $0.sender != me })?.eventID,
            newest != marked
        else { return }
        marked = newest
        Task {
            if await !graph.markRead(newest, in: roomID), marked == newest { marked = nil }
        }
    }

    // MARK: History

    public var hasOlder: Bool { snapshot?.hasMoreBefore ?? false }

    /// The page before the oldest. After a failure, nothing for a few seconds: the list asks whenever it's
    /// near its end.
    public func loadOlder() async {
        guard phase == .ready, hasOlder, !isLoadingOlder, ContinuousClock.now >= retryOlderAt else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        let before = snapshot?.events.first?.rowID
        await graph.timelines.loadOlder(roomID)
        let now = await graph.timelines.observe(roomID).value
        if now.events.first?.rowID == before, now.hasMoreBefore { retryOlderAt = .now + .seconds(5) }
        await show(now)
    }

    // MARK: Jumping

    /// Scrolls to a message, loading history to find it.
    public func reveal(_ eventID: String) async {
        if let row = await find(pages: 6, where: { $0.eventID == eventID }) {
            scroll(to: row)
            highlighted = row
            try? await Task.sleep(for: .seconds(1.5))
            if highlighted == row { highlighted = nil }
        } else {
            isOutOfReach = true
        }
    }

    /// Scrolls to where reading stopped.
    public func revealUnread() async {
        let pages = newMessages / 50 + 2
        unreadSeen()
        if let row = await find(pages: min(pages, 10), where: { $0 == .unread }) {
            scroll(to: row)
        } else {
            isOutOfReach = true
        }
    }

    /// The start of what's new has been on screen.
    public func unreadSeen() { newMessages = 0 }

    public func scrollToLatest() { if let newest = rows.first { scroll(to: newest.id) } }

    private func scroll(to row: String) {
        scrollTarget = ScrollTarget(row: row, serial: (scrollTarget?.serial ?? 0) + 1)
    }

    private func find(pages: Int, where matches: (TimelineItem) -> Bool) async -> String? {
        for page in 0...pages {
            if let row = rows.first(where: { matches($0.item) }) { return row.id }
            guard page < pages, hasOlder else { break }
            let before = snapshot?.events.first?.rowID
            // The list may be loading one already.
            while isLoadingOlder { try? await Task.sleep(for: .milliseconds(50)) }
            await loadOlder()
            if snapshot?.events.first?.rowID == before { break }
        }
        return nil
    }
}
