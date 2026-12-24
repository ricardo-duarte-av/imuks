import ImuksData
import ImuksModels
import SwiftUI

/// Where a room list row leads.
nonisolated struct RoomRoute: Hashable {
    let id: String
}

/// A room: its messages, under glass bars.
struct RoomView: View {
    private struct ShownImage: Identifiable {
        let media: Media
        var id: String { media.mxc }
    }
    private struct ReactionTarget: Identifiable {
        let message: MessageItem
        var id: Int64 { message.rowID }
    }

    let account: AccountModel
    @State private var room: RoomModel
    @State private var isAtBottom = true
    @State private var image: ShownImage?
    @State private var deleting: MessageItem?
    @State private var reactingTo: ReactionTarget?
    @Environment(\.media) private var media
    @Environment(\.scenePhase) private var phase

    init(account: AccountModel, id: String) {
        self.account = account
        _room = State(initialValue: RoomModel(roomID: id, account: account))
    }

    var body: some View {
        @Bindable var room = room
        GeometryReader { geometry in
            // It lies under the bars, and keeps its ends clear of them itself.
            TimelineList(
                room: room, rows: room.rows, target: room.scrollTarget, hasOlder: room.hasOlder,
                insets: geometry.safeAreaInsets,
                context: TimelineContext(
                    room: room, media: media, isDirect: room.summary?.isDirect ?? false,
                    openImage: { image = ShownImage(media: $0) },
                    delete: { deleting = $0 },
                    pickReaction: { reactingTo = ReactionTarget(message: $0) }
                ),
                isAtBottom: $isAtBottom
            )
            // On the list itself, which reaches the edges of the screen: they'd be put inside the bars otherwise.
            .overlay(alignment: .top) { EdgeFade(edge: .top, height: geometry.safeAreaInsets.top + 24) }
            .overlay(alignment: .bottom) { EdgeFade(edge: .bottom, height: geometry.safeAreaInsets.bottom) }
            .ignoresSafeArea()
        }
        .overlay { placeholder }
        .overlay(alignment: .top) { newMessages }
        .overlay(alignment: .bottomTrailing) { toLatest }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .navigationTitle(Text(verbatim: room.summary?.name ?? ""))
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .task { await room.run() }
        .onChange(of: isAtBottom && phase == .active, initial: true) { _, isReading in room.isReading = isReading }
        .onChange(of: phase) { _, phase in if phase == .background { Task { await room.leave() } } }
        .onDisappear {
            room.isReading = false
            Task { await room.leave() }
        }
        .modifier(ComposerProblem(composer: room.composer))
        .confirmationDialog(
            Text("Delete this message for everyone?", bundle: .module), isPresented: $deleting.isPresent,
            titleVisibility: .visible, presenting: deleting
        ) { message in
            Button(role: .destructive) { room.delete(message) } label: { Text("Delete", bundle: .module) }
        }
        .sheet(item: $reactingTo) { target in ReactionPicker { room.toggle($0, on: target.message) } }
        .alert(Text("That message is too far back to show here yet.", bundle: .module), isPresented: $room.isOutOfReach) {}
        .fullScreenCover(item: $image) { ImageViewer(media: $0.media).environment(\.media, media) }
    }

    @ViewBuilder private var composer: some View {
        if room.summary?.isReplaced == true {
            cannotPost(Text("This room has moved to a new one", bundle: .module))
        } else if !room.canPost {
            cannotPost(Text("You can't write in this room", bundle: .module))
        } else {
            ComposerBar(room: room)
        }
    }

    private func cannotPost(_ reason: Text) -> some View {
        reason.font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(8)
    }

    private var subtitle: Text {
        if room.typing.count == 1 { return Text("\(room.typing[0]) is typing…", bundle: .module) }
        if !room.typing.isEmpty {
            return Text("\(room.typing.formatted(.list(type: .and))) are typing…", bundle: .module)
        }
        return StatusText.text(account.status)
    }

    @ViewBuilder private var placeholder: some View {
        if room.rows.isEmpty {
            switch room.phase {
            case .loading: ProgressView()
            case .ready:
                ContentUnavailableView {
                    Label { Text("No messages yet", bundle: .module) } icon: { Image(systemName: "bubble.left") }
                }
            case .failed:
                ContentUnavailableView {
                    Label { Text("Couldn't load the messages", bundle: .module) } icon: { Image(systemName: "wifi.exclamationmark") }
                } actions: {
                    Button { Task { await room.open() } } label: { Text("Try again", bundle: .module) }
                        .buttonStyle(.glass)
                }
            }
        }
    }

    @ViewBuilder private var newMessages: some View {
        if room.newMessages > 0, !room.rows.isEmpty {
            Button { Task { await room.revealUnread() } } label: {
                Label { Text("\(room.newMessages) new messages", bundle: .module) } icon: { Image(systemName: "arrow.up") }
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.glass)
            .padding(.top, 8)
            .accessibilityIdentifier("new-messages")
            .transition(.opacity)
        }
    }

    @ViewBuilder private var toLatest: some View {
        if !isAtBottom {
            Button { room.scrollToLatest() } label: {
                Image(systemName: "chevron.down").font(.body.weight(.semibold)).frame(width: 28, height: 28)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .padding()
            .accessibilityLabel(Text("Latest messages", bundle: .module))
            .accessibilityIdentifier("latest")
            .transition(.opacity)
        }
    }
}

/// Lets messages fade into the background behind the bars, as the system's own scroll edge effect does, which the
/// flipped table can't use. Only a fade: glass is for the controls, and there's nothing frosted between them and
/// the messages.
private struct EdgeFade: View {
    let edge: VerticalEdge
    let height: CGFloat

    var body: some View {
        let background = Color(.systemBackground)
        LinearGradient(
            stops: [
                // Nearly solid as far as the title goes.
                .init(color: background.opacity(0.96), location: 0),
                .init(color: background.opacity(edge == .top ? 0.92 : 0.8), location: edge == .top ? 0.75 : 0.6),
                .init(color: background.opacity(0), location: 1),
            ],
            startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension Binding where Value == MessageItem? {
    /// For what's shown while there's a value.
    fileprivate var isPresent: Binding<Bool> {
        Binding<Bool> { wrappedValue != nil } set: { if !$0 { wrappedValue = nil } }
    }
}

private struct ComposerProblem: ViewModifier {
    @Bindable var composer: ComposerModel

    func body(content: Content) -> some View {
        content.alert(
            title, isPresented: Binding { composer.problem != nil } set: { if !$0 { composer.problem = nil } }
        ) {} message: { message }
    }

    private var title: Text {
        switch composer.problem {
        case .unknownCommand: Text("Not a command imuks knows", bundle: .module)
        case .badPhoto: Text("Couldn't read the picture", bundle: .module)
        case .changeRefused: Text("That didn't go through", bundle: .module)
        case .notKept, nil: Text("Couldn't send", bundle: .module)
        }
    }

    private var message: Text {
        switch composer.problem {
        case .unknownCommand: Text("To send a message that starts with a slash, type two.", bundle: .module)
        case .badPhoto: Text("Try another one, or a screenshot of it.", bundle: .module)
        case .changeRefused: Text("The room didn't accept your reaction or deletion.", bundle: .module)
        case .notKept, nil: Text("There may be no space left on this device.", bundle: .module)
        }
    }
}
