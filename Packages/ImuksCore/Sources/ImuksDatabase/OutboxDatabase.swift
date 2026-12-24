import Foundation
import GRDB

/// Something the user sent that gomuks hasn't acknowledged yet. `txnID`/`startTs` are the `/exec` envelope:
/// kept across attempts and restarts so gomuks collapses repeats; replaced only when no attempt can have
/// reached it.
public struct OutboxEntry: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public enum State: String, Codable, Sendable {
        /// Waiting to go (or between retries).
        case queued
        /// gomuks rejected it (the message itself, not the connection): nothing was sent.
        case failed
        /// No answer, and too late to retry safely: it may or may not have been sent. The user decides.
        case unknown
    }

    public static let databaseTableName = "outbox"

    public var localID: String
    public var roomID: String
    /// When the user sent it: the order messages go out in, and the local echo's time.
    public var createdAt: Int64
    public var command: String
    /// The command's JSON parameters (a message, a reaction, …).
    public var params: String
    public var txnID: String
    public var startTs: Int64
    public var state = State.queued
    /// An attempt may have reached gomuks without an answer: never re-issue it under a new txnID.
    public var maybeDelivered = false
    public var error: String?
    /// A file to upload first, by its name in the account's uploads directory; nil once that's done.
    public var file: String?
    /// The file has to be encrypted, as the room is.
    public var encryptsFile = false

    public var id: String { localID }

    public init(
        localID: String, roomID: String, createdAt: Int64, command: String, params: String, txnID: String,
        startTs: Int64, file: String? = nil, encryptsFile: Bool = false
    ) {
        self.localID = localID
        self.roomID = roomID
        self.createdAt = createdAt
        self.command = command
        self.params = params
        self.txnID = txnID
        self.startTs = startTs
        self.file = file
        self.encryptsFile = encryptsFile
    }
}

/// What was being written in a room when it was left.
public struct Draft: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "drafts"

    public var roomID: String
    public var text: String
    /// The message it answers, as the composer keeps it.
    public var reply: String?

    public init(roomID: String, text: String, reply: String? = nil) {
        self.roomID = roomID
        self.text = text
        self.reply = reply
    }
}

/// Unsent messages, apart from the cache: that one is dropped on any schema change, and these are the one
/// thing that must survive. Schema changes here need real migrations: add one, never edit an old one.
public struct OutboxDatabase: Sendable {
    public let writer: any DatabaseWriter

    /// In memory, for tests and previews.
    public init() throws { try self.init(DatabaseQueue()) }

    public init(at file: URL) throws { try self.init(DatabasePool(path: file.path)) }

    private init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "outbox") { t in
                t.autoIncrementedPrimaryKey("sequence")
                t.column("localID", .text).notNull().unique()
                t.column("roomID", .text).notNull().indexed()
                t.column("createdAt", .integer).notNull()
                t.column("command", .text).notNull()
                t.column("params", .text).notNull()
                t.column("txnID", .text).notNull()
                t.column("startTs", .integer).notNull()
                t.column("state", .text).notNull()
                t.column("maybeDelivered", .boolean).notNull()
                t.column("error", .text)
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: "outbox") { t in
                t.add(column: "file", .text)
                t.add(column: "encryptsFile", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "drafts") { t in
                t.primaryKey("roomID", .text)
                t.column("text", .text).notNull()
                t.column("reply", .text)
            }
        }
        try migrator.migrate(writer)
    }

    private static func one(_ localID: String) -> QueryInterfaceRequest<OutboxEntry> {
        OutboxEntry.filter(Column("localID") == localID)
    }

    /// In the order they were sent, whatever the clock did meanwhile.
    private static func inRoom(_ roomID: String) -> QueryInterfaceRequest<OutboxEntry> {
        OutboxEntry.filter(Column("roomID") == roomID).order(Column("sequence"))
    }

    public func insert(_ entry: OutboxEntry) async throws { try await writer.write { try entry.insert($0) } }

    public func entry(_ localID: String) async throws -> OutboxEntry? {
        try await writer.read { try Self.one(localID).fetchOne($0) }
    }

    /// Saves changes to an entry. One the user discarded meanwhile stays gone.
    public func update(_ entry: OutboxEntry) async throws {
        _ = try await writer.write { db in
            try Self.one(entry.localID).updateAll(
                db,
                Column("params").set(to: entry.params), Column("file").set(to: entry.file),
                Column("txnID").set(to: entry.txnID), Column("startTs").set(to: entry.startTs),
                Column("state").set(to: entry.state.rawValue),
                Column("maybeDelivered").set(to: entry.maybeDelivered), Column("error").set(to: entry.error)
            )
        }
    }

    public func delete(_ localID: String) async throws {
        _ = try await writer.write { try Self.one(localID).deleteAll($0) }
    }

    /// The oldest entry still to send in a room.
    public func nextQueued(in roomID: String) async throws -> OutboxEntry? {
        try await writer.read { db in
            try Self.inRoom(roomID).filter(Column("state") == OutboxEntry.State.queued.rawValue).fetchOne(db)
        }
    }

    /// Every file still needed.
    public func files() async throws -> Set<String> {
        try await writer.read { try String.fetchSet($0, sql: "SELECT file FROM outbox WHERE file IS NOT NULL") }
    }

    public func draft(in roomID: String) async throws -> Draft? {
        try await writer.read { try Draft.fetchOne($0, key: roomID) }
    }

    /// One with nothing in it is forgotten.
    public func save(_ draft: Draft) async throws {
        try await writer.write { db in
            if draft.text.isEmpty, draft.reply == nil {
                _ = try Draft.deleteOne(db, key: draft.roomID)
            } else {
                try draft.save(db)
            }
        }
    }

    public func roomsWithQueued() async throws -> [String] {
        try await writer.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT roomID FROM outbox WHERE state = 'queued'")
        }
    }

    public func entries(in roomID: String) async throws -> [OutboxEntry] {
        try await writer.read { try Self.inRoom(roomID).fetchAll($0) }
    }

    /// A room's entries now, and again on every change.
    public func observe(_ roomID: String) -> AsyncValueObservation<[OutboxEntry]> {
        ValueObservation.tracking { try Self.inRoom(roomID).fetchAll($0) }.removeDuplicates().values(in: writer)
    }
}
