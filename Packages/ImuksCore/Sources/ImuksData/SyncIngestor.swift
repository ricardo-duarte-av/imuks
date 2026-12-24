import Foundation
import GRDB
import GomuksNetwork
import GomuksProtocol
import ImuksDatabase

/// Applies the stream to the database, one write transaction per frame, and is the stream's `ResumeStore`:
/// where-we-are and what-we-have can never disagree.
///
/// Freshness rules, because the cache must never show what no longer exists:
/// - Room metadata, account data content and space child lists are replaced whole, never merged.
/// - Left rooms are deleted with everything that references them.
/// - A full sync (`clear_state`) is mark-and-sweep: every row it delivers is stamped with a new generation,
///   and at `init_complete` all older rows are deleted. Until then the catch-up timestamp stays 0, so an
///   interrupted full sync is redone in full rather than "caught up" with holes.
/// - The data belongs to one Matrix user on one gomuks device; if the backend reports a different one,
///   everything is wiped and a full sync forced.
/// - A full sync older than a day is redone anyway, as a backstop for anything a catch-up can miss.
public final class SyncIngestor: ResumeStore, AccountScoped {
    private static let member = "m.room.member"

    private let database: CacheDatabase
    private let clock: @Sendable () -> Int64
    private let fullResyncAfterMs: Int64

    public init(
        database: CacheDatabase,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        fullResyncAfterMs: Int64 = 24 * 60 * 60 * 1000
    ) {
        self.database = database
        self.clock = clock
        self.fullResyncAfterMs = fullResyncAfterMs
    }

    public func apply(_ frame: GomuksFrame) async throws {
        switch frame.event {
        case .clientState(let state):
            try await checkIdentity(state)
        case .sync(let sync):
            try await database.writer.write { try Self.apply(sync, $0) }
        case .initComplete:
            let now = clock()
            try await database.writer.write { try Self.finishFullSync($0, now: now) }
        case .eventsDecrypted(let decrypted):
            try await database.writer.write { try Self.apply(decrypted, $0) }
        default: break
        }
    }

    // MARK: Resuming

    /// The three ways to (re)connect, chosen by what we send:
    /// - **Full**: no `last_received_event`, no `last_server_ts`. After login, an empty or interrupted cache,
    ///   an identity change, pull-to-refresh, or a day since the last one.
    /// - **Catch-up**: `last_server_ts` only. The first connection of a session (cold start, back from the
    ///   background): only changed rooms are sent, however long we were away.
    /// - **Resume**: also `last_received_event`. A stream that dropped while in the foreground: gomuks
    ///   replays its buffer, or falls back to one of the above by itself when it can't.
    ///
    /// `run_id` and `prev_listener_id` always go along: they let gomuks release our old listener.
    public func load(reconnect: Bool) async throws -> ResumePoint {
        guard let meta = try await database.writer.read(Self.meta) else { return ResumePoint() }
        var point = ResumePoint(runID: meta.runID, listenerID: meta.listenerID)
        let fullSyncDue =
            meta.fullSyncInProgress || meta.lastServerTs == 0 || clock() - meta.lastFullSyncAt > fullResyncAfterMs
        if fullSyncDue { return point }
        point.lastServerTs = meta.lastServerTs
        if reconnect { point.lastRequestID = meta.lastRequestID }
        return point
    }

    /// Stream position only: the catch-up timestamp is for `apply` to advance.
    public func save(_ point: ResumePoint) async throws {
        try await database.writer.write { db in
            var meta = try Self.meta(db) ?? SyncMetaRecord()
            meta.runID = point.runID
            meta.listenerID = point.listenerID
            meta.lastRequestID = point.lastRequestID
            try meta.insert(db)
        }
    }

    /// The next connection will take a full snapshot and sweep (see `load`).
    public func requestFullResync() async throws {
        try await database.writer.write { try $0.execute(sql: "UPDATE sync_meta SET lastFullSyncAt = 0") }
    }

    /// Our profile as the homeserver has it now (from `get_profile`).
    public func updateOwnProfile(userID: String, displayName: String?, avatar: String?) async throws {
        try await database.writer.write { db in
            guard var meta = try Self.meta(db), meta.userID == userID else { return }
            meta.displayName = displayName.nonBlank
            meta.avatar = avatar.nonBlank
            try meta.insert(db)
        }
    }

    public func clearAccountData() async throws {
        try await database.writer.write(CacheDatabase.wipe)
    }

    @Sendable private static func meta(_ db: Database) throws -> SyncMetaRecord? {
        try SyncMetaRecord.fetchOne(db, key: 0)
    }

    // MARK: Identity

    private func checkIdentity(_ state: ClientState) async throws {
        guard let userID = state.userID else { return }
        let mismatch = try await database.writer.write { db in
            var meta = try Self.meta(db) ?? SyncMetaRecord()
            let mismatch = meta.userID != nil && (meta.userID != userID || meta.deviceID != state.deviceID)
            if mismatch {
                try CacheDatabase.wipe(db)
                meta = SyncMetaRecord()
            }
            meta.userID = userID
            meta.deviceID = state.deviceID
            meta.displayName = state.displayName.nonBlank
            meta.avatar = state.avatarURL.nonBlank
            try meta.insert(db)
            return mismatch
        }
        if mismatch { throw ResyncRequired("gomuks now serves another user or device; cached data discarded") }
    }

    // MARK: Sync

    private static func apply(_ sync: SyncComplete, _ db: Database) throws {
        var meta = try meta(db) ?? SyncMetaRecord()
        if sync.clearState {
            meta.generation += 1
            meta.fullSyncInProgress = true
            meta.lastServerTs = 0
            meta.pendingServerTs = 0
        }

        if let spaces = sync.topLevelSpaces {
            try TopLevelSpaceRecord.deleteAll(db)
            for (position, id) in spaces.enumerated() {
                try TopLevelSpaceRecord(roomID: id, position: position).insert(db)
            }
        }
        for data in sync.accountData.values {
            try AccountDataRecord(data, roomID: "", generation: meta.generation).insert(db)
        }
        for invite in sync.invitedRooms {
            try InvitedRoomRecord(invite, generation: meta.generation).insert(db)
        }
        for (roomID, room) in sync.rooms { try apply(room, roomID, generation: meta.generation, db) }
        for (spaceID, edges) in sync.spaceEdges {
            try SpaceEdgeRecord.filter(Column("spaceID") == spaceID).deleteAll(db)
            for edge in edges {
                try SpaceEdgeRecord(
                    spaceID: spaceID, childID: edge.childID, order: edge.order, suggested: edge.suggested,
                    canonical: edge.canonical
                ).insert(db)
            }
        }
        try deleteRooms(sync.leftRooms, db)
        try pruneEvents(db)

        if meta.fullSyncInProgress {
            meta.pendingServerTs = max(meta.pendingServerTs, sync.serverTimestamp)
        } else {
            meta.lastServerTs = max(meta.lastServerTs, sync.serverTimestamp)
        }
        try meta.insert(db)
    }

    private static func apply(_ room: SyncRoom, _ roomID: String, generation: Int64, _ db: Database) throws {
        if let meta = room.meta {
            try RoomRecord(meta, generation: generation).insert(db)
            try InvitedRoomRecord.deleteOne(db, key: roomID) // joined (here or elsewhere): no longer an invite
        } else if try !RoomRecord.exists(db, key: roomID) {
            return // e.g. catch-up account data for a room we don't have: nothing to hang it on
        }
        // Save only what the room list reads after a restart: the preview event, the member events of
        // senders (per-room names), and newer copies of events we already hold (e.g. an edited preview).
        let members = room.state[member] ?? [:]
        var wanted = Set(members.values)
        if let preview = room.meta?.previewEventRowID, preview != 0 { wanted.insert(preview) }
        try saveEvents(room.events, wanted: wanted, db)
        for (userID, rowID) in members {
            try RoomStateRecord(roomID: roomID, type: member, stateKey: userID, eventRowID: rowID).insert(db)
        }
        for data in room.accountData.values {
            try AccountDataRecord(data, roomID: roomID, generation: generation).insert(db)
        }
    }

    /// Stores the events in `wanted`, and newer copies of any already stored.
    private static func saveEvents(_ events: [Event], wanted: Set<Int64>, _ db: Database) throws {
        for event in events {
            let keep = try wanted.contains(event.rowID) || EventRecord.exists(db, key: event.rowID)
            if keep { try EventRecord(event).insert(db) }
        }
    }

    /// A late decryption can make an encrypted event the room's new preview.
    private static func apply(_ decrypted: EventsDecrypted, _ db: Database) throws {
        guard var room = try RoomRecord.fetchOne(db, key: decrypted.roomID) else { return }
        if decrypted.previewEventRowID != 0 {
            room.previewEventRowID = decrypted.previewEventRowID
            room.sortingTs = max(room.sortingTs, decrypted.sortingTimestamp)
            try room.insert(db)
        }
        try saveEvents(decrypted.events, wanted: [decrypted.previewEventRowID], db)
        try pruneEvents(db)
    }

    /// At init_complete of a full sync: delete everything the snapshot didn't contain.
    private static func finishFullSync(_ db: Database, now: Int64) throws {
        guard var meta = try meta(db), meta.fullSyncInProgress else { return }
        let stale = Column("generation") < meta.generation
        try deleteRooms(RoomRecord.filter(stale).fetchAll(db).map(\.roomID), db)
        try AccountDataRecord.filter(Column("roomID") == "" && stale).deleteAll(db)
        try InvitedRoomRecord.filter(stale).deleteAll(db)
        try pruneEvents(db)
        meta.fullSyncInProgress = false
        meta.lastServerTs = meta.pendingServerTs
        meta.pendingServerTs = 0
        meta.lastFullSyncAt = now
        try meta.insert(db)
    }

    /// Events that are neither a room's preview nor a referenced member event: nothing will read them.
    private static func pruneEvents(_ db: Database) throws {
        try db.execute(
            sql: """
                DELETE FROM events WHERE rowID NOT IN (SELECT previewEventRowID FROM rooms)
                    AND rowID NOT IN (SELECT eventRowID FROM room_state)
                """
        )
    }

    private static func deleteRooms(_ ids: [String], _ db: Database) throws {
        // Well under SQLite's limit on bound parameters.
        for start in stride(from: 0, to: ids.count, by: 500) {
            let some = Array(ids[start..<min(start + 500, ids.count)])
            let inRoom = some.contains(Column("roomID"))
            try EventRecord.filter(inRoom).deleteAll(db)
            try RoomStateRecord.filter(inRoom).deleteAll(db)
            try AccountDataRecord.filter(inRoom).deleteAll(db)
            try InvitedRoomRecord.filter(inRoom).deleteAll(db)
            try TopLevelSpaceRecord.filter(inRoom).deleteAll(db)
            // A space that is gone takes its child list with it; edges *to* it from other spaces stay.
            try SpaceEdgeRecord.filter(some.contains(Column("spaceID"))).deleteAll(db)
            try RoomRecord.filter(inRoom).deleteAll(db)
        }
    }
}
