import Foundation
import GomuksProtocol

/// What the timeline shows, in order.
public enum TimelineItem: Sendable, Equatable, Identifiable {
    case message(MessageItem)
    case stateChange(StateChangeItem)
    case hidden(HiddenItem)
    /// The start of a day.
    case day(Date)
    /// Where reading stopped when the room was opened: what follows is new.
    case unread

    /// Stable across updates.
    public var id: String {
        switch self {
        case .message(let item): item.key.map { "o:\($0)" } ?? "e:\(item.rowID)"
        case .stateChange(let item): "e:\(item.rowID)"
        case .hidden(let item): "e:\(item.rowID)"
        case .day(let day): "day:\(Int64(day.timeIntervalSince1970))"
        case .unread: "unread"
        }
    }

    /// nil for what isn't an event.
    public var eventID: String? {
        switch self {
        case .message(let item): item.eventID
        case .stateChange(let item): item.eventID
        case .hidden(let item): item.eventID
        case .day, .unread: nil
        }
    }

    public var timestamp: Int64? {
        switch self {
        case .message(let item): item.timestamp
        case .stateChange(let item): item.timestamp
        case .hidden(let item): item.timestamp
        case .day, .unread: nil
        }
    }
}

/// A sender's profile in one room (its `m.room.member` state).
public struct MemberProfile: Sendable, Equatable {
    public var displayName: String?
    public var avatar: String?

    public init(displayName: String? = nil, avatar: String? = nil) {
        self.displayName = displayName
        self.avatar = avatar
    }
}

public struct MessageItem: Sendable, Equatable {
    public var rowID: Int64
    public var eventID: String
    public var sender: SenderLabel
    public var avatar: String?
    public var isMine: Bool
    public var timestamp: Int64
    public var content: MessageContent
    public var reply: ReplyPreview?
    public var reactions: [Reaction]
    public var isEdited: Bool
    /// First and last of a run of messages from the same sender (and per-message profile).
    public var isFirstInGroup = true
    public var isLastInGroup = true
    /// Who has read up to here: not us, not the sender, latest first.
    public var readBy: [Reader] = []
    public var sendState: SendState
    /// Set for one sent in this run of the app: see `TimelineSnapshot.keys`.
    var key: String?
    /// What to send again, or throw away, when it didn't get through.
    public var unsent: Unsent?
    /// Ours and editable: what to put in the composer. gomuks' record of what was typed, else the body.
    public var editSource: String?
    /// In a thread: its root.
    public var thread: ReplyPreview?
    /// A thread's root: how many messages the thread has.
    public var threadReplies: Int
    public var linkPreviews: [LinkPreview]
    /// It names us or the whole room, or a push rule highlighted it.
    public var mentionsMe: Bool
    public var isSoftFailed: Bool

    /// The homeserver has it: it can be answered, reacted to and deleted.
    public var isAtServer: Bool { eventID.hasPrefix("$") }

    /// `/me`: an action line, outside the bubbles and their groups.
    public var isEmote: Bool {
        if case .text(let text) = content { text.kind == .emote } else { false }
    }
}

/// A membership or room change, shown as a line. Like any event it can be replied and reacted to.
public struct StateChangeItem: Sendable, Equatable {
    public var rowID: Int64
    public var eventID: String
    public var sender: SenderLabel
    public var avatar: String?
    public var change: RoomChange
    public var timestamp: Int64
    public var reactions: [Reaction]
    public var readBy: [Reader] = []
    public var isSoftFailed: Bool
}

/// An event with nothing of its own to show (a reaction, an edit, an unknown type): only its type, for those
/// who ask to see them.
public struct HiddenItem: Sendable, Equatable {
    public var rowID: Int64
    public var eventID: String
    public var sender: SenderLabel
    public var avatar: String?
    public var isMine: Bool
    public var type: String
    public var timestamp: Int64
    public var reactions: [Reaction]
    public var isSoftFailed: Bool
}

public enum RoomChange: Sendable, Equatable {
    case joined
    case left
    case invited(String)
    case kicked(String, reason: String?)
    case banned(String, reason: String?)
    case unbanned(String)
    /// nil where that one didn't change.
    case profile(name: Difference?, avatar: Difference?)
    case roomName(String?)
    case roomTopic(String?)
    case roomAvatar
    case roomCreated
    case encryptionEnabled
    /// The room was upgraded, and talk moved to `room` if it says.
    case replaced(room: String?, message: String?)

    public struct Difference: Sendable, Equatable {
        public var old: String?
        public var new: String?
    }
}

public enum MessageContent: Sendable, Equatable {
    case text(FormattedText)
    case image(Media, caption: FormattedText?)
    case video(Media, caption: FormattedText?)
    case audio(Audio)
    case file(Media, caption: FormattedText?)
    case sticker(Media)
    /// Several images, videos, sounds or files sent as one (MSC4274).
    case gallery([MessageContent], caption: FormattedText?)
    case location(body: String, geoURI: String?)
    case redacted
    case undecryptable(reason: String?)
    /// Something this version doesn't know, with the text its sender gave for that case.
    case unsupported(type: String, body: String?)

    /// The one file it carries, if any.
    public var media: Media? {
        switch self {
        case .image(let media, _), .video(let media, _), .file(let media, _), .sticker(let media): media
        case .audio(let audio): audio.media
        default: nil
        }
    }
}

public struct FormattedText: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case text, notice, emote }

    public var body: String
    /// For `HTMLParser`; nil for plain text.
    public var html: String?
    public var kind = Kind.text
    /// Nothing but a few emoji: shown large.
    public var isBigEmoji = false
    /// `html` is plain text gomuks made links in: its line breaks are meant.
    public var isPlain = false
}

public struct Media: Sendable, Equatable {
    /// What decrypts a file: gomuks needs to be told for those it holds no key for (gallery items).
    public struct Keys: Sendable, Hashable {
        public var key: String
        public var iv: String
        public var sha256: String
    }

    public var mxc: String
    public var isEncrypted: Bool
    public var mimeType: String?
    public var width: Int?
    public var height: Int?
    public var size: Int64?
    public var blurhash: String?
    public var thumbnail: String?
    public var isThumbnailEncrypted = false
    public var name: String?
    /// Hidden until tapped (MSC4193).
    public var isSpoiler = false
    public var spoilerReason: String?
    public var keys: Keys?
    public var thumbnailKeys: Keys?
}

public struct Audio: Sendable, Equatable {
    public var media: Media
    public var durationMs: Int64?
    /// Loudness over time, 0 to 1 where 1 is its loudest; empty if not given.
    public var waveform: [Double]
    /// A voice message, not a music file or the like.
    public var isVoice: Bool
}

/// A link's preview, as the sender bundled it.
public struct LinkPreview: Sendable, Equatable {
    public var url: String
    public var title: String?
    public var description: String?
    public var image: Media?
}

public struct ReplyPreview: Sendable, Equatable {
    public enum Content: Sendable, Equatable {
        case text(FormattedText)
        /// Anything can be replied to, not only messages with text.
        case media(MessageContent)
        case reaction(String?)
        case change(RoomChange)
        case pinsChanged
        case permissionsChanged
        case redacted
        case undecryptable
        case other(type: String)
    }

    public var eventID: String
    /// nil while the event isn't loaded.
    public var sender: SenderLabel?
    public var content: Content?
}

/// Who a message is from: its sender, or a per-message profile (MSC4144: bridges and bots speaking for
/// someone), shown as "profile via sender".
public struct SenderLabel: Sendable, Equatable {
    public var userID: String
    /// The sender's name in the room, else the local part of their ID.
    public var userName: String
    public var profileID: String?
    public var profileName: String?

    public var shownName: String { profileName ?? userName }
}

public enum SendState: Sendable, Equatable {
    case sent
    case sending
    /// gomuks or the homeserver refused it.
    case failed(String)
    /// The connection went before gomuks answered: it may have been sent, or not.
    case unknown
}

/// Where a message (or an edit of one) that isn't sent yet is waiting.
public enum Unsent: Sendable, Equatable {
    /// In our outbox, under this ID.
    case here(String)
    /// At gomuks, under this transaction ID.
    case atGomuks(String)
}

public struct Reader: Sendable, Equatable {
    public var userID: String
    public var name: String
    public var avatar: String?
    public var timestamp: Int64
}

public struct Reaction: Sendable, Equatable {
    /// An emoji or any text; an `mxc://` URI for a custom emoji.
    public var key: String
    public var count: Int
    /// Ours with this key, if we hold it: what to redact to take it back.
    public var myEventID: String?

    public var isMine: Bool { myEventID != nil }
    public var isImage: Bool { key.hasPrefix("mxc://") }
}

/// What the timeline leaves out, from gomuks' preferences.
public struct TimelineOptions: Sendable, Equatable {
    public var showsRedacted = true
    public var showsMembership = true
    public var showsProfileChanges = true
    public var showsDays = true
    public var showsReceipts = true
    public var showsHidden = true
    public var showsLinkPreviews = true

    public init() {}

    func shows(_ item: TimelineItem) -> Bool {
        switch item {
        case .message(let message): showsRedacted || message.content != .redacted
        case .hidden: showsHidden
        case .day: showsDays
        case .unread: true
        case .stateChange(let item):
            switch item.change {
            case .joined, .left, .invited, .kicked, .banned, .unbanned: showsMembership
            case .profile: showsProfileChanges
            default: true
            }
        }
    }
}
