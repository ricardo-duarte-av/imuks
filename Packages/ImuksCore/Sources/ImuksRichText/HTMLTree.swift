/// Just enough HTML for messages: tolerant of whatever a sender wrote, and bounded, since gomuks' sanitised
/// HTML isn't always there and the sender's own is then what's parsed.
enum HTMLNode: Equatable {
    case text(String)
    case element(HTMLElement)
}

struct HTMLElement: Equatable {
    var name: String
    var attributes: [String: String] = [:]
    var children: [HTMLNode] = []

    subscript(attribute: String) -> String { attributes[attribute] ?? "" }
    func has(_ attribute: String) -> Bool { attributes[attribute] != nil }

    var classes: [String] { self["class"].split(whereSeparator: \.isWhitespace).map(String.init) }

    /// The `style` attribute's declarations.
    var style: [String: String] {
        var style: [String: String] = [:]
        for declaration in self["style"].split(separator: ";") {
            guard let colon = declaration.firstIndex(of: ":") else { continue }
            let value = declaration[declaration.index(after: colon)...]
            style[declaration[..<colon].trimmed.lowercased()] = value.trimmed
        }
        return style
    }

    var isHidden: Bool { style["display"] == "none" }

    var childElements: [HTMLElement] {
        children.compactMap { if case .element(let element) = $0 { element } else { nil } }
    }

    /// All the text inside, as written.
    var wholeText: String {
        children.map { child in
            switch child {
            case .text(let text): text
            case .element(let element): element.wholeText
            }
        }.joined()
    }
}

extension StringProtocol {
    var trimmed: String {
        guard let start = firstIndex(where: { !$0.isWhitespace }), let end = lastIndex(where: { !$0.isWhitespace })
        else { return "" }
        return String(self[start...end])
    }
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

struct HTMLTreeParser {
    /// Deeper elements are dropped, their content kept: what walks the tree recurses, and a message must
    /// not be able to overflow the stack.
    static let maxDepth = 64

    private static let void: Set = ["br", "hr", "img", "wbr", "input", "meta", "link", "col", "source"]
    /// Never shown: code, and the quote old clients put in front of a reply.
    private static let dropped: Set = ["script", "style", "title", "head", "template", "mx-reply"]
    /// A start tag that ends an open paragraph.
    private static let endsParagraph: Set = [
        "p", "div", "ul", "ol", "blockquote", "pre", "table", "hr", "h1", "h2", "h3", "h4", "h5", "h6", "section",
        "article", "details", "figure",
    ]

    private let bytes: [UInt8]
    private var at = 0
    /// The open elements; the first is the document.
    private var open = [HTMLElement(name: "")]

    static func parse(_ html: String) -> [HTMLNode] {
        var parser = HTMLTreeParser(html)
        return parser.run()
    }

    private init(_ html: String) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(html.utf8.count)
        // Line ends as \n, as HTML has it.
        var previous: UInt8 = 0
        for byte in html.utf8 {
            if byte == UInt8(ascii: "\r") {
                bytes.append(UInt8(ascii: "\n"))
            } else if !(byte == UInt8(ascii: "\n") && previous == UInt8(ascii: "\r")) {
                bytes.append(byte)
            }
            previous = byte
        }
        self.bytes = bytes
    }

    private mutating func run() -> [HTMLNode] {
        var textStart = at
        while at < bytes.count {
            guard bytes[at] == UInt8(ascii: "<"), at + 1 < bytes.count else {
                at += 1
                continue
            }
            let next = bytes[at + 1]
            let isTag = next.isLetter || (next == UInt8(ascii: "/") && at + 2 < bytes.count && bytes[at + 2].isLetter)
            guard isTag || next == UInt8(ascii: "!") || next == UInt8(ascii: "?") else {
                at += 1 // a bare "<"
                continue
            }
            addText(textStart..<at)
            if next == UInt8(ascii: "/") {
                at += 2
                endTag()
            } else if isTag {
                at += 1
                startTag()
            } else {
                comment()
            }
            textStart = at
        }
        addText(textStart..<bytes.count)
        close(downTo: 1)
        return open[0].children
    }

    // MARK: Tokens

    private mutating func addText(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        var text = Self.decodeEntities(String(decoding: bytes[range], as: UTF8.self))
        // A line break right after <pre> is only there for the source to read well.
        if let last = open.last, last.name == "pre", last.children.isEmpty, text.hasPrefix("\n") { text.removeFirst() }
        if !text.isEmpty { open[open.count - 1].children.append(.text(text)) }
    }

    private mutating func comment() {
        if bytes[at...].starts(with: Array("<!--".utf8)) {
            at += 4
            while at < bytes.count, !bytes[at...].starts(with: Array("-->".utf8)) { at += 1 }
            at = min(at + 3, bytes.count)
        } else {
            skip { $0 != UInt8(ascii: ">") }
            at = min(at + 1, bytes.count)
        }
    }

    private mutating func endTag() {
        let name = readName()
        skip { $0 != UInt8(ascii: ">") }
        at = min(at + 1, bytes.count)
        if let index = open.lastIndex(where: { $0.name == name }), index > 0 { close(downTo: index) }
    }

    private mutating func startTag() {
        var element = HTMLElement(name: readName())
        while at < bytes.count, bytes[at] != UInt8(ascii: ">") {
            skip { $0.isSpace || $0 == UInt8(ascii: "/") }
            let start = at
            skip { !$0.isSpace && $0 != UInt8(ascii: "=") && $0 != UInt8(ascii: ">") && $0 != UInt8(ascii: "/") }
            let name = String(decoding: bytes[start..<at], as: UTF8.self).lowercased()
            skip(while: \.isSpace)
            var value = ""
            if at < bytes.count, bytes[at] == UInt8(ascii: "=") {
                at += 1
                skip(while: \.isSpace)
                value = readValue()
            }
            if !name.isEmpty, !element.has(name) { element.attributes[name] = value }
        }
        at = min(at + 1, bytes.count)

        if Self.dropped.contains(element.name) { return skipContent(of: element.name) }
        impliedEnds(before: element.name)
        if Self.void.contains(element.name) {
            open[open.count - 1].children.append(.element(element))
        } else if open.count <= Self.maxDepth {
            open.append(element)
        }
    }

    private mutating func readName() -> String {
        let start = at
        skip { !$0.isSpace && $0 != UInt8(ascii: ">") && $0 != UInt8(ascii: "/") }
        return String(decoding: bytes[start..<at], as: UTF8.self).lowercased()
    }

    private mutating func readValue() -> String {
        guard at < bytes.count else { return "" }
        let quote = bytes[at]
        let start: Int
        let end: Int
        if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
            at += 1
            start = at
            skip { $0 != quote }
            end = at
            at = min(at + 1, bytes.count)
        } else {
            start = at
            skip { !$0.isSpace && $0 != UInt8(ascii: ">") }
            end = at
        }
        return Self.decodeEntities(String(decoding: bytes[start..<end], as: UTF8.self))
    }

    private mutating func skip(while condition: (UInt8) -> Bool) {
        while at < bytes.count, condition(bytes[at]) { at += 1 }
    }

    private mutating func skipContent(of name: String) {
        let end = Array("</\(name)".utf8)
        while at < bytes.count {
            if bytes[at] == UInt8(ascii: "<"), at + end.count <= bytes.count,
                zip(bytes[at..<(at + end.count)], end).allSatisfy({ $0.lowercased == $1 })
            {
                skip { $0 != UInt8(ascii: ">") }
                at = min(at + 1, bytes.count)
                return
            }
            at += 1
        }
    }

    // MARK: The tree

    /// Ends the open elements from `index` on, each becoming a child of the one before.
    private mutating func close(downTo index: Int) {
        while open.count > index {
            let done = open.removeLast()
            open[open.count - 1].children.append(.element(done))
        }
    }

    /// The end tags HTML lets people leave out.
    private mutating func impliedEnds(before name: String) {
        switch name {
        case "li": closeOpen(["li"], within: ["ul", "ol"])
        case "td", "th": closeOpen(["td", "th"], within: ["tr", "table"])
        case "tr": closeOpen(["tr"], within: ["table"])
        case _ where Self.endsParagraph.contains(name): closeOpen(["p"], within: ["table", "td", "th", "li", "blockquote"])
        default: break
        }
    }

    private mutating func closeOpen(_ names: Set<String>, within limits: Set<String>) {
        for index in open.indices.dropFirst().reversed() {
            if names.contains(open[index].name) { return close(downTo: index) }
            if limits.contains(open[index].name) { return }
        }
    }

    // MARK: Entities

    static func decodeEntities(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "&")) else { return text }
        var out = ""
        var rest = text[...]
        while let start = rest.firstIndex(of: "&") {
            out += rest[..<start]
            rest = rest[start...]
            // The longest name known is short: a lone "&" mustn't search the whole message.
            if let end = rest.prefix(12).firstIndex(of: ";"),
                let decoded = entity(rest[rest.index(after: start)..<end])
            {
                out += decoded
                rest = rest[rest.index(after: end)...]
            } else {
                out += "&"
                rest = rest.dropFirst()
            }
        }
        return out + rest
    }

    private static func entity(_ name: Substring) -> String? {
        guard name.first == "#" else { return named[String(name)] }
        let digits = name.dropFirst()
        let isHex = digits.first == "x" || digits.first == "X"
        guard let code = isHex ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits) else { return nil }
        guard code != 0, let scalar = Unicode.Scalar(code) else { return "\u{FFFD}" }
        return String(Character(scalar))
    }

    /// The five gomuks can write (it uses the characters themselves otherwise), and the usual others.
    private static let named = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "ensp": "\u{2002}",
        "emsp": "\u{2003}", "thinsp": "\u{2009}", "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘",
        "rsquo": "’", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "bull": "•", "middot": "·",
        "copy": "©", "reg": "®", "trade": "™", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "deg": "°",
        "times": "×", "divide": "÷", "plusmn": "±", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓",
        "zwj": "\u{200D}", "zwnj": "\u{200C}", "shy": "\u{AD}", "sect": "§", "para": "¶",
    ]
}

extension UInt8 {
    fileprivate var isSpace: Bool { self == 0x20 || (0x09...0x0D).contains(self) }
    fileprivate var lowercased: UInt8 { (0x41...0x5A).contains(self) ? self + 0x20 : self }
    fileprivate var isLetter: Bool { (0x61...0x7A).contains(lowercased) }
}
