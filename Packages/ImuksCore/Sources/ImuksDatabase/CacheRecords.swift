import GRDB

// The local mirror of gomuks' state. Freshness rules (see SyncIngestor):
//  - rows that gomuks sends whole are *replaced*, never merged: an absent field means "removed";
//  - a full sync marks every row it delivers with the current generation and, at init_complete, deletes
//    whatever it didn't deliver (rooms left or removed while we were away);
//  - left rooms delete the room and everything hanging off it.

/// A row that's always written whole: writing it again replaces it.
public protocol CacheRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {}

extension CacheRecord {
    public static var persistenceConflictPolicy: PersistenceConflictPolicy {
        PersistenceConflictPolicy(insert: .replace, update: .replace)
    }
}

public struct RoomRecord: CacheRecord, Identifiable {
    public static let databaseTableName = "rooms"

    public var roomID: String
    public var name: String?
    public var nameQuality = 0
    /// `mxc://` URI.
    public var avatar: String?
    /// `avatar` is the room's own; if not, gomuks took it from the other person in a DM.
    public var explicitAvatar = false
    public var topic: String?
    public var canonicalAlias: String?
    public var dmUserID: String?
    /// `m.room.create` type, e.g. `m.space`.
    public var roomType: String?
    public var isSpace = false
    public var encrypted = false
    /// Room ID this one was upgraded to, if tombstoned.
    public var replacementRoom: String?
    /// Heroes as a newline-separated list of user IDs (display fallback for unnamed rooms).
    public var heroes = ""
    public var joinedMembers: Int?
    public var invitedMembers: Int?
    /// gomuks has the full member list (fetched once); until then, get_room_state must fetch it.
    public var hasMemberList = false
    public var previewEventRowID: Int64 = 0
    public var sortingTs: Int64 = 0
    public var unreadHighlights = 0
    public var unreadNotifications = 0
    public var unreadMessages = 0
    public var markedUnread = false
    public var generation: Int64

    public var id: String { roomID }

    public init(roomID: String, generation: Int64) {
        self.roomID = roomID
        self.generation = generation
    }
}

/// Complete child list per space; replaced wholesale whenever gomuks sends a space's edges.
public struct SpaceEdgeRecord: CacheRecord {
    public static let databaseTableName = "space_edges"

    public var spaceID: String
    public var childID: String
    public var order: String
    public var suggested: Bool
    public var canonical: Bool

    public init(spaceID: String, childID: String, order: String, suggested: Bool, canonical: Bool) {
        self.spaceID = spaceID
        self.childID = childID
        self.order = order
        self.suggested = suggested
        self.canonical = canonical
    }
}

/// Replaced wholesale whenever gomuks sends `top_level_spaces`.
public struct TopLevelSpaceRecord: CacheRecord {
    public static let databaseTableName = "top_level_spaces"

    public var roomID: String
    public var position: Int

    public init(roomID: String, position: Int) {
        self.roomID = roomID
        self.position = position
    }
}

/// Only what the room list needs to survive a restart: each room's preview event, and the member event of
/// each preview's sender (for per-room names). Timelines are never saved: they live in memory for the
/// session. Rows nothing refers to are pruned in every sync transaction. Keyed by gomuks' event rowid,
/// which is stable for the lifetime of the backend's database.
public struct EventRecord: CacheRecord {
    public static let databaseTableName = "events"

    public var rowID: Int64
    public var roomID: String
    public var eventID: String
    public var sender: String
    /// Effective type: the decrypted type for encrypted events.
    public var type: String
    public var stateKey: String?
    public var timestamp: Int64
    /// Effective (decrypted) content, as JSON.
    public var content: String
    public var unsigned: String?
    public var previewText: String?
    /// `previewText` with its formatting: gomuks' sanitised HTML, when the sender formatted it.
    public var previewHTML: String?
    public var relatesTo: String?
    public var relationType: String?
    public var redactedBy: String?
    /// Reaction key → count as JSON; keys may be `mxc://` URIs.
    public var reactions: String?
    public var lastEditRowID: Int64?
    public var transactionID: String?
    public var sendError: String?
    public var decryptionError: String?

    public init(
        rowID: Int64, roomID: String, eventID: String, sender: String, type: String, timestamp: Int64, content: String
    ) {
        self.rowID = rowID
        self.roomID = roomID
        self.eventID = eventID
        self.sender = sender
        self.type = type
        self.timestamp = timestamp
        self.content = content
    }
}

/// Member state only ((room, user) → member event rowid), deep-merged from syncs: enough to name preview
/// senders. Full room state is fetched fresh (get_room_state) whenever a room is opened.
public struct RoomStateRecord: CacheRecord {
    public static let databaseTableName = "room_state"

    public var roomID: String
    public var type: String
    public var stateKey: String
    public var eventRowID: Int64

    public init(roomID: String, type: String, stateKey: String, eventRowID: Int64) {
        self.roomID = roomID
        self.type = type
        self.stateKey = stateKey
        self.eventRowID = eventRowID
    }
}

/// Global (roomID = "") and per-room account data; content replaced wholesale.
public struct AccountDataRecord: CacheRecord {
    public static let databaseTableName = "account_data"

    public var roomID: String
    public var type: String
    public var content: String
    public var generation: Int64

    public init(roomID: String, type: String, content: String, generation: Int64) {
        self.roomID = roomID
        self.type = type
        self.content = content
        self.generation = generation
    }
}

public struct InvitedRoomRecord: CacheRecord, Identifiable {
    public static let databaseTableName = "invited_rooms"

    public var roomID: String
    public var createdAt: Int64
    public var name: String?
    public var avatar: String?
    public var inviter: String?
    public var isDirect: Bool
    /// Stripped invite state, as a JSON array.
    public var inviteState: String
    public var generation: Int64

    public var id: String { roomID }

    public init(
        roomID: String, createdAt: Int64, name: String?, avatar: String?, inviter: String?, isDirect: Bool,
        inviteState: String, generation: Int64
    ) {
        self.roomID = roomID
        self.createdAt = createdAt
        self.name = name
        self.avatar = avatar
        self.inviter = inviter
        self.isDirect = isDirect
        self.inviteState = inviteState
        self.generation = generation
    }
}

/// Single row describing what the cache contains and where the stream is up to. Written in the same
/// transaction as the data, so it can never claim more than the tables hold.
public struct SyncMetaRecord: CacheRecord {
    public static let databaseTableName = "sync_meta"

    public var id = 0
    /// Identity of the data: a different Matrix user or gomuks device means none of it applies.
    public var userID: String?
    public var deviceID: String?
    /// Our own profile (client_state on connect, refreshed with get_profile).
    public var displayName: String?
    public var avatar: String?
    public var runID: String?
    public var lastRequestID: Int64 = 0
    public var listenerID: Int64 = 0
    /// Catch-up point; 0 means "no complete sync yet: ask for a full one".
    public var lastServerTs: Int64 = 0
    /// Highest server timestamp seen during the full sync in progress; promoted at init_complete.
    public var pendingServerTs: Int64 = 0
    public var fullSyncInProgress = false
    public var lastFullSyncAt: Int64 = 0
    public var generation: Int64 = 0

    public init() {}
}
