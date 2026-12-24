/// Everything the `/sse` stream can deliver, decoded.
public enum GomuksEvent: Sendable, Equatable {
    /// First message of every connection: identifies this backend run and our SSE listener.
    case runID(RunID)
    case clientState(ClientState)
    /// Health of gomuks' own /sync loop against the homeserver.
    case syncStatus(SyncStatus)
    /// Token for `/_gomuks/media` URLs (`?image_auth=`), valid 1 h; re-sent every 30 min.
    case imageAuthToken(String)
    case sync(SyncComplete)
    /// All initial or resume data has been sent; everything after this is live.
    case initComplete
    case eventsDecrypted(EventsDecrypted)
    case typing(Typing)
    /// Outcome of a message send started over `/exec`.
    case sendComplete(SendComplete)
    /// A command this client doesn't model (yet). Kept so nothing is silently dropped.
    case unknown(command: String, data: JSONValue?)
}

public struct RunID: Sendable, Equatable, JSONDecodable {
    public var runID: String
    public var listenerID: Int64

    public init(json: JSONValue) throws {
        runID = try json.required("run_id", in: Self.self, \.string)
        listenerID = json.int64("listener_id")
    }
}

public struct ClientState: Sendable, Equatable, JSONDecodable {
    public var isInitialized: Bool
    public var isLoggedIn: Bool
    public var isVerified: Bool
    public var userID: String?
    public var deviceID: String?
    public var homeserverURL: String?
    public var displayName: String?
    public var avatarURL: String?

    public init(json: JSONValue) throws {
        isInitialized = json.bool("is_initialized")
        isLoggedIn = json.bool("is_logged_in")
        isVerified = json.bool("is_verified")
        userID = json.string("user_id")
        deviceID = json.string("device_id")
        homeserverURL = json.string("homeserver_url")
        displayName = json.string("displayname")
        avatarURL = json.string("avatar_url")
    }
}

public struct SyncStatus: Sendable, Equatable, JSONDecodable {
    public var type: String
    public var error: String?
    public var errorCount: Int
    public var lastSync: Int64

    public init(json: JSONValue) throws {
        type = try json.required("type", in: Self.self, \.string)
        error = json.string("error")
        errorCount = json.int("error_count")
        lastSync = json.int64("last_sync")
    }
}

public struct EventsDecrypted: Sendable, Equatable, JSONDecodable {
    public var roomID: String
    public var previewEventRowID: Int64
    public var sortingTimestamp: Int64
    public var events: [Event]

    public init(json: JSONValue) throws {
        roomID = try json.required("room_id", in: Self.self, \.string)
        previewEventRowID = json.int64("preview_event_rowid")
        sortingTimestamp = json.int64("sorting_timestamp")
        events = try json.list("events")
    }
}

public struct Typing: Sendable, Equatable, JSONDecodable {
    public var roomID: String
    public var userIDs: [String]

    public init(json: JSONValue) throws {
        roomID = try json.required("room_id", in: Self.self, \.string)
        userIDs = json.strings("user_ids") ?? []
    }
}

public struct SendComplete: Sendable, Equatable, JSONDecodable {
    public var event: Event?
    /// Whatever gomuks serialised; nil when the send succeeded.
    public var error: JSONValue?

    public init(json: JSONValue) throws {
        event = try json.value("event")
        error = json["error"].flatMap { $0.isNull ? nil : $0 }
    }
}

/// One line of the stream. `requestID` is 0 for per-connection messages, and a strictly decreasing
/// negative number for buffered events — the value to resume and acknowledge from.
public struct GomuksFrame: Sendable, Equatable {
    public var command: String
    public var requestID: Int64
    public var event: GomuksEvent

    public init(command: String, requestID: Int64, event: GomuksEvent) {
        self.command = command
        self.requestID = requestID
        self.event = event
    }
}
