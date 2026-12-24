/// `paginate` response. `events` are timeline events, newest first, each with its `timeline_rowid`
/// filled in (unlike sync_complete, which sends separate tuples). `relatedEvents` are events the page
/// refers to (reply targets, edits) that aren't themselves in this page.
public struct PaginationResponse: Sendable, Equatable, JSONDecodable {
    public var events: [Event] = []
    /// event ID → receipts for it.
    public var receipts: [String: [Receipt]] = [:]
    public var relatedEvents: [Event] = []
    /// Whether older events exist before this page.
    public var hasMore = false
    public var fromServer = false

    public init() {}

    public init(json: JSONValue) throws {
        events = try json.list("events")
        receipts = try json.listMap("receipts")
        relatedEvents = try json.list("related_events")
        hasMore = json.bool("has_more")
        fromServer = json.bool("from_server")
    }
}

/// `get_event_context`: the homeserver's `/context` around one event, processed (decrypted) by gomuks
/// but not part of its timeline — `before` is newest first, `after` oldest first.
public struct EventContextResponse: Sendable, Equatable, JSONDecodable {
    public var event: Event?
    public var before: [Event]
    public var after: [Event]
    public var relatedEvents: [Event]

    public init(json: JSONValue) throws {
        event = try json.value("event")
        before = try json.list("before")
        after = try json.list("after")
        relatedEvents = try json.list("related_events")
    }
}
