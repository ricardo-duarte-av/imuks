import Foundation
import GRDB

/// One account's cache of its gomuks. Disposable: on any schema change it's dropped and rebuilt by a full
/// sync, as its `sync_meta` goes with it. No migrations.
public struct CacheDatabase: Sendable {
    /// Bump on any change to the tables below.
    static let schemaVersion = 1

    public let writer: any DatabaseWriter

    /// In memory, for tests and previews.
    public init() throws { try self.init(DatabaseQueue()) }

    public init(at file: URL) throws { try self.init(DatabasePool(path: file.path)) }

    private init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        let current = try writer.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 }
        guard current != Self.schemaVersion else { return }
        try writer.erase()
        try writer.write { db in
            try Self.createTables(db)
            try db.execute(sql: "PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    private static func createTables(_ db: Database) throws {
        try db.create(table: "rooms") { t in
            t.primaryKey("roomID", .text)
            t.column("name", .text)
            t.column("nameQuality", .integer).notNull()
            t.column("avatar", .text)
            t.column("explicitAvatar", .boolean).notNull()
            t.column("topic", .text)
            t.column("canonicalAlias", .text)
            t.column("dmUserID", .text).indexed()
            t.column("roomType", .text)
            t.column("isSpace", .boolean).notNull()
            t.column("encrypted", .boolean).notNull()
            t.column("replacementRoom", .text)
            t.column("heroes", .text).notNull()
            t.column("joinedMembers", .integer)
            t.column("invitedMembers", .integer)
            t.column("hasMemberList", .boolean).notNull()
            t.column("previewEventRowID", .integer).notNull()
            t.column("sortingTs", .integer).notNull().indexed()
            t.column("unreadHighlights", .integer).notNull()
            t.column("unreadNotifications", .integer).notNull()
            t.column("unreadMessages", .integer).notNull()
            t.column("markedUnread", .boolean).notNull()
            t.column("generation", .integer).notNull().indexed()
        }
        try db.create(table: "space_edges") { t in
            t.column("spaceID", .text).notNull()
            t.column("childID", .text).notNull().indexed()
            t.column("order", .text).notNull()
            t.column("suggested", .boolean).notNull()
            t.column("canonical", .boolean).notNull()
            t.primaryKey(["spaceID", "childID"])
        }
        try db.create(table: "top_level_spaces") { t in
            t.primaryKey("roomID", .text)
            t.column("position", .integer).notNull()
        }
        try db.create(table: "events") { t in
            t.primaryKey("rowID", .integer)
            t.column("roomID", .text).notNull().indexed()
            t.column("eventID", .text).notNull().indexed()
            t.column("sender", .text).notNull()
            t.column("type", .text).notNull()
            t.column("stateKey", .text)
            t.column("timestamp", .integer).notNull()
            t.column("content", .text).notNull()
            t.column("unsigned", .text)
            t.column("previewText", .text)
            t.column("previewHTML", .text)
            t.column("relatesTo", .text)
            t.column("relationType", .text)
            t.column("redactedBy", .text)
            t.column("reactions", .text)
            t.column("lastEditRowID", .integer)
            t.column("transactionID", .text)
            t.column("sendError", .text)
            t.column("decryptionError", .text)
        }
        try db.create(table: "room_state") { t in
            t.column("roomID", .text).notNull()
            t.column("type", .text).notNull()
            t.column("stateKey", .text).notNull()
            t.column("eventRowID", .integer).notNull().indexed()
            t.primaryKey(["roomID", "type", "stateKey"])
        }
        try db.create(table: "account_data") { t in
            t.column("roomID", .text).notNull()
            t.column("type", .text).notNull()
            t.column("content", .text).notNull()
            t.column("generation", .integer).notNull().indexed()
            t.primaryKey(["roomID", "type"])
        }
        try db.create(table: "invited_rooms") { t in
            t.primaryKey("roomID", .text)
            t.column("createdAt", .integer).notNull()
            t.column("name", .text)
            t.column("avatar", .text)
            t.column("inviter", .text)
            t.column("isDirect", .boolean).notNull()
            t.column("inviteState", .text).notNull()
            t.column("generation", .integer).notNull().indexed()
        }
        try db.create(table: "sync_meta") { t in
            t.primaryKey("id", .integer)
            t.column("userID", .text)
            t.column("deviceID", .text)
            t.column("displayName", .text)
            t.column("avatar", .text)
            t.column("runID", .text)
            t.column("lastRequestID", .integer).notNull()
            t.column("listenerID", .integer).notNull()
            t.column("lastServerTs", .integer).notNull()
            t.column("pendingServerTs", .integer).notNull()
            t.column("fullSyncInProgress", .boolean).notNull()
            t.column("lastFullSyncAt", .integer).notNull()
            t.column("generation", .integer).notNull()
        }
    }

    /// Empties every table, inside the caller's transaction.
    public static func wipe(_ db: Database) throws {
        let tables = try String.fetchAll(
            db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
        )
        for table in tables { try db.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier)") }
    }
}
