import Testing

@testable import ImuksRichText

/// Ported from xmuks, plus the HTML parsing it left to jsoup.
struct HTMLParserTests {
    private func parse(_ html: String) -> [RichBlock] { HTMLParser().parse(html) }

    private func paragraph(_ html: String, _ parser: HTMLParser = HTMLParser()) -> RichText {
        let blocks = parser.parse(html)
        guard blocks.count == 1, case .paragraph(let text) = blocks[0] else {
            Issue.record("Not one paragraph: \(blocks)")
            return RichText()
        }
        return text
    }

    private func texts(_ blocks: [RichBlock]) -> [String] { blocks.map { [$0].snippet.text } }

    private func code(_ html: String) throws -> CodeBlock {
        guard case .code(let block) = try #require(parse(html).first) else { throw CancellationError() }
        return block
    }

    // MARK: Inline

    @Test func boldSpansLinksAndBreaks() {
        #expect(paragraph("one<br>two").text == "one\ntwo")
        let text = paragraph(#"hello <strong>world</strong> see <a href="https://example.org">this</a>"#)
        #expect(text.text == "hello world see this")
        #expect(text.runs.filter { $0.attributes.style == .bold }.map(\.text) == ["world"])
        #expect(text.runs.last?.attributes.link == .web("https://example.org"))
    }

    @Test func mxcLinksPointAtTheirMxcNotTheMediaPath() {
        let text = paragraph(
            #"Media <a class="hicli-mxc-url" data-mxc="mxc://a.org/dHRi" href="_gomuks/media/a.org/dHRi?encrypted=false">mxc://a.org/dHRi</a> was"#
        )
        #expect(text.text == "Media mxc://a.org/dHRi was")
        #expect(text.runs[1].attributes.link == .media("mxc://a.org/dHRi"))
    }

    @Test func mentionsAreMentionsAndJavascriptLinksAreNotLinks() {
        let text = paragraph(
            ##"<a href="matrix:u/bob:x" class="hicli-matrix-uri hicli-matrix-uri-user">Bob</a> <a href="javascript:alert(1)">x</a> <a href="https://matrix.to/#/@ann:x">Ann</a>"##
        )
        #expect(text.runs.map(\.text) == ["Bob", " x ", "Ann"])
        #expect(
            text.runs.map(\.attributes.link) == [.mention("matrix:u/bob:x"), nil, .mention("https://matrix.to/#/@ann:x")]
        )
    }

    @Test func mentionsShowTheNameWeGaveThemKeepingAnAtSign() {
        var parser = HTMLParser()
        parser.nameForMention = { $0.hasSuffix("@bob:x") ? "Bobby" : nil }
        func shown(_ user: String, _ text: String) -> String {
            paragraph(##"<a class="hicli-matrix-uri" href="https://matrix.to/#/\##(user)">\##(text)</a>"##, parser).text
        }
        #expect(shown("@bob:x", "Bob") == "Bobby")
        #expect(shown("@bob:x", "@bob") == "@Bobby")
        #expect(shown("@ann:x", "Ann") == "Ann")
    }

    @Test func spoilersAreNumberedAndColoursApply() {
        let text = paragraph(
            ##"<span data-mx-spoiler>one <b>bold</b></span> <span class="hicli-spoiler">two</span> <font data-mx-color="#ff0000">red</font> <span style="background-color: #000000;color: #39ff14;">M</span>"##
        )
        #expect(text.runs.filter { $0.attributes.spoiler == 0 }.map(\.text) == ["one ", "bold"])
        #expect(text.runs.filter { $0.attributes.spoiler == 1 }.map(\.text) == ["two"])
        #expect(text.runs.first { $0.text == "red" }?.attributes.color == 0xFF0000)
        #expect(text.runs.last?.attributes.color == 0x39FF14)
        #expect(text.runs.last?.attributes.background == 0)
    }

    @Test(arguments: [
        #"<span class="spoiler-reason">why</span><span class="hicli-spoiler">cw</span>"#,
        #"<span data-mx-spoiler="why">cw</span>"#,
    ])
    func aSpoilersReasonShowsInBrackets(html: String) {
        let text = paragraph(html)
        #expect(text.text == "(why) cw")
        #expect(text.runs.map(\.attributes.spoiler) == [nil, 0])
        #expect(text.runs[0].attributes.style == .spoilerReason)
    }

    @Test func customEmojiAreInlineAndTheirHiddenFallbackIsSkipped() {
        let raw = paragraph(#"nice <img data-mx-emoticon src="mxc://x/party" alt=":party:" height="32">"#)
        #expect(raw.text == "nice :party:")
        #expect(raw.runs.last?.attributes.inline == .image(mxc: "mxc://x/party"))
        let gomuks = paragraph(
            #"<a class="hicli-inline-img-fallback" style="display: none;" href="_gomuks/media/x.org/abc?encrypted=false">:s:</a><img alt=":s:" src="_gomuks/media/x.org/abc?encrypted=false" class="hicli-custom-emoji"><img alt=":s:" src="_gomuks/media/x.org/abc" class="hicli-custom-emoji"> hi"#
        )
        #expect(gomuks.text == ":s::s: hi")
        // Two of the same stay two.
        #expect(gomuks.runs.count(where: { $0.attributes.inline == .image(mxc: "mxc://x.org/abc") }) == 2)
    }

    @Test func imagesFromAnywhereButMatrixAreNeverLoaded() {
        let html = #"<img src="https://tracker.example/p.png" alt="[web]" width="9" height="9"> <img src="file:///x.png" alt="[file]">"#
        let text = paragraph(html)
        #expect(text.text == "[web] [file]")
        #expect(text.runs.allSatisfy { $0.attributes.inline == nil })
    }

    @Test func inlineMathsHoldsItsLatexWithAFallback() {
        let text = paragraph(#"area <hicli-math displaymode="inline" latex="\pi r^2">pi r squared</hicli-math> or <span data-mx-maths="a+b">a plus b</span>"#)
        #expect(text.text == "area pi r squared or a plus b")
        #expect(text.runs.compactMap(\.attributes.inline) == [.maths(latex: #"\pi r^2"#), .maths(latex: "a+b")])
    }

    // MARK: Whitespace

    @Test func whitespaceCollapsesLikeABrowserAndEmptyListsVanish() {
        let html = """
            <strong>[<a href="https://x.org">repo</a>]</strong> <a href="https://x.org/u">user</a>      pushed
                    <a href="https://x.org/c">0 commits</a>
                to
             v1.1.80 (new tag)<ul>  </ul>
            """
        #expect(paragraph(html).text == "[repo] user pushed 0 commits to v1.1.80 (new tag)")
        #expect(paragraph("a&nbsp;&nbsp;b").text == "a\u{A0}\u{A0}b")
    }

    @Test func plainTextKeepsItsLineBreaks() {
        var parser = HTMLParser()
        parser.preservesWhitespace = true
        #expect(paragraph("line one\r\n  line two", parser).text == "line one\n  line two")
    }

    // MARK: Blocks

    @Test func quotesCodeListsAndHeadings() {
        let blocks = parse(
            #"<h2>Title</h2><blockquote><p>quoted</p></blockquote><pre><code>val x = 1\#n</code></pre><ol start="3"><li>a</li><li>b</li></ol><hr><p>after</p>"#
        )
        #expect(
            blocks == [
                .heading(level: 2, RichText("Title")),
                .quote([.paragraph(RichText("quoted"))]),
                .code(CodeBlock(runs: [.init(text: "val x = 1")])),
                .list(ordered: true, start: 3, items: [[.paragraph(RichText("a"))], [.paragraph(RichText("b"))]]),
                .rule,
                .paragraph(RichText("after")),
            ]
        )
    }

    @Test func blocksInsideInlineElementsKeepTheirOwnLines() {
        #expect(paragraph(#"<div>Intro.<a href="https://x.org"><h2>APIs</h2></a>After</div>"#).text == "Intro.\nAPIs\nAfter")
    }

    @Test func tablesAndDetailsFlattenIntoParagraphs() {
        let html = "<table><tr><td>a</td><td>b</td></tr></table><details><summary>more</summary>hidden</details>"
        #expect(texts(parse(html)) == ["a", "b", "more", "hidden"])
    }

    @Test func sizedImagesAreBlocksEmojiAndSizelessOnesStayInline() {
        let blocks = parse(
            #"<img src="mxc://a/pic" class="hicli-inline-img" style="width: 320.00px; height: 99.00px;"><img src="mxc://a/raw" width="640" height="240" alt="raw"><img src="mxc://a/emo" class="hicli-custom-emoji" width="32" height="32"><img src="mxc://a/none">"#
        )
        #expect(blocks[0] == .picture(Picture(mxc: "mxc://a/pic", width: 320, height: 99, alt: "")))
        #expect(blocks[1] == .picture(Picture(mxc: "mxc://a/raw", width: 320, height: 120, alt: "raw")))
        guard case .paragraph(let text) = blocks[2] else { return #expect(Bool(false)) }
        #expect(text.runs.map(\.attributes.inline) == [.image(mxc: "mxc://a/emo"), .image(mxc: "mxc://a/none")])
    }

    @Test func aLinkAroundOnlyAPictureMakesALinkedPicture() {
        let html = #"<a href="https://v.net"> <img src="mxc://v/b" width="320" height="120" alt="v"></a>"#
        #expect(parse(html) == [.picture(Picture(mxc: "mxc://v/b", width: 320, height: 120, alt: "v", link: .web("https://v.net")))])
    }

    @Test func displayMathsIsABlock() {
        let blocks = parse(
            #"<p>before</p><hicli-math displaymode="block" latex="E=mc^2">E=mc^2</hicli-math><div data-mx-maths="x^2">x squared</div>"#
        )
        #expect(blocks.dropFirst() == [.maths(latex: "E=mc^2", fallback: "E=mc^2"), .maths(latex: "x^2", fallback: "x squared")])
    }

    @Test func highlightedCodeKeepsItsTextAndTokens() throws {
        let block = try code(
            #"<pre class="chroma"><code><span class="line"><span class="ln" data-linenum="1"></span><span class="cl"><span class="kd">val</span><span class="w"> </span><span class="nv">x</span>\#n</span></span><span class="line"><span class="cl"><span class="c1">// done</span>\#n</span></span></code></pre>"#
        )
        #expect(block.text == "val x\n// done")
        #expect(block.runs.filter { $0.token != nil }.map(\.token) == ["kd", "nv", "c1"])
        #expect(block.language == nil)
    }

    @Test func plainCodeKeepsItsLanguageAndIndentation() throws {
        let block = try code("<pre>\n<code class=\"language-kotlin\">  if (a &lt; b &amp;&amp; c) {}\n\n</code></pre>")
        #expect(block == CodeBlock(runs: [.init(text: "  if (a < b && c) {}")], language: "kotlin"))
    }

    // MARK: Whatever senders write

    @Test func leftOutAndCrossedTagsStillReadRight() {
        #expect(texts(parse("<p>one<p>two")) == ["one", "two"])
        #expect(texts(parse("<ul><li>a<li>b<ul><li>c</ul><li>d</ul>")) == ["• a\n• b\n• c\n• d"])
        #expect(texts(parse("<ul><li>a</li><ul><li>b</li></ul></ul>")) == ["• a\n• b"])
        #expect(paragraph("<b>x<i>y</b>z</i></p></div>").text == "xyz")
    }

    @Test func textThatOnlyLooksLikeHTMLStays() {
        #expect(paragraph("1 < 2 & 3 > 2 <3 &bogus; &#128512; &#x41; &#0;").text == "1 < 2 & 3 > 2 <3 &bogus; 😀 A \u{FFFD}")
        #expect(paragraph("a<!-- hidden --><script>alert('<b>')</script><style>b{}</style>b").text == "ab")
        #expect(paragraph("<mx-reply><blockquote>quoted</blockquote></mx-reply>answer").text == "answer")
    }

    @Test(arguments: ["<", "</", "<a", "<a href", "<a href=", "<a href=\"x", "<!--", "<!", "&", "&#;", "<b/", "</b", "<script>x"])
    func cutOffHTMLNeverCrashes(html: String) {
        _ = parse(html)
        _ = parse("text " + html)
    }

    /// Anyone can send a message like these: it must neither crash the app nor hang it.
    @Test func hostileMessagesAreHarmless() {
        let deep = 50_000
        #expect(
            texts(parse(String(repeating: "<blockquote>", count: deep) + "deep" + String(repeating: "</blockquote>", count: deep)))
                == ["deep"]
        )
        #expect(paragraph(String(repeating: "<b>", count: deep) + "bold").text == "bold")
        let took = ContinuousClock().measure {
            _ = parse(String(repeating: "&", count: 60_000))
            _ = parse(String(repeating: "<p", count: 30_000))
            _ = parse(String(repeating: "<!--", count: 15_000))
            _ = RichText.linkified(String(repeating: "https://a.b/(", count: 5_000))
            _ = RichText.linkified(String(repeating: ")", count: 60_000))
        }
        #expect(took < .seconds(5))
    }

    // MARK: Plain text and snippets

    @Test func plainTextLinksWebAddressesAndMxcURIs() {
        let body = "see mxc://example.org:8448/AbC_1-2. and https://example.org/x, (https://w.org/A_(b)) http:// done"
        let text = RichText.linkified(body)
        #expect(text.text == body)
        #expect(
            text.runs.compactMap(\.attributes.link) == [
                .media("mxc://example.org:8448/AbC_1-2"), .web("https://example.org/x"), .web("https://w.org/A_(b)"),
            ]
        )
    }

    @Test func snippetsRunBlocksTogether() {
        var parser = HTMLParser()
        parser.showsImages = false
        let snippet = parser.parse(
            #"<p>a <b>b</b></p><ol start="2"><li>c</li><li>d</li></ol><pre>e</pre><img src="mxc://a/b" width="9" height="9" alt="f">"#
        ).snippet
        #expect(snippet.text == "a b\n2. c\n3. d\ne\nf")
        #expect(snippet.runs.first { $0.text == "e" }?.attributes.style == .code)
    }
}
