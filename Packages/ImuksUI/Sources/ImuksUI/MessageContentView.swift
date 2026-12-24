import ImuksData
import ImuksRichText
import SwiftUI

/// What a message says or carries: what goes in its bubble.
struct MessageContentView: View {
    let content: MessageContent
    let blocks: [RichBlock]
    let isMine: Bool
    let context: TimelineContext

    var body: some View {
        switch content {
        case .text(let text):
            if text.isBigEmoji {
                Text(verbatim: text.body).font(.system(size: 48))
            } else {
                caption.opacity(text.kind == .notice ? 0.75 : 1)
            }
        case .image(let media, let text):
            VStack(alignment: .leading, spacing: 0) {
                PictureView(media: media) { context.openImage(media) }
                if text != nil { caption }
            }
        case .sticker(let media): PictureView(media: media, limit: CGSize(width: 160, height: 160)) { context.openImage(media) }
        case .video(let media, let text), .file(let media, let text):
            VStack(alignment: .leading, spacing: 0) {
                card(media)
                if text != nil { caption }
            }
        case .audio(let audio): card(audio.media)
        case .gallery(let items, let text):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    // They're told apart by their place: what's in one never changes but by an edit.
                    AnyView(MessageContentView(content: item, blocks: [], isMine: isMine, context: context))
                }
                if text != nil { caption }
            }
        case .location(let body, _):
            CardView(icon: "mappin.and.ellipse", title: Text("Location", bundle: .module), detail: body)
        case .redacted: quiet(content.label, "trash")
        case .undecryptable: quiet(content.label, "lock")
        case .unsupported(let type, let body):
            if let body, !body.isEmpty { Text(verbatim: body).padding(.horizontal, 12).padding(.vertical, 8) } else {
                quiet(Text("Can't be shown yet: \(type)", bundle: .module), "questionmark.square.dashed")
            }
        }
    }

    private var caption: some View {
        BlocksView(blocks: blocks, isMine: isMine).padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func card(_ media: Media) -> some View {
        CardView(
            icon: content.icon, title: media.name.map { Text(verbatim: $0) } ?? content.label,
            detail: media.size.map { $0.formatted(.byteCount(style: .file)) }
        )
    }

    private func quiet(_ text: Text, _ icon: String) -> some View {
        Label { text } icon: { Image(systemName: icon) }
            .font(.subheadline)
            .italic()
            .opacity(0.7)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }
}

private struct CardView: View {
    let icon: String
    let title: Text
    let detail: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).frame(minWidth: 32)
            VStack(alignment: .leading) {
                title.font(.subheadline.weight(.medium)).lineLimit(2)
                if let detail, !detail.isEmpty { Text(verbatim: detail).font(.caption).opacity(0.75).lineLimit(2) }
            }
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }
}

extension MessageContent {
    /// What it is, in a word.
    var label: Text {
        switch self {
        case .text(let text): Text(verbatim: text.body)
        case .image: Text("Photo", bundle: .module)
        case .video: Text("Video", bundle: .module)
        case .audio(let audio): audio.isVoice ? Text("Voice message", bundle: .module) : Text("Audio", bundle: .module)
        case .file(let media, _): media.name.map { Text(verbatim: $0) } ?? Text("File", bundle: .module)
        case .sticker: Text("Sticker", bundle: .module)
        case .gallery: Text("Photos", bundle: .module)
        case .location: Text("Location", bundle: .module)
        case .redacted: Text("Deleted message", bundle: .module)
        case .undecryptable: Text("Can't be decrypted yet", bundle: .module)
        case .unsupported(let type, let body): Text(verbatim: body ?? type)
        }
    }

    var icon: String {
        switch self {
        case .video: "play.rectangle"
        case .audio(let audio): audio.isVoice ? "waveform" : "music.note"
        default: "doc"
        }
    }
}

extension RoomChange {
    func text(by name: String) -> Text {
        switch self {
        case .joined: Text("\(name) joined", bundle: .module)
        case .left: Text("\(name) left", bundle: .module)
        case .invited(let who): Text("\(name) invited \(who)", bundle: .module)
        case .kicked(let who, let reason): Self.because(reason, Text("\(name) removed \(who)", bundle: .module))
        case .banned(let who, let reason): Self.because(reason, Text("\(name) banned \(who)", bundle: .module))
        case .unbanned(let who): Text("\(name) unbanned \(who)", bundle: .module)
        case .profile(let names, let avatar):
            if let names, let new = names.new {
                Text("\(names.old ?? name) is now called \(new)", bundle: .module)
            } else if names == nil, avatar != nil {
                Text("\(name) changed their picture", bundle: .module)
            } else {
                Text("\(name) changed their profile", bundle: .module)
            }
        case .roomName(let new):
            if let new { Text("\(name) named the room \(new)", bundle: .module) } else {
                Text("\(name) removed the room's name", bundle: .module)
            }
        case .roomTopic(let new):
            if let new { Text("\(name) changed the topic to: \(new)", bundle: .module) } else {
                Text("\(name) removed the topic", bundle: .module)
            }
        case .roomAvatar: Text("\(name) changed the room's picture", bundle: .module)
        case .roomCreated: Text("\(name) created the room", bundle: .module)
        case .encryptionEnabled: Text("\(name) turned on encryption", bundle: .module)
        case .replaced(_, let message): Self.because(message, Text("This room has moved to a new one", bundle: .module))
        }
    }

    private static func because(_ reason: String?, _ text: Text) -> Text {
        reason.map { Text("\(text): \($0)") } ?? text
    }
}
