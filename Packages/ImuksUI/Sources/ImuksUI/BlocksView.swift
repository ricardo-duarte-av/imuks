import ImuksData
import ImuksRichText
import SwiftUI

/// A formatted message.
struct BlocksView: View {
    let blocks: [RichBlock]
    /// On the accent colour, in white.
    let isMine: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in view(block) }
        }
    }

    // Quotes and lists hold blocks themselves: AnyView is what lets the type refer to itself.
    private func view(_ block: RichBlock) -> AnyView {
        switch block {
        case .paragraph(let text): AnyView(RichTextView(text: text, isMine: isMine))
        case .heading(let level, let text):
            AnyView(
                RichTextView(text: text, isMine: isMine)
                    .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                    .accessibilityAddTraits(.isHeader)
            )
        case .quote(let blocks):
            AnyView(
                BlocksView(blocks: blocks, isMine: isMine)
                    .opacity(0.85)
                    .padding(.leading, 11)
                    .overlay(alignment: .leading) { Capsule().frame(width: 3).opacity(0.4) }
            )
        case .code(let code):
            AnyView(
                ScrollView(.horizontal) {
                    Text(verbatim: code.text).font(.footnote.monospaced()).fixedSize().padding(10)
                }
                .scrollIndicators(.hidden)
                .background(isMine ? Color.black.opacity(0.2) : Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
            )
        case .list(let ordered, let start, let items):
            AnyView(
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: ordered ? "\(start + index)." : "•").monospacedDigit()
                            BlocksView(blocks: item, isMine: isMine)
                        }
                    }
                }
            )
        case .rule: AnyView(Capsule().frame(height: 1).opacity(0.3))
        case .maths(_, let fallback): AnyView(Text(verbatim: fallback).font(.body.monospaced()))
        case .picture(let picture):
            AnyView(
                MediaImage(request: MediaRequest(mxc: picture.mxc), pixels: 900)
                    .aspectRatio(CGFloat(max(picture.width, 1)) / CGFloat(max(picture.height, 1)), contentMode: .fit)
                    .frame(maxWidth: CGFloat(min(picture.width, 260)))
                    .accessibilityLabel(Text(verbatim: picture.alt))
            )
        }
    }
}

/// Styled text with its custom emoji. Spoilers show when tapped.
struct RichTextView: View {
    private static let spoilerScheme = "imuks-spoiler"

    let text: RichText
    let isMine: Bool

    @State private var revealed: Set<Int> = []
    @State private var emoji: [String: UIImage] = [:]
    @Environment(\.media) private var media
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var emojiSize = 20

    var body: some View {
        styled
            .tint(isMine ? .white : .accentColor)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == Self.spoilerScheme else {
                    openURL(url)
                    return .handled
                }
                if let number = Int(url.absoluteString.split(separator: ":").last ?? "") { revealed.insert(number) }
                return .handled
            })
            .task(id: images) { await loadEmoji() }
    }

    private var images: [String] {
        text.runs.compactMap { if case .image(let mxc) = $0.attributes.inline { mxc } else { nil } }
    }

    private var styled: Text {
        var out = Text(verbatim: "")
        var part = AttributedString()
        for run in text.runs {
            if case .image(let mxc) = run.attributes.inline, let image = emoji[mxc] {
                let picture = Text(Image(uiImage: image)).baselineOffset(-emojiSize * 0.2).accessibilityLabel(Text(verbatim: run.text))
                out = Text("\(out)\(Text(part))\(picture)")
                part = AttributedString()
            } else {
                part.append(styled(run))
            }
        }
        return images.isEmpty ? Text(part) : Text("\(out)\(Text(part))")
    }

    private func styled(_ run: RichText.Run) -> AttributedString {
        let attributes = run.attributes
        if let spoiler = attributes.spoiler, !revealed.contains(spoiler) {
            // Not only its colour: the text would still be read out, and could be copied.
            var cover = AttributedString(String(repeating: "▇", count: min(max(run.text.count, 3), 16)))
            cover.link = URL(string: "\(Self.spoilerScheme):\(spoiler)")
            return cover
        }
        var part = AttributedString(run.text, style: attributes.style)
        if attributes.style.contains(.superscript) || attributes.style.contains(.subscript) {
            part.swiftUI.font = .caption
            part.swiftUI.baselineOffset = attributes.style.contains(.superscript) ? 6 : -3
        }
        if attributes.style.contains(.spoilerReason) { part.swiftUI.font = .caption }
        // Chosen for a plain background: on ours they could vanish.
        if !isMine {
            if let color = attributes.color { part.swiftUI.foregroundColor = Color(rgb: color) }
            if let color = attributes.background { part.swiftUI.backgroundColor = Color(rgb: color) }
        }
        switch attributes.link {
        case .web(let url):
            part.link = URL(string: url)
            part.swiftUI.underlineStyle = .single
        case .mention(let url):
            part.link = URL(string: url)
            part.swiftUI.backgroundColor = isMine ? .white.opacity(0.22) : .accentColor.opacity(0.16)
        case .media, nil: break
        }
        return part
    }

    private func loadEmoji() async {
        guard let media else { return }
        for mxc in Set(images) where emoji[mxc] == nil {
            if let image = await MediaImage.load(MediaRequest(mxc: mxc), from: media, pixels: 96) {
                let scale = image.size.height / emojiSize
                emoji[mxc] = image.cgImage.map { UIImage(cgImage: $0, scale: max(scale, 0.1), orientation: .up) }
            }
        }
    }
}

extension Color {
    /// Behind what we say, in light and dark alike: the accent colour of dark mode is too light for white text.
    static let bubble = Color(red: 0.31, green: 0.275, blue: 0.898)

    init(rgb: UInt32) {
        self.init(
            red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255
        )
    }
}
