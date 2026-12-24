import GRDB
import GomuksProtocol
import ImuksDatabase
import ImuksRichText

/// Everything the home screen shows, as of one sync: its tabs can never disagree.
public struct RoomList: Sendable, Equatable {
    /// Every joined room that isn't a space, DMs included, most recently active first.
    public internal(set) var rooms: [RoomSummary] = []
    /// Top-level ones, in gomuks' order.
    public internal(set) var spaces: [SpaceSummary] = []
    public internal(set) var profile: OwnProfile?
    /// False until the first sync is in: no rooms doesn't mean that there are none.
    public internal(set) var isComplete = false
    public internal(set) var chatsUnread = RoomsUnread()
    public internal(set) var dmsUnread = RoomsUnread()
    public internal(set) var spacesUnread = RoomsUnread()
    /// Space → its direct children, in the space's order.
    var children: [String: [String]] = [:]
    /// Every joined space, top-level or not.
    var allSpaces: [String: SpaceSummary] = [:]

    public init() {}

    public var directMessages: [RoomSummary] { rooms.filter(\.isDirect) }

    public func space(_ id: String) -> SpaceSummary? { allSpaces[id] }

    public func subspaces(of id: String) -> [SpaceSummary] { (children[id] ?? []).compactMap { allSpaces[$0] } }

    /// The rooms anywhere below a space, most recently active first.
    public func rooms(in space: String) -> [RoomSummary] {
        let below = descendants(of: [space])
        return rooms.filter { below.contains($0.id) }
    }

    /// Each once: a room can be in several spaces, and spaces can contain each other.
    private func descendants(of spaces: [String]) -> Set<String> {
        var found: Set<String> = []
        var waiting = spaces
        while let next = waiting.popLast() {
            for child in children[next] ?? [] where found.insert(child).inserted { waiting.append(child) }
        }
        return found
    }
}

public struct RoomSummary: Sendable, Equatable, Identifiable {
    public enum Preview: Sendable, Equatable {
        case text(RichText)
        case sticker
        /// Couldn't be decrypted (yet).
        case encrypted
    }

    public var id: String
    public var name: String
    public var avatar: String?
    /// The other person, in a DM.
    public var dmUserID: String?
    public var isEncrypted = false
    /// It was upgraded: talk has moved to another room.
    public var isReplaced = false
    public var preview: Preview?
    public var previewSender: String?
    public var isPreviewMine = false
    public var timestamp: Int64 = 0
    public var unread = Unread()
    public var isLowPriority = false
    public var isFavourite = false

    public var isDirect: Bool { dmUserID != nil }
}

public struct Unread: Sendable, Equatable {
    public enum Badge: Sendable, Equatable {
        /// Something new, but nothing that notifies.
        case dot
        case count(Int)
        case mention(Int)
    }

    public var messages = 0
    public var notifications = 0
    public var highlights = 0
    public var isMarked = false

    public var isAny: Bool { messages > 0 || notifications > 0 || highlights > 0 || isMarked }

    public var badge: Badge? {
        if highlights > 0 { return .mention(max(highlights, notifications)) }
        if notifications > 0 { return .count(notifications) }
        return isAny ? .dot : nil
    }
}

/// How many rooms have something unread, not how many messages.
public struct RoomsUnread: Sendable, Equatable {
    public internal(set) var any = 0
    /// Notifying or mentioning.
    public internal(set) var notifying = 0
    public internal(set) var mentioning = 0

    init(_ rooms: some Sequence<RoomSummary> = []) {
        for room in rooms {
            if room.unread.isAny { any += 1 }
            if room.unread.notifications > 0 || room.unread.highlights > 0 { notifying += 1 }
            if room.unread.highlights > 0 { mentioning += 1 }
        }
    }
}

public struct SpaceSummary: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var avatar: String?
    public var rooms = 0
    public var unread = RoomsUnread()
}

public struct OwnProfile: Sendable, Equatable {
    public var userID: String
    public var name: String
    public var avatar: String?
}

// MARK: - From the database

extension RoomList {
    /// The list now, then after each sync that changes it. A slow reader skips to the latest.
    public static func observe(_ database: CacheDatabase) -> AsyncValueObservation<RoomList> {
        ValueObservation.tracking(fetch).removeDuplicates()
            .values(in: database.writer, bufferingPolicy: .bufferingNewest(1))
    }

    @Sendable static func fetch(_ db: Database) throws -> RoomList {
        var list = RoomList()
        let meta = try SyncMetaRecord.fetchOne(db, key: 0)
        if let meta, let userID = meta.userID {
            list.profile = OwnProfile(userID: userID, name: meta.displayName ?? localpart(userID), avatar: meta.avatar)
        }
        list.isComplete = (meta?.lastServerTs ?? 0) != 0

        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT r.roomID, r.name, r.canonicalAlias, r.avatar, r.dmUserID, r.isSpace, r.encrypted,
                    r.replacementRoom, r.sortingTs, r.unreadMessages, r.unreadNotifications, r.unreadHighlights,
                    r.markedUnread, e.type, e.sender, e.previewText, e.previewHTML, e.timestamp,
                    (SELECT json_extract(m.content, '$.displayname')
                        FROM room_state s JOIN events m ON m.rowID = s.eventRowID
                        WHERE s.roomID = r.roomID AND s.type = 'm.room.member' AND s.stateKey = e.sender) AS senderName,
                    t.content AS tags
                FROM rooms r LEFT JOIN events e ON e.rowID = r.previewEventRowID
                    LEFT JOIN account_data t ON t.roomID = r.roomID AND t.type = 'm.tag'
                ORDER BY r.sortingTs DESC, r.roomID
                """
        )
        while let row = try rows.next() {
            if row["isSpace"] {
                let space = SpaceSummary(
                    id: row["roomID"], name: row["name"] ?? row["canonicalAlias"] ?? row["roomID"], avatar: row["avatar"]
                )
                list.allSpaces[space.id] = space
            } else {
                list.rooms.append(RoomSummary(row, me: meta?.userID))
            }
        }
        let edges = try Row.fetchCursor(
            db, sql: #"SELECT spaceID, childID FROM space_edges ORDER BY "order" = '', "order", childID"#
        )
        while let row = try edges.next() { list.children[row["spaceID"], default: []].append(row["childID"]) }

        for id in try String.fetchAll(db, sql: "SELECT roomID FROM top_level_spaces ORDER BY position") {
            guard var space = list.allSpaces[id] else { continue }
            let rooms = list.rooms(in: id)
            space.rooms = rooms.count
            space.unread = RoomsUnread(rooms)
            list.spaces.append(space)
            list.allSpaces[id] = space
        }
        let inSpaces = list.descendants(of: list.spaces.map(\.id))
        list.chatsUnread = RoomsUnread(list.rooms)
        list.dmsUnread = RoomsUnread(list.rooms.lazy.filter(\.isDirect))
        list.spacesUnread = RoomsUnread(list.rooms.lazy.filter { inSpaces.contains($0.id) })
        return list
    }
}

extension RoomSummary {
    fileprivate init(_ row: Row, me: String?) {
        id = row["roomID"]
        name = row["name"] ?? row["canonicalAlias"] ?? id
        avatar = row["avatar"]
        dmUserID = row["dmUserID"]
        isEncrypted = row["encrypted"]
        isReplaced = (row["replacementRoom"] as String?) != nil
        timestamp = max(row["sortingTs"] as Int64, (row["timestamp"] as Int64?) ?? 0)
        unread = Unread(
            messages: row["unreadMessages"], notifications: row["unreadNotifications"],
            highlights: row["unreadHighlights"], isMarked: row["markedUnread"]
        )
        if let tags = row["tags"] as String?, let tags = try? JSONValue(parsing: tags)["tags"]?.object {
            isFavourite = tags["m.favourite"] != nil
            isLowPriority = tags["m.lowpriority"] != nil
        }
        guard let sender = row["sender"] as String?, let type = row["type"] as String? else { return }
        previewSender = (row["senderName"] as String?).nonBlank ?? localpart(sender)
        isPreviewMine = sender == me
        if type == "m.sticker" {
            preview = .sticker
        } else if type == "m.room.encrypted" {
            preview = .encrypted
        } else if let html = row["previewHTML"] as String? {
            var parser = HTMLParser()
            parser.showsImages = false
            preview = .text(parser.parse(html).snippet)
        } else if let text = row["previewText"] as String? {
            preview = .text(RichText(text))
        }
    }
}
