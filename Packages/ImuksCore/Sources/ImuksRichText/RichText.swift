/// A block-level piece of a formatted message.
public indirect enum RichBlock: Sendable, Equatable {
    case paragraph(RichText)
    case heading(level: Int, RichText)
    case quote([RichBlock])
    case code(CodeBlock)
    case list(ordered: Bool, start: Int, items: [[RichBlock]])
    case rule
    /// Display maths: its LaTeX, and the text to show when it can't be drawn.
    case maths(latex: String, fallback: String)
    case picture(Picture)
}

public struct CodeBlock: Sendable, Equatable {
    public struct Run: Sendable, Equatable {
        public var text: String
        /// gomuks' syntax highlighting: a Chroma token class, e.g. `kd`.
        public var token: String?
    }

    public var runs: [Run]
    /// As the sender tagged it.
    public var language: String?

    public var text: String { runs.map(\.text).joined() }
}

/// A sized image (not an emoji), in points; `link` when it's wrapped in one.
public struct Picture: Sendable, Equatable {
    public var mxc: String
    public var width: Int
    public var height: Int
    public var alt: String
    public var link: RichText.Link?
}

/// Text in runs of one style each. Says what a run is, not how it looks: colours and fonts are the UI's.
public struct RichText: Sendable, Equatable {
    public struct Style: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let bold = Style(rawValue: 1)
        public static let italic = Style(rawValue: 2)
        public static let underline = Style(rawValue: 4)
        public static let strikethrough = Style(rawValue: 8)
        public static let code = Style(rawValue: 16)
        public static let superscript = Style(rawValue: 32)
        public static let `subscript` = Style(rawValue: 64)
        /// Why something is hidden, in front of a spoiler: small and muted.
        public static let spoilerReason = Style(rawValue: 128)
    }

    public enum Link: Sendable, Hashable {
        /// http(s) or mailto.
        case web(String)
        /// A user, room or message, shown as a pill: a `matrix:` URI or a matrix.to link.
        case mention(String)
        /// An `mxc://` URI in the text: opens like media.
        case media(String)
    }

    /// Drawn in place of its run's text, which is what to show or read out instead.
    public enum Inline: Sendable, Hashable {
        /// A custom emoji, or an image that doesn't say its size: at text height.
        case image(mxc: String)
        case maths(latex: String)
    }

    public struct Attributes: Sendable, Hashable {
        public var style: Style = []
        /// 0xRRGGBB, as the sender chose.
        public var color: UInt32?
        public var background: UInt32?
        public var link: Link?
        /// Which of the message's spoilers this is part of: each is revealed on its own.
        public var spoiler: Int?
        public var inline: Inline?

        public init() {}
    }

    public struct Run: Sendable, Equatable {
        public var text: String
        public var attributes: Attributes
    }

    public private(set) var runs: [Run] = []

    public init() {}
    public init(_ text: String) { append(text, Attributes()) }

    public var text: String { runs.map(\.text).joined() }
    /// Nothing in it would be seen.
    public var isBlank: Bool { runs.allSatisfy { $0.text.isBlank && $0.attributes.inline == nil } }

    public mutating func append(_ text: String, _ attributes: Attributes) {
        guard !text.isEmpty else { return }
        if let last = runs.last, last.attributes == attributes, attributes.inline == nil {
            runs[runs.count - 1].text += text
        } else {
            runs.append(Run(text: text, attributes: attributes))
        }
    }

    public mutating func append(_ other: RichText) {
        for run in other.runs { append(run.text, run.attributes) }
    }

    /// Without the characters at its ends that `edge` picks.
    func trimmed(_ edge: (Character) -> Bool) -> RichText {
        var out = self
        while let first = out.runs.first, first.attributes.inline == nil {
            out.runs[0].text = String(first.text.drop(while: edge))
            guard out.runs[0].text.isEmpty else { break }
            out.runs.removeFirst()
        }
        while let last = out.runs.last, last.attributes.inline == nil {
            let end = last.text.lastIndex { !edge($0) }
            out.runs[out.runs.count - 1].text = end.map { String(last.text[...$0]) } ?? ""
            guard end == nil else { break }
            out.runs.removeLast()
        }
        return out
    }
}

extension RichText {
    /// Plain text with its web addresses and `mxc://` URIs made links, for messages gomuks hasn't (our own
    /// before they're sent).
    public static func linkified(_ body: String) -> RichText {
        var out = RichText()
        var rest = body[...]
        var plain = ""
        while !rest.isEmpty {
            if let link = webLink(rest) ?? mxcLink(rest) {
                out.append(plain, Attributes())
                plain = ""
                let url = String(link.text)
                var attributes = Attributes()
                attributes.link = link.isMedia ? .media(url) : .web(url)
                out.append(url, attributes)
                rest = rest[link.text.endIndex...]
            } else {
                plain.append(rest.removeFirst())
            }
        }
        out.append(plain, Attributes())
        return out
    }

    private static func webLink(_ text: Substring) -> (text: Substring, isMedia: Bool)? {
        guard text.first == "h", let scheme = ["https://", "http://"].first(where: text.hasPrefix) else { return nil }
        var link = text.prefix { !$0.isWhitespace && !"<>\"'".contains($0) }
        // The end of a sentence isn't part of the address, nor is a bracket around it.
        while let last = link.last, ".,;:!?)]".contains(last) {
            if last == ")", link.count(where: { $0 == "(" }) >= link.count(where: { $0 == ")" }) { break }
            link.removeLast()
        }
        return link.count > scheme.count ? (link, false) : nil
    }

    private static func mxcLink(_ text: Substring) -> (text: Substring, isMedia: Bool)? {
        guard text.first == "m", text.hasPrefix("mxc://") else { return nil }
        let server = text.dropFirst(6).prefix { $0.isASCII && ($0.isLetter || $0.isNumber || ".-:[]".contains($0)) }
        guard !server.isEmpty, text[server.endIndex...].first == "/" else { return nil }
        let id = text[server.endIndex...].dropFirst()
            .prefix { $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }
        return id.isEmpty ? nil : (text[..<id.endIndex], true)
    }
}

extension [RichBlock] {
    /// The message as a few lines of text (a reply's quote, the room list): inline styling kept, never the
    /// markdown that made it. Pictures show their alt text.
    public var snippet: RichText {
        var out = RichText()
        for (index, line) in flatMap(\.lines).enumerated() {
            if index > 0 { out.append("\n", .init()) }
            out.append(line)
        }
        return out
    }
}

extension RichBlock {
    fileprivate var lines: [RichText] {
        switch self {
        case .paragraph(let text), .heading(_, let text): return [text]
        case .quote(let blocks): return blocks.flatMap(\.lines)
        case .code(let code):
            var text = RichText()
            var attributes = RichText.Attributes()
            attributes.style = .code
            text.append(code.text, attributes)
            return [text]
        case .list(let ordered, let start, let items):
            return items.enumerated().flatMap { index, item in
                var lines = item.flatMap(\.lines)
                if let first = lines.first {
                    lines[0] = RichText(ordered ? "\(start + index). " : "• ")
                    lines[0].append(first)
                }
                return lines
            }
        case .rule: return []
        case .maths(_, let fallback): return [RichText(fallback)]
        case .picture(let picture): return picture.alt.isBlank ? [] : [RichText(picture.alt)]
        }
    }
}
