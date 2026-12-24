import Foundation
import GomuksNetwork
import ImuksData
import Observation

/// One account's home: its rooms, and how it's connected.
@Observable
public final class AccountModel: Identifiable {
    public enum Status: Equatable {
        case live
        case connecting
        /// Fetching everything, or what changed while we were away.
        case syncing
        case offline
        /// gomuks no longer takes the password.
        case loginRejected
    }

    public nonisolated let id: String
    public nonisolated let graph: AccountGraph
    public private(set) var rooms = RoomList()
    public private(set) var status = Status.connecting

    @ObservationIgnored private let accounts: Accounts
    @ObservationIgnored private var following: [Task<Void, Never>] = []

    init(graph: AccountGraph, accounts: Accounts) {
        id = graph.account.id
        self.graph = graph
        self.accounts = accounts
    }

    public nonisolated var username: String { graph.account.username }
    public nonisolated var serverName: String { graph.account.server.host() ?? "" }

    func follow() {
        guard following.isEmpty else { return }
        let (cache, connection) = (graph.cache, graph.connection)
        following = [
            Task { [weak self] in
                do {
                    for try await rooms in RoomList.observe(cache) {
                        self?.rooms = rooms
                        // A busy account syncs several times a second: that's more than anyone can read.
                        try await Task.sleep(for: .milliseconds(250))
                    }
                } catch {} // cancelled, or signed out
            },
            Task { [weak self] in
                for await state in connection.state.values() { self?.status = Status(state) }
            },
        ]
    }

    func unfollow() {
        for task in following { task.cancel() }
        following = []
    }

    /// Pull to refresh: everything again, from scratch. Returns once that's in, or can't be had.
    public func refresh() async {
        try? await graph.ingestor.requestFullResync()
        await graph.stream.restart()
        for await state in graph.connection.state.values() {
            switch state {
            case .live, .retrying, .authFailed: return
            case .idle, .connecting, .initializing: continue
            }
        }
    }

    public func room(_ id: String) -> RoomSummary? { rooms.rooms.first { $0.id == id } }

    public func signOut() async throws { try await accounts.logout(id) }

    /// Rooms whose name matches; all of them for no query.
    public func search(_ query: String) -> [RoomSummary] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? rooms.rooms : rooms.rooms.filter { $0.name.localizedStandardContains(query) }
    }
}

extension AccountModel.Status {
    init(_ state: ConnectionState) {
        self =
            switch state {
            case .live: .live
            case .idle, .connecting: .connecting
            case .initializing: .syncing
            case .retrying: .offline
            case .authFailed: .loginRejected
            }
    }
}
