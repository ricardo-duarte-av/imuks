import SwiftUI

/// The app's tabs. For now (milestone M0) they hold sample rows: enough content to see the system's
/// glass bars working on a real device, before there's a login.
public struct HomeView: View {
    private enum HomeTab: Hashable { case chats, dms, spaces, search }

    private let build: String
    @State private var tab = HomeTab.chats
    @State private var query = ""

    public init(build: String) { self.build = build }

    public var body: some View {
        TabView(selection: $tab) {
            Tab(value: HomeTab.chats) {
                NavigationStack { SampleRooms(build: build) }
            } label: {
                Label { Text("Chats", bundle: .module) } icon: { Image(systemName: "bubble.left.and.bubble.right") }
            }
            Tab(value: HomeTab.dms) {
                EmptyTab(title: Text("DMs", bundle: .module), message: Text("No direct messages yet", bundle: .module), icon: "person")
            } label: {
                Label { Text("DMs", bundle: .module) } icon: { Image(systemName: "person") }
            }
            Tab(value: HomeTab.spaces) {
                EmptyTab(title: Text("Spaces", bundle: .module), message: Text("No spaces yet", bundle: .module), icon: "square.grid.2x2")
            } label: {
                Label { Text("Spaces", bundle: .module) } icon: { Image(systemName: "square.grid.2x2") }
            }
            Tab(value: HomeTab.search, role: .search) {
                EmptyTab(title: Text("Search", bundle: .module), message: Text("Nothing to search yet", bundle: .module), icon: "magnifyingglass")
                    .searchable(text: $query)
            } label: {
                Label { Text("Search", bundle: .module) } icon: { Image(systemName: "magnifyingglass") }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}

private struct EmptyTab: View {
    let title: Text
    let message: Text
    let icon: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView { Label { message } icon: { Image(systemName: icon) } }
                .navigationTitle(title)
        }
    }
}

private struct SampleRooms: View {
    let build: String
    private let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal]

    var body: some View {
        List {
            Section {
                ForEach(1..<41) { number in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(colors[number % colors.count].gradient)
                            .frame(width: 44, height: 44)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sample room \(number)", bundle: .module).font(.headline)
                            Text("Sample message, to see text scroll under the bars", bundle: .module)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } footer: {
                Text("Build \(build)", bundle: .module)
            }
        }
        .listStyle(.plain)
        .navigationTitle(Text("Chats", bundle: .module))
        .navigationSubtitle(Text("Build \(build)", bundle: .module))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {} label: {
                    Label { Text("New chat", bundle: .module) } icon: { Image(systemName: "square.and.pencil") }
                }
                .disabled(true)
            }
        }
    }
}
