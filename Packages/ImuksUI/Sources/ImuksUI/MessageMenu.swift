import ImuksData
import ImuksModels
import SwiftUI

/// What can be done with a message: held down on it.
struct MessageMenu: View {
    let message: MessageItem
    let context: TimelineContext

    private var room: RoomModel { context.room }

    var body: some View {
        if message.unsent != nil, message.sendState != .sending {
            UnsentActions(message: message, room: room)
            Divider()
        }
        if message.isAtServer, message.content != .redacted, room.canPost {
            ControlGroup {
                ForEach(EmojiCatalog.quick, id: \.self) { emoji in
                    Button { room.toggle(emoji, on: message) } label: {
                        Label { Text(verbatim: emoji) } icon: { Image(uiImage: Self.picture(of: emoji)) }
                    }
                }
            }
            .controlGroupStyle(.palette)
            Button { context.pickReaction(message) } label: {
                Label { Text("More reactions…", bundle: .module) } icon: { Image(systemName: "face.smiling") }
            }
            Button { room.reply(to: message) } label: {
                Label { Text("Reply", bundle: .module) } icon: { Image(systemName: "arrowshape.turn.up.left") }
            }
        }
        if let text = message.content.text?.body, !text.isEmpty {
            Button { UIPasteboard.general.string = text } label: {
                Label { Text("Copy", bundle: .module) } icon: { Image(systemName: "doc.on.doc") }
            }
        }
        if message.isAtServer, message.isMine, message.content != .redacted {
            if message.editSource != nil, message.sendState == .sent, room.canPost {
                Button { room.edit(message) } label: {
                    Label { Text("Edit", bundle: .module) } icon: { Image(systemName: "pencil") }
                }
            }
            Button(role: .destructive) { context.delete(message) } label: {
                Label { Text("Delete…", bundle: .module) } icon: { Image(systemName: "trash") }
            }
        }
    }

    /// Menus show pictures side by side, but not text.
    private static func picture(of emoji: String) -> UIImage {
        let text = NSAttributedString(string: emoji, attributes: [.font: UIFont.systemFont(ofSize: 26)])
        return UIGraphicsImageRenderer(size: text.size()).image { _ in text.draw(at: .zero) }
            .withRenderingMode(.alwaysOriginal)
    }
}

/// For a message that didn't get through.
struct UnsentActions: View {
    let message: MessageItem
    let room: RoomModel

    var body: some View {
        if let unsent = message.unsent {
            Button { room.resend(unsent) } label: {
                Label { Text("Send again", bundle: .module) } icon: { Image(systemName: "arrow.clockwise") }
            }
            if case .here(let localID) = unsent {
                Button(role: .destructive) { room.discard(localID) } label: {
                    Label { Text("Discard", bundle: .module) } icon: { Image(systemName: "trash") }
                }
            }
        }
    }
}

/// Every emoji there is to react with.
struct ReactionPicker: View {
    let pick: (String) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 44), spacing: 4)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 4) {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        ForEach(EmojiCatalog.shared.groups) { group in
                            Section { buttons(group.emoji) } header: {
                                Self.title(group.kind)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 8)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    } else {
                        buttons(EmojiCatalog.shared.search(query))
                    }
                }
                .padding(.horizontal)
            }
            .searchable(text: $query, prompt: Text("Search emoji", bundle: .module))
            .navigationTitle(Text("React", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func buttons(_ emoji: [EmojiCatalog.Emoji]) -> some View {
        ForEach(emoji) { emoji in
            Button {
                pick(emoji.id)
                dismiss()
            } label: {
                Text(verbatim: emoji.id).font(.title).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: emoji.name))
        }
    }

    private static func title(_ group: EmojiCatalog.Group.Kind) -> Text {
        switch group {
        case .people: Text("Smileys and people", bundle: .module)
        case .nature: Text("Animals and nature", bundle: .module)
        case .food: Text("Food and drink", bundle: .module)
        case .activities: Text("Activities and travel", bundle: .module)
        case .objects: Text("Objects and symbols", bundle: .module)
        }
    }
}
