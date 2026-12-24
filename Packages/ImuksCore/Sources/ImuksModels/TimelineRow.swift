import ImuksData
import ImuksDatabase
import ImuksRichText

/// A timeline item with its text already parsed, so that a row costs nothing to put on screen.
public nonisolated struct TimelineRow: Sendable, Equatable, Identifiable {
    public let item: TimelineItem
    /// The message's text or caption.
    public let blocks: [RichBlock]
    /// What the message it answers says.
    public let replyText: RichText?

    public var id: String { item.id }
    public var message: MessageItem? { if case .message(let message) = item { message } else { nil } }

    /// On one line, with spoilers left covered.
    var plainText: String {
        blocks.snippet.runs.map { run in
            run.attributes.spoiler == nil ? run.text : String(repeating: "▇", count: min(run.text.count, 12))
        }.joined()
    }

    init(_ item: TimelineItem, reusing old: TimelineRow?) {
        self.item = item
        guard case .message(let message) = item else {
            (blocks, replyText) = ([], nil)
            return
        }
        var previous: MessageItem?
        if case .message(let message) = old?.item { previous = message }
        if let old, let previous, previous.content == message.content {
            blocks = old.blocks
        } else {
            blocks = message.content.text.map(Self.parse) ?? []
        }
        if let old, let previous, previous.reply == message.reply {
            replyText = old.replyText
        } else if case .text(let text) = message.reply?.content {
            replyText = Self.parse(text, images: false).snippet
        } else {
            replyText = nil
        }
    }

    static func parse(_ text: FormattedText) -> [RichBlock] { parse(text, images: true) }

    private static func parse(_ text: FormattedText, images: Bool) -> [RichBlock] {
        guard let html = text.html else { return [.paragraph(.linkified(text.body))] }
        var parser = HTMLParser()
        parser.preservesWhitespace = text.isPlain
        parser.showsImages = images
        return parser.parse(html)
    }

    /// Newest first, for a list that starts at the bottom.
    @concurrent nonisolated static func rows(
        _ snapshot: TimelineSnapshot, unsent: [OutboxEntry], me: String?, members: [String: MemberProfile], readUpTo: String?,
        reusing old: [TimelineRow]
    ) async -> [TimelineRow] {
        let snapshot = snapshot.adding(unsent, me: me)
        var options = TimelineOptions()
        options.showsHidden = false
        var items = TimelineItemBuilder(me: me, options: options).build(snapshot, members: members)
        if let readUpTo, let read = snapshot.events.first(where: { $0.eventID == readUpTo }) {
            items.markUnread(after: read.timestamp)
        }
        let known = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return items.reversed().map { TimelineRow($0, reusing: known[$0.id]) }
    }
}

nonisolated extension MessageContent {
    /// Its text, or its caption.
    public var text: FormattedText? {
        switch self {
        case .text(let text): text
        case .image(_, let caption), .video(_, let caption), .file(_, let caption), .gallery(_, let caption): caption
        case .audio, .sticker, .location, .redacted, .undecryptable, .unsupported: nil
        }
    }
}

extension [TimelineItem] {
    /// Placed by time: what was read last may be something that isn't shown, such as a reaction.
    nonisolated mutating func markUnread(after timestamp: Int64) {
        guard var index = firstIndex(where: { ($0.timestamp ?? 0) > timestamp }), index > 0 else { return }
        // The day the new messages are from belongs to them.
        if case .day = self[index - 1] { index -= 1 }
        if index > 0 { insert(.unread, at: index) }
    }
}
