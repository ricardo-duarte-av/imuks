import ImuksData
import ImuksModels
import SwiftUI

/// The app's tabs, for one account.
struct HomeView: View {
    private enum HomeTab: Hashable { case chats, dms, spaces, search }

    let account: AccountModel
    let login: LoginModel
    let build: String
    @State private var tab = HomeTab.chats
    @State private var query = ""
    @State private var showsAccount = false

    var body: some View {
        TabView(selection: $tab) {
            Tab(value: HomeTab.chats) {
                home(Text("Chats", bundle: .module)) {
                    RoomsView(
                        rooms: account.rooms.rooms, isLoading: !account.rooms.isComplete,
                        empty: Text("No chats yet", bundle: .module), icon: "bubble.left.and.bubble.right"
                    )
                }
            } label: {
                Label { Text("Chats", bundle: .module) } icon: { Image(systemName: "bubble.left.and.bubble.right") }
            }
            .badge(account.rooms.chatsUnread.notifying)
            Tab(value: HomeTab.dms) {
                home(Text("DMs", bundle: .module)) {
                    RoomsView(
                        rooms: account.rooms.directMessages, isLoading: !account.rooms.isComplete,
                        empty: Text("No direct messages yet", bundle: .module), icon: "person"
                    )
                }
            } label: {
                Label { Text("DMs", bundle: .module) } icon: { Image(systemName: "person") }
            }
            .badge(account.rooms.dmsUnread.notifying)
            Tab(value: HomeTab.spaces) {
                home(Text("Spaces", bundle: .module)) { SpacesView(account: account) }
            } label: {
                Label { Text("Spaces", bundle: .module) } icon: { Image(systemName: "square.grid.2x2") }
            }
            .badge(account.rooms.spacesUnread.notifying)
            Tab(value: HomeTab.search, role: .search) {
                NavigationStack {
                    SearchView(rooms: account.search(query), query: query)
                        .navigationTitle(Text("Search", bundle: .module))
                        .navigationDestination(for: RoomRoute.self) { RoomView(account: account, id: $0.id) }
                }
                .searchable(text: $query, prompt: Text("Room names", bundle: .module))
            } label: {
                Label { Text("Search", bundle: .module) } icon: { Image(systemName: "magnifyingglass") }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: $showsAccount) { AccountView(account: account, login: login, build: build) }
    }

    /// What the three room tabs share.
    private func home(_ title: Text, @ViewBuilder content: () -> some View) -> some View {
        NavigationStack {
            content()
                .refreshable { await account.refresh() }
                .navigationDestination(for: RoomRoute.self) { RoomView(account: account, id: $0.id) }
                .navigationTitle(title)
                .navigationSubtitle(StatusText.text(account.status))
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showsAccount = true } label: {
                            AvatarView(
                                id: account.rooms.profile?.userID ?? account.username,
                                name: account.rooms.profile?.name ?? account.username,
                                mxc: account.rooms.profile?.avatar, size: 32
                            )
                            .accessibilityHidden(false)
                            .accessibilityLabel(Text("Account", bundle: .module))
                        }
                        .accessibilityIdentifier("account")
                    }
                }
        }
    }
}

enum StatusText {
    /// Nothing while all is well.
    static func text(_ status: AccountModel.Status) -> Text {
        switch status {
        case .live: Text(verbatim: "")
        case .connecting: Text("Connecting…", bundle: .module)
        case .syncing: Text("Syncing…", bundle: .module)
        case .offline: Text("Offline", bundle: .module)
        case .loginRejected: Text("Log in again", bundle: .module)
        }
    }
}

struct RoomsView: View {
    let rooms: [RoomSummary]
    let isLoading: Bool
    let empty: Text
    let icon: String

    var body: some View {
        List(rooms) { RoomLink(room: $0) }
            .listStyle(.plain)
            .overlay {
                if rooms.isEmpty {
                    if isLoading {
                        ProgressView()
                    } else {
                        ContentUnavailableView { Label { empty } icon: { Image(systemName: icon) } }
                    }
                }
            }
    }
}

private struct RoomLink: View {
    let room: RoomSummary

    var body: some View {
        NavigationLink(value: RoomRoute(id: room.id)) { RoomRow(room: room) }
            .navigationLinkIndicatorVisibility(.hidden)
    }
}

private struct SearchView: View {
    let rooms: [RoomSummary]
    let query: String

    var body: some View {
        List(rooms) { RoomLink(room: $0) }
            .listStyle(.plain)
            .overlay { if rooms.isEmpty, !query.isEmpty { ContentUnavailableView.search(text: query) } }
    }
}

private struct SpacesView: View {
    let account: AccountModel

    var body: some View {
        List(account.rooms.spaces) { space in
            NavigationLink(value: space.id) { SpaceRow(space: space) }
        }
        .listStyle(.plain)
        .overlay {
            if account.rooms.spaces.isEmpty {
                if account.rooms.isComplete {
                    ContentUnavailableView {
                        Label { Text("No spaces yet", bundle: .module) } icon: { Image(systemName: "square.grid.2x2") }
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .navigationDestination(for: String.self) { SpaceView(account: account, id: $0) }
    }
}

/// A space's subspaces, then every room anywhere below it.
private struct SpaceView: View {
    let account: AccountModel
    let id: String

    var body: some View {
        let subspaces = account.rooms.subspaces(of: id)
        List {
            if !subspaces.isEmpty {
                Section {
                    ForEach(subspaces) { space in NavigationLink(value: space.id) { SpaceRow(space: space) } }
                }
            }
            Section { ForEach(account.rooms.rooms(in: id)) { RoomLink(room: $0) } }
        }
        .listStyle(.plain)
        .navigationTitle(Text(verbatim: account.rooms.space(id)?.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SpaceRow: View {
    let space: SpaceSummary

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(id: space.id, name: space.name, mxc: space.avatar, size: 48, isSpace: true)
            Text(verbatim: space.name).font(.headline).lineLimit(2)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 8)
            if space.unread.mentioning > 0 {
                BadgeView(badge: .mention(space.unread.notifying))
            } else if space.unread.notifying > 0 {
                BadgeView(badge: .count(space.unread.notifying))
            } else if space.unread.any > 0 {
                BadgeView(badge: .dot)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
