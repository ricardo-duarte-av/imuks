import ImuksData
import ImuksModels
import PhotosUI
import SwiftUI

/// Where messages are written: glass controls floating over the end of the timeline.
struct ComposerBar: View {
    private static let height: CGFloat = 44

    /// The round buttons grow with the text, as far as there's room beside it.
    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    private var button: CGFloat { Self.height * min(max(scale, 1), 1.4) }

    let room: RoomModel
    @State private var picked: [PhotosPickerItem] = []
    @FocusState private var isFocused: Bool

    private var composer: ComposerModel { room.composer }

    var body: some View {
        @Bindable var composer = room.composer
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                if !composer.isEditing {
                    PhotosPicker(selection: $picked, maxSelectionCount: 10, matching: .images) {
                        Image(systemName: "plus")
                            .font(.system(size: button * 0.45, weight: .medium))
                            .frame(width: button, height: button)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .disabled(!composer.canAddPhotos)
                    .accessibilityLabel(Text("Add photos", bundle: .module))
                    .accessibilityIdentifier("add-photos")
                }
                VStack(alignment: .leading, spacing: 0) {
                    ModeBanner(room: room)
                    if !composer.photos.isEmpty { photos }
                    HStack(alignment: .bottom, spacing: 4) {
                        TextField(text: $composer.text, prompt: Text("Message", bundle: .module), axis: .vertical) {
                            Text("Message", bundle: .module)
                        }
                        .lineLimit(1...6)
                        .focused($isFocused)
                        .padding(.leading, 16)
                        .padding(.vertical, 11)
                        .accessibilityIdentifier("composer")
                        send
                    }
                    .frame(minHeight: Self.height)
                }
                .glassEffect(.regular, in: .rect(cornerRadius: Self.height / 2))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(.snappy(duration: 0.25), value: composer.mode)
        .animation(.snappy(duration: 0.25), value: composer.photos.map(\.id))
        .onChange(of: composer.focusRequests) { isFocused = true }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await add(items) }
        }
    }

    private var send: some View {
        Button { room.send() } label: {
            Image(systemName: composer.isEditing ? "checkmark" : "arrow.up")
                .font(.system(size: button * 0.38, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: button - 12, height: button - 12)
                .background(Color.bubble, in: .circle)
                .padding(6)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .opacity(composer.canSend ? 1 : 0)
        .disabled(!composer.canSend)
        .animation(.easeOut(duration: 0.15), value: composer.canSend)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityHidden(!composer.canSend)
        .accessibilityLabel(composer.isEditing ? Text("Save", bundle: .module) : Text("Send", bundle: .module))
        .accessibilityIdentifier("send")
    }

    private var photos: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(composer.photos) { photo in
                    PhotoThumbnail(photo: photo) { composer.remove(photo.id) }
                }
            }
            .padding([.horizontal, .top], 10)
        }
        .scrollIndicators(.hidden)
    }

    private func add(_ items: [PhotosPickerItem]) async {
        for item in items {
            let name = "photo-\(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)))"
            if let data = try? await item.loadTransferable(type: Data.self),
                let photo = await PhotoPreparer.prepare(data, name: name)
            {
                composer.add(photo)
            } else {
                composer.problem = .badPhoto
            }
        }
    }
}

/// What's being answered or changed, and the way out of it.
private struct ModeBanner: View {
    let room: RoomModel

    var body: some View {
        switch room.composer.mode {
        case .new: EmptyView()
        case .reply(let quote):
            banner("arrowshape.turn.up.left") {
                Text(verbatim: quote.senderName).font(.footnote.weight(.semibold))
                text(of: quote).font(.footnote).foregroundStyle(.secondary)
            }
        case .edit:
            banner("pencil") { Text("Editing", bundle: .module).font(.footnote.weight(.semibold)) }
        }
    }

    private func text(of quote: ComposerModel.Quote) -> Text {
        if let text = quote.text { return Text(verbatim: text.replacing("\n", with: " ")) }
        return room.message(quote.eventID)?.content.label ?? Text("An earlier message", bundle: .module)
    }

    private func banner(_ icon: String, @ViewBuilder _ text: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.footnote.weight(.semibold)).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) { text().lineLimit(1) }
                .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button { room.composer.cancelMode() } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Cancel", bundle: .module))
            .accessibilityIdentifier("cancel-mode")
        }
        .padding(.leading, 16)
        .padding(.top, 6)
    }
}

private struct PhotoThumbnail: View {
    let photo: Photo
    let remove: () -> Void
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .frame(width: 72, height: 72)
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityElement()
        .accessibilityLabel(Text("Photo", bundle: .module))
        .accessibilityAddTraits(.isImage)
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .font(.title3)
                    .padding(4)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Remove photo", bundle: .module))
        }
        .task { image = await MediaImage.decode(photo.data, pixels: 216) }
    }
}
