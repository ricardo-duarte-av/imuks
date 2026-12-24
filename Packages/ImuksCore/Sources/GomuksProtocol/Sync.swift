// Wire types for gomuks' `sync_complete`. Field docs say how each field must be applied: replace vs.
// merge matters.

/// One `sync_complete` payload. The initial sync arrives as several of these (≤100 rooms each).
public struct SyncComplete: Sendable, Equatable, JSONDecodable {
    /// Timestamp to pass back as `last_server_ts` for a catch-up sync after a long disconnect.
    public var serverTimestamp: Int64 = 0
    /// True when this payload is a catch-up (delta since `last_server_ts`), not a full snapshot.
    public var catchup = false
    /// Throw away everything cached before applying this payload.
    public var clearState = false
    /// Changed global account data; each entry replaces the old content entirely.
    public var accountData: [String: AccountData] = [:]
    public var rooms: [String: SyncRoom] = [:]
    /// Rooms the user left; delete everything about them.
    public var leftRooms: [String] = []
    public var invitedRooms: [InvitedRoom] = []
    /// Per space, the complete list of child edges: replaces the previous list for that space.
    public var spaceEdges: [String: [SpaceEdge]] = [:]
    /// When non-nil, the complete list of top-level spaces (replace, don't merge).
    public var topLevelSpaces: [String]?
    /// To-device events, only while `listen_to_device` is on (MatrixRTC media keys).
    public var toDevice: [ToDeviceEvent] = []

    public init() {}

    public init(json: JSONValue) throws {
        serverTimestamp = json.int64("server_timestamp")
        catchup = json.bool("catchup")
        clearState = json.bool("clear_state")
        accountData = try json.map("account_data")
        rooms = try json.map("rooms")
        leftRooms = json.strings("left_rooms") ?? []
        invitedRooms = try json.list("invited_rooms")
        spaceEdges = try json.listMap("space_edges")
        topLevelSpaces = json.strings("top_level_spaces")
        toDevice = try json.list("to_device")
    }
}

/// A to-device event gomuks didn't consume itself; `encrypted` when it arrived Olm-encrypted.
public struct ToDeviceEvent: Sendable, Equatable, JSONDecodable {
    public var sender: String
    public var type: String
    public var content: JSONObject
    public var encrypted: Bool

    public init(json: JSONValue) throws {
        sender = try json.required("sender", in: Self.self, \.string)
        type = try json.required("type", in: Self.self, \.string)
        content = json.object("content") ?? [:]
        encrypted = json.bool("encrypted")
    }
}

public struct SyncRoom: Sendable, Equatable, JSONDecodable {
    /// Replaces the cached room metadata entirely.
    public var meta: Room?
    /// Timeline additions, appended — unless `reset`, in which case they replace the timeline.
    public var timeline: [TimelineRowTuple] = []
    public var reset = false
    /// state type → state key → event rowid; deep-merged into the existing state map.
    public var state: [String: [String: Int64]] = [:]
    public var accountData: [String: AccountData] = [:]
    /// Events referenced by `timeline`, `state`, previews etc. May repeat events already known.
    public var events: [Event] = []
    /// event ID → receipts; keep only the newest receipt per user.
    public var receipts: [String: [Receipt]] = [:]
    public var dismissNotifications = false
    public var dismissUpTo: String?
    public var dismissUpToTs: Int64 = 0
    public var notifications: [SyncNotification] = []
    /// Rowids (in `events`) of new MSC4354 sticky events that aren't in `timeline`.
    public var sticky: [Int64] = []

    public init() {}

    public init(json: JSONValue) throws {
        meta = try json.value("meta")
        timeline = try json.list("timeline")
        reset = json.bool("reset")
        state = (json.object("state") ?? [:]).mapValues { ($0.object ?? [:]).compactMapValues(\.int64) }
        accountData = try json.map("account_data")
        events = try json.list("events")
        receipts = try json.listMap("receipts")
        dismissNotifications = json.bool("dismiss_notifications")
        dismissUpTo = json.string("dismiss_up_to")
        dismissUpToTs = json.int64("dismiss_up_to_ts")
        notifications = try json.list("notifications")
        sticky = json["sticky"]?.array?.compactMap(\.int64) ?? []
    }
}

/// Room metadata.
public struct Room: Sendable, Equatable, JSONDecodable {
    public static let spaceType = "m.space"

    public var roomID: String
    public var creationContent: JSONObject?
    public var tombstone: JSONObject?
    public var name: String?
    public var nameQuality = 0
    public var avatar: String?
    public var explicitAvatar = false
    public var dmUserID: String?
    public var topic: String?
    public var canonicalAlias: String?
    public var lazyLoadSummary: LazyLoadSummary?
    public var encryptionEvent: JSONObject?
    public var hasMemberList = false
    public var previewEventRowID: Int64 = 0
    public var sortingTimestamp: Int64 = 0
    public var unreadHighlights = 0
    public var unreadNotifications = 0
    public var unreadMessages = 0
    public var markedUnread: Bool?

    /// `m.room.create` → `type`; `"m.space"` for spaces.
    public var roomType: String? { creationContent?["type"]?.string }
    public var isSpace: Bool { roomType == Self.spaceType }

    public init(roomID: String) { self.roomID = roomID }

    public init(json: JSONValue) throws {
        roomID = try json.required("room_id", in: Self.self, \.string)
        creationContent = json.object("creation_content")
        tombstone = json.object("tombstone")
        name = json.string("name")
        nameQuality = json.int("name_quality")
        avatar = json.string("avatar")
        explicitAvatar = json.bool("explicit_avatar")
        dmUserID = json.string("dm_user_id")
        topic = json.string("topic")
        canonicalAlias = json.string("canonical_alias")
        lazyLoadSummary = try json.value("lazy_load_summary")
        encryptionEvent = json.object("encryption_event")
        hasMemberList = json.bool("has_member_list")
        previewEventRowID = json.int64("preview_event_rowid")
        sortingTimestamp = json.int64("sorting_timestamp")
        unreadHighlights = json.int("unread_highlights")
        unreadNotifications = json.int("unread_notifications")
        unreadMessages = json.int("unread_messages")
        markedUnread = json["marked_unread"]?.bool
    }
}

public struct LazyLoadSummary: Sendable, Equatable, JSONDecodable {
    public var heroes: [String]
    public var joinedMemberCount: Int?
    public var invitedMemberCount: Int?

    public init(json: JSONValue) throws {
        heroes = json.strings("m.heroes") ?? []
        joinedMemberCount = json["m.joined_member_count"]?.int
        invitedMemberCount = json["m.invited_member_count"]?.int
    }
}

/// A place in a room's timeline. Negative timeline row IDs are valid: they are back-paginated history.
public struct TimelineRowTuple: Sendable, Equatable, JSONDecodable {
    public var timelineRowID: Int64
    public var eventRowID: Int64

    public init(timelineRowID: Int64, eventRowID: Int64) {
        self.timelineRowID = timelineRowID
        self.eventRowID = eventRowID
    }

    public init(json: JSONValue) throws {
        timelineRowID = try json.required("timeline_rowid", in: Self.self, \.int64)
        eventRowID = try json.required("event_rowid", in: Self.self, \.int64)
    }
}

/// A gomuks event row. For encrypted events, `decrypted` holds the cleartext.
public struct Event: Sendable, Equatable, JSONDecodable {
    public var rowID: Int64
    public var timelineRowID: Int64 = 0
    public var roomID: String
    public var eventID: String
    public var sender: String
    public var type: String
    public var stateKey: String?
    public var timestamp: Int64 = 0
    public var content: JSONObject = [:]
    public var decrypted: JSONObject?
    public var decryptedType: String?
    public var unsigned: JSONObject?
    public var localContent: LocalContent?
    public var transactionID: String?
    public var redactedBy: String?
    public var relatesTo: String?
    public var relationType: String?
    public var decryptionError: String?
    public var sendError: String?
    /// A local echo gomuks hasn't finished sending yet.
    public var pending = false
    /// Reaction key → count, aggregated by gomuks. Keys may be `mxc://` URIs (custom emoji).
    public var reactions: [String: Int]?
    /// Reaction key → our own reactions' event IDs.
    public var ownReactions: [String: [String]] = [:]
    public var lastEditRowID: Int64?
    public var unreadType = 0
    /// MSC4354: how long after `timestamp` this event stays sticky; nil for ordinary events.
    public var stickyDurationMs: Int64?

    /// The type to render: the decrypted type for encrypted events.
    public var effectiveType: String { decryptedType ?? type }
    /// The content to render: the decrypted content for encrypted events.
    public var effectiveContent: JSONObject { decrypted ?? content }

    public init(rowID: Int64, roomID: String, eventID: String, sender: String, type: String) {
        self.rowID = rowID
        self.roomID = roomID
        self.eventID = eventID
        self.sender = sender
        self.type = type
    }

    public init(json: JSONValue) throws {
        rowID = try json.required("rowid", in: Self.self, \.int64)
        timelineRowID = json.int64("timeline_rowid")
        roomID = try json.required("room_id", in: Self.self, \.string)
        eventID = try json.required("event_id", in: Self.self, \.string)
        sender = try json.required("sender", in: Self.self, \.string)
        type = try json.required("type", in: Self.self, \.string)
        stateKey = json.string("state_key")
        timestamp = json.int64("timestamp")
        content = json.object("content") ?? [:]
        decrypted = json.object("decrypted")
        decryptedType = json.string("decrypted_type")
        unsigned = json.object("unsigned")
        localContent = try json.value("local_content")
        transactionID = json.string("transaction_id")
        redactedBy = json.string("redacted_by")
        relatesTo = json.string("relates_to")
        relationType = json.string("relation_type")
        decryptionError = json.string("decryption_error")
        sendError = json.string("send_error")
        pending = json.bool("pending")
        reactions = json.object("reactions")?.compactMapValues(\.int)
        ownReactions = (json.object("own_reactions") ?? [:]).mapValues { ($0.array ?? []).compactMap(\.string) }
        lastEditRowID = json["last_edit_rowid"]?.int64
        unreadType = json.int("unread_type")
        stickyDurationMs = json["sticky_duration_ms"]?.int64
    }
}

/// Client-side data gomuks derives for an event.
public struct LocalContent: Sendable, Equatable, JSONDecodable {
    public var sanitizedHTML: String?
    /// Plain-text preview for the room list and notifications.
    public var previewText: String?
    public var wasPlaintext = false
    public var bigEmoji = false
    public var hasMath = false
    public var editSource: String?
    public var pushRuleID: String?

    public init() {}

    public init(json: JSONValue) throws {
        sanitizedHTML = json.string("sanitized_html")
        previewText = json.string("preview_text")
        wasPlaintext = json.bool("was_plaintext")
        bigEmoji = json.bool("big_emoji")
        hasMath = json.bool("has_math")
        editSource = json.string("edit_source")
        pushRuleID = json.string("push_rule_id")
    }
}

public struct SpaceEdge: Sendable, Equatable, JSONDecodable {
    public var spaceID: String?
    public var childID: String
    public var childEventRowID: Int64
    public var order: String
    public var suggested: Bool
    public var parentEventRowID: Int64
    public var canonical: Bool

    public init(json: JSONValue) throws {
        spaceID = json.string("space_id")
        childID = try json.required("child_id", in: Self.self, \.string)
        childEventRowID = json.int64("child_event_rowid")
        order = json.string("order") ?? ""
        suggested = json.bool("suggested")
        parentEventRowID = json.int64("parent_event_rowid")
        canonical = json.bool("canonical")
    }
}

public struct Receipt: Sendable, Equatable, JSONDecodable {
    public var roomID: String?
    public var userID: String
    public var receiptType: String
    public var threadID: String?
    public var eventID: String
    public var timestamp: Int64

    public init(userID: String, receiptType: String, eventID: String, timestamp: Int64, threadID: String? = nil) {
        self.userID = userID
        self.receiptType = receiptType
        self.eventID = eventID
        self.timestamp = timestamp
        self.threadID = threadID
    }

    public init(json: JSONValue) throws {
        roomID = json.string("room_id")
        userID = try json.required("user_id", in: Self.self, \.string)
        receiptType = try json.required("receipt_type", in: Self.self, \.string)
        threadID = json.string("thread_id")
        eventID = try json.required("event_id", in: Self.self, \.string)
        timestamp = json.int64("timestamp")
    }
}

public struct AccountData: Sendable, Equatable, JSONDecodable {
    public var userID: String
    public var roomID: String?
    public var type: String
    public var content: JSONObject

    public init(json: JSONValue) throws {
        userID = json.string("user_id") ?? ""
        roomID = json.string("room_id")
        type = try json.required("type", in: Self.self, \.string)
        content = json.object("content") ?? [:]
    }
}

public struct InvitedRoom: Sendable, Equatable, JSONDecodable {
    public var roomID: String
    public var createdAt: Int64
    public var inviteState: [JSONObject]

    public init(json: JSONValue) throws {
        roomID = try json.required("room_id", in: Self.self, \.string)
        createdAt = json.int64("created_at")
        inviteState = json["invite_state"]?.array?.compactMap(\.object) ?? []
    }
}

public struct SyncNotification: Sendable, Equatable, JSONDecodable {
    public var eventRowID: Int64
    public var sound: Bool
    public var highlight: Bool

    public init(json: JSONValue) throws {
        eventRowID = try json.required("event_rowid", in: Self.self, \.int64)
        sound = json.bool("sound")
        highlight = json.bool("highlight")
    }
}
