import Foundation
import GomuksProtocol
import ImuksData
import ImuksDatabase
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
    public let composer: ComposerModel
    /// The room lets us write here, as far as we know.
    public private(set) var canPost = true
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
    @ObservationIgnored private var unsent: [OutboxEntry] = []
    /// We've just sent something: it should be seen.
    @ObservationIgnored private var showsWhatWasSent = false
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
        composer = ComposerModel(graph: account.graph, roomID: roomID)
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
        async let outbox: Void = followOutbox()
        async let draft: Void = composer.load()
        async let permission: Void = checkPermission()
        async let opening: Void = open()
        _ = await (timeline, typing, outbox, draft, permission, opening)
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

    private func followOutbox() async {
        do {
            for try await entries in graph.outboxDatabase.observe(roomID) {
                unsent = entries
                await rebuild()
                // One of these has nowhere to say it failed, nor to be sent again from.
                for entry in entries where entry.command != Outbox.sendMessage && entry.state != .queued {
                    composer.problem = .changeRefused
                    try await graph.outbox.discard(entry.localID)
                }
            }
        } catch {} // left, or signed out
    }

    private func checkPermission() async {
        guard let me else { return }
        canPost = await graph.canSend(as: me, in: roomID, encrypted: summary?.isEncrypted ?? false)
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
                    snapshot, unsent: unsent, me: me, members: members, readUpTo: marker?.eventID, reusing: self.rows
                )
                if rows != self.rows { self.rows = rows }
                if showsWhatWasSent, case .message(let newest) = rows.first?.item, newest.unsent != nil {
                    showsWhatWasSent = false
                    scrollToLatest()
                }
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

    // MARK: Writing

    public func send() {
        // Not knowing whether the room is encrypted, a file had better be.
        if composer.send(encrypted: summary?.isEncrypted ?? true) { showsWhatWasSent = true }
    }

    public func reply(to message: MessageItem) {
        guard canPost, message.isAtServer else { return }
        let row = rows.first { $0.item.eventID == message.eventID }
        composer.reply(to: message, text: message.content.text == nil ? nil : row?.plainText)
    }

    public func edit(_ message: MessageItem) {
        let event = snapshot?.events.last { $0.eventID == message.eventID }
        let edit = event?.lastEditRowID.flatMap { snapshot?.eventsByRowID[$0] }
        composer.edit(message, content: edit?.effectiveContent["m.new_content"]?.object ?? event?.effectiveContent)
    }

    /// Reacts, or takes it back.
    public func toggle(_ key: String, on message: MessageItem) {
        guard message.isAtServer else { return }
        let mine = message.reactions.first { $0.key == key }?.myEventID
        change { [graph, roomID] in
            if let mine { try await graph.redact(mine, in: roomID) } else {
                try await graph.react(key, to: message.eventID, in: roomID)
            }
        }
    }

    /// For everyone.
    public func delete(_ message: MessageItem) {
        change { [graph, roomID] in try await graph.redact(message.eventID, in: roomID) }
    }

    public func resend(_ unsent: Unsent) { change { [graph] in try await graph.resend(unsent) } }

    /// Forgets one that didn't get through.
    public func discard(_ localID: String) { change { [graph] in try await graph.outbox.discard(localID) } }

    private func change(_ body: @escaping () async throws -> Void) {
        Task { do { try await body() } catch { composer.problem = .notKept } }
    }

    /// The room is off the screen, or the app is.
    public func leave() async { await composer.leave() }

    public func message(_ eventID: String) -> MessageItem? {
        for row in rows { if case .message(let message) = row.item, message.eventID == eventID { return message } }
        return nil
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
