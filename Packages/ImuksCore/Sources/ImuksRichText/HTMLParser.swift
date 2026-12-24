/// Turns a message's HTML into blocks: gomuks' `sanitized_html`, or the sender's own when there's none.
///
/// gomuks rewrites some things on the way, and both forms are understood: mentions get a `hicli-matrix-uri*`
/// class, images its own media path, colours a `style`, spoilers the `hicli-spoiler` class, and maths a
/// `<hicli-math>` element.
public struct HTMLParser {
    /// Keep whitespace and line breaks as typed: for plain text gomuks only made links in (`was_plaintext`).
    /// Otherwise they collapse as in a browser, so that source indentation never shows.
    public var preservesWhitespace = false
    /// Off: images show as their alt text (gomuks' `show_inline_images`, and snippets).
    public var showsImages = true
    /// The name we gave whoever a mention's link points at, if we did.
    public var nameForMention: ((_ link: String) -> String?)?

    public init() {}

    public func parse(_ html: String) -> [RichBlock] {
        var builder = BlockBuilder(options: self)
        return builder.blocks(HTMLTreeParser.parse(html))
    }
}

private struct BlockBuilder {
    /// Table cells become lines of their own: a real table is more than a chat bubble can hold.
    private static let containers: Set = [
        "p", "div", "section", "article", "details", "summary", "figure", "figcaption", "table", "thead", "tbody",
        "tfoot", "tr", "td", "th", "caption",
    ]
    private static let headings: Set = ["h1", "h2", "h3", "h4", "h5", "h6"]
    /// Block elements that can turn up inside inline ones: each keeps a line of its own.
    private static let nestedBlocks = headings.union([
        "p", "div", "li", "ul", "ol", "blockquote", "pre", "tr", "table", "details", "summary",
    ])

    let options: HTMLParser
    private var spoilers = 0
    /// The text being written, and what it ends with, so that block edges leave no doubled spaces or lines.
    private var text = RichText()
    private var endsInSpace = true
    private var endsInNewline = true

    init(options: HTMLParser) { self.options = options }

    // MARK: Blocks

    mutating func blocks(_ nodes: [HTMLNode]) -> [RichBlock] {
        var out: [RichBlock] = []
        var inline: [HTMLNode] = []
        for node in nodes {
            if case .element(let element) = node, let found = block(element) {
                flush(&inline, into: &out)
                out += found
            } else {
                inline.append(node)
            }
        }
        flush(&inline, into: &out)
        return out
    }

    private mutating func flush(_ inline: inout [HTMLNode], into out: inout [RichBlock]) {
        guard !inline.isEmpty else { return }
        let text = inlineText(inline)
        if !text.isBlank { out.append(.paragraph(text)) }
        inline = []
    }

    /// The blocks an element makes; nil when it's inline and belongs to the running paragraph.
    private mutating func block(_ element: HTMLElement) -> [RichBlock]? {
        if let maths = displayMaths(element) { return [maths] }
        switch element.name {
        case _ where Self.containers.contains(element.name): return blocks(element.children)
        case "blockquote":
            let quoted = blocks(element.children)
            return quoted.isEmpty ? [] : [.quote(quoted)]
        case "pre": return [.code(codeBlock(element))]
        case "ul", "ol":
            let items = listItems(element)
            let start = Int(element["start"]) ?? 1
            return items.isEmpty ? [] : [.list(ordered: element.name == "ol", start: start, items: items)]
        case _ where Self.headings.contains(element.name):
            let text = inlineText(element.children)
            return text.isBlank ? [] : [.heading(level: Int(element.name.dropFirst()) ?? 1, text)]
        case "hr": return [.rule]
        default: return picture(element).map { [.picture($0)] }
        }
    }

    private mutating func listItems(_ list: HTMLElement) -> [[RichBlock]] {
        var items: [[RichBlock]] = []
        for child in list.childElements {
            if child.name == "li" {
                items.append(blocks(child.children))
            } else if child.name == "ul" || child.name == "ol", let nested = block(child) {
                // Often written beside the item it belongs to rather than inside it.
                if items.isEmpty { items.append(nested) } else { items[items.count - 1] += nested }
            }
        }
        return items.contains { !$0.isEmpty } ? items : []
    }

    private func displayMaths(_ element: HTMLElement) -> RichBlock? {
        let latex =
            switch element.name {
            case "hicli-math" where element["displaymode"] == "block": element["latex"]
            case "div": element["data-mx-maths"]
            default: ""
            }
        guard !latex.isBlank else { return nil }
        let fallback = element.wholeText.trimmed
        return .maths(latex: latex, fallback: fallback.isEmpty ? latex : fallback)
    }

    /// A sized image is a block of its own, as is a link around nothing but one (a banner): text flowing
    /// around something that tall would only look broken.
    private func picture(_ element: HTMLElement) -> Picture? {
        guard options.showsImages else { return nil }
        if element.name == "a" {
            let shown = element.children.filter { child in
                switch child {
                case .text(let text): !text.isBlank
                case .element(let element): !element.isHidden
                }
            }
            guard shown.count == 1, case .element(let image) = shown[0], image.name == "img" else { return nil }
            var picture = picture(image)
            if case .web(let url) = link(element) { picture?.link = .web(url) }
            return picture
        }
        guard element.name == "img", !isEmoji(element), let size = imageSize(element),
            let mxc = mxc(element["src"])
        else { return nil }
        return Picture(mxc: mxc, width: size.width, height: size.height, alt: alt(element), link: nil)
    }

    /// Chroma's highlighted lines (`span.line > span.ln + span.cl > span.<token>`, the line numbers empty),
    /// or a plain `<pre><code class="language-…">`.
    private func codeBlock(_ pre: HTMLElement) -> CodeBlock {
        /// Chroma's structure, and whitespace: no colour of their own.
        let structure: Set = ["chroma", "line", "cl", "ln", "w"]
        var runs: [CodeBlock.Run] = []
        var language: String?

        func walk(_ element: HTMLElement, _ token: String?) {
            var token = token
            for name in element.classes.reversed() {
                if name.hasPrefix("language-") {
                    language = language ?? String(name.dropFirst(9))
                } else if !structure.contains(name) {
                    token = name
                }
            }
            for child in element.children {
                switch child {
                case .element(let element): walk(element, token)
                case .text(let text):
                    if let last = runs.last, last.token == token {
                        runs[runs.count - 1].text += text
                    } else {
                        runs.append(.init(text: text, token: token))
                    }
                }
            }
        }
        for child in pre.children {
            switch child {
            case .element(let element): walk(element, nil)
            case .text(let text): runs.append(.init(text: text, token: nil))
            }
        }
        while let last = runs.last, last.text.last.map({ $0 == "\n" }) ?? true {
            if last.text.isEmpty { runs.removeLast() } else { runs[runs.count - 1].text.removeLast() }
        }
        return CodeBlock(runs: runs, language: language)
    }

    // MARK: Text

    private mutating func inlineText(_ nodes: [HTMLNode]) -> RichText {
        text = RichText()
        endsInSpace = true
        endsInNewline = true
        write(nodes, .init())
        // What block boundaries leave at the edges.
        let keepsSpaces = options.preservesWhitespace
        return text.trimmed { $0 == "\n" || ($0 == " " && !keepsSpaces) }
    }

    private mutating func write(_ nodes: [HTMLNode], _ attributes: RichText.Attributes) {
        for node in nodes {
            switch node {
            case .text(let text): write(text, attributes)
            // gomuks puts a hidden link in front of each inline image, for clients that show none.
            case .element(let element): if !element.isHidden { write(element, attributes) }
            }
        }
    }

    private mutating func write(_ value: String, _ attributes: RichText.Attributes) {
        guard !options.preservesWhitespace else {
            text.append(value, attributes)
            if let last = value.last {
                endsInSpace = last.isWhitespace
                endsInNewline = last == "\n"
            }
            return
        }
        var out = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            // Not a no-break space: people write those to keep them.
            if scalar == " " || ("\t"..."\r").contains(scalar) {
                if !endsInSpace { out.append(" ") }
                endsInSpace = true
            } else {
                out.append(scalar)
                endsInSpace = false
                endsInNewline = false
            }
        }
        text.append(String(out), attributes)
    }

    /// Text that never collapses.
    private mutating func writeVerbatim(_ value: String, _ attributes: RichText.Attributes) {
        guard !value.isEmpty else { return }
        text.append(value, attributes)
        endsInSpace = false
        endsInNewline = false
    }

    private mutating func newline() {
        text.append("\n", .init())
        endsInSpace = true
        endsInNewline = true
    }

    private mutating func write(_ element: HTMLElement, _ inherited: RichText.Attributes) {
        var attributes = inherited
        switch element.name {
        case "br": return newline()
        case "img": return writeImage(element, attributes)
        case "code":
            attributes.style.insert(.code)
            return writeVerbatim(element.wholeText, attributes)
        case "hicli-math", "span":
            if writeMaths(element, attributes) { return }
            if element.name == "span" { return writeSpan(element, attributes) }
        case "font": return writeSpan(element, attributes)
        case "a": return writeLink(element, attributes)
        case "b", "strong": attributes.style.insert(.bold)
        case "i", "em": attributes.style.insert(.italic)
        case "u", "ins": attributes.style.insert(.underline)
        case "s", "del", "strike": attributes.style.insert(.strikethrough)
        case "sup": attributes.style.insert(.superscript)
        case "sub": attributes.style.insert(.subscript)
        case _ where Self.nestedBlocks.contains(element.name):
            if !endsInNewline { newline() }
            if Self.headings.contains(element.name) { attributes.style.insert(.bold) }
            write(element.children, attributes)
            if !endsInNewline { newline() }
            return
        default: break
        }
        write(element.children, attributes)
    }

    private mutating func writeLink(_ element: HTMLElement, _ inherited: RichText.Attributes) {
        var attributes = inherited
        // A link this doesn't open (javascript:, say) is only its text.
        attributes.link = link(element) ?? inherited.link
        if case .mention(let target) = attributes.link, let name = options.nameForMention?(target) {
            let hasAt = element.wholeText.trimmed.hasPrefix("@")
            writeVerbatim(hasAt ? "@\(name)" : name, attributes)
        } else {
            write(element.children, attributes)
        }
    }

    private mutating func writeMaths(_ element: HTMLElement, _ inherited: RichText.Attributes) -> Bool {
        let latex = element[element.name == "span" ? "data-mx-maths" : "latex"]
        guard !latex.isBlank else { return false }
        var attributes = inherited
        attributes.inline = .maths(latex: latex)
        let fallback = element.wholeText.trimmed
        writeVerbatim(fallback.isEmpty ? latex : fallback, attributes)
        return true
    }

    private mutating func writeImage(_ element: HTMLElement, _ inherited: RichText.Attributes) {
        var attributes = inherited
        if options.showsImages, let mxc = mxc(element["src"]) { attributes.inline = .image(mxc: mxc) }
        let alt = alt(element)
        writeVerbatim(alt.isEmpty ? "🖼" : alt, attributes)
    }

    /// Colours and spoilers.
    private mutating func writeSpan(_ element: HTMLElement, _ inherited: RichText.Attributes) {
        var attributes = inherited
        let classes = element.classes
        // gomuks writes a spoiler's reason as a span of its own; the sender's HTML has it in the attribute.
        if classes.contains("spoiler-reason") { return writeReason(element.wholeText.trimmed, attributes) }
        if element.has("data-mx-spoiler") || classes.contains("hicli-spoiler") {
            writeReason(element["data-mx-spoiler"].trimmed, attributes)
            if attributes.spoiler == nil {
                attributes.spoiler = spoilers
                spoilers += 1
            }
        }
        let style = element.style
        let color = color(style["color"]) ?? color(element["data-mx-color"]) ?? color(element["color"])
        let background = self.color(style["background-color"]) ?? self.color(element["data-mx-bg-color"])
        attributes.color = color ?? attributes.color
        attributes.background = background ?? attributes.background
        write(element.children, attributes)
    }

    private mutating func writeReason(_ reason: String, _ inherited: RichText.Attributes) {
        guard !reason.isEmpty else { return }
        var attributes = inherited
        attributes.style.insert(.spoilerReason)
        writeVerbatim("(\(reason))", attributes)
        write(" ", attributes)
    }

    // MARK: Attributes

    private func link(_ element: HTMLElement) -> RichText.Link? {
        let href = element["href"].trimmed
        let lowercase = href.prefix(8).lowercased()
        let classes = element.classes
        if classes.contains(where: { $0.hasPrefix("hicli-matrix-uri") }) || lowercase.hasPrefix("matrix:")
            || href.hasPrefix("https://matrix.to/#/")
        {
            return .mention(href)
        }
        if classes.contains("hicli-mxc-url"), let mxc = mxc(element["data-mxc"]) ?? mxc(href) { return .media(mxc) }
        if lowercase.hasPrefix("mxc://") { return .media(href) }
        return ["http://", "https://", "mailto:"].contains(where: lowercase.hasPrefix) ? .web(href) : nil
    }

    private func isEmoji(_ image: HTMLElement) -> Bool {
        image.has("data-mx-emoticon") || image.classes.contains("hicli-custom-emoji")
    }

    private func alt(_ image: HTMLElement) -> String {
        let alt = image["alt"].trimmed
        return alt.isEmpty ? image["title"].trimmed : alt
    }

    /// An image's media, whose path gomuks rewrites to its own (`_gomuks/media/{server}/{id}?…`). Anything
    /// else is refused: loading from the web would tell its server who reads the message.
    private func mxc(_ source: String) -> String? {
        if source.hasPrefix("mxc://") { return source }
        var path = source.prefix { $0 != "?" }
        if path.first == "/" { path.removeFirst() }
        guard path.hasPrefix("_gomuks/media/") else { return nil }
        let parts = path.dropFirst(14).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return "mxc://\(parts[0])/\(parts[1])"
    }

    /// In points, fitted in 320×240 as gomuks does.
    private func imageSize(_ image: HTMLElement) -> (width: Int, height: Int)? {
        let style = image.style
        func length(_ name: String) -> Double? {
            let css = style[name].flatMap { $0.hasSuffix("px") ? Double($0.dropLast(2)) : nil }
            return (css ?? Double(image[name])).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        }
        guard let width = length("width"), let height = length("height") else { return nil }
        let scale = min(1, 320 / width, 240 / height)
        return (max(1, Int((width * scale).rounded())), max(1, Int((height * scale).rounded())))
    }

    /// `#rrggbb`, the only form Matrix has.
    private func color(_ value: String?) -> UInt32? {
        guard let value, value.count == 7, value.first == "#", value.dropFirst().allSatisfy(\.isHexDigit)
        else { return nil }
        return UInt32(value.dropFirst(), radix: 16)
    }
}
