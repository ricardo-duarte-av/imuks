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

    let account: AccountModel
    @State private var room: RoomModel
    @State private var isAtBottom = true
    @State private var image: ShownImage?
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
                    openImage: { image = ShownImage(media: $0) }
                ),
                isAtBottom: $isAtBottom
            )
            .ignoresSafeArea()
            .overlay(alignment: .top) { TopFade(height: geometry.safeAreaInsets.top + 24).ignoresSafeArea() }
        }
        .overlay { placeholder }
        .overlay(alignment: .top) { newMessages }
        .overlay(alignment: .bottomTrailing) { toLatest }
        .navigationTitle(Text(verbatim: room.summary?.name ?? ""))
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .task { await room.run() }
        .onChange(of: isAtBottom && phase == .active, initial: true) { _, isReading in room.isReading = isReading }
        .onDisappear { room.isReading = false }
        .alert(Text("That message is too far back to show here yet.", bundle: .module), isPresented: $room.isOutOfReach) {}
        .fullScreenCover(item: $image) { ImageViewer(media: $0.media).environment(\.media, media) }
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

/// Keeps the title readable over what scrolls under it, as the system does elsewhere.
private struct TopFade: View {
    let height: CGFloat

    var body: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask {
                LinearGradient(
                    stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
