import Foundation
import GomuksNetwork

public enum LoginResult: Sendable, Equatable {
    case success(accountID: String)
    case invalidAddress
    /// Not HTTPS: the password would be readable on the way.
    case insecureAddress
    case badCredentials
    case failed(String)
}

/// Signs accounts in and out, and keeps each one's graph.
public actor Accounts {
    public nonisolated let registry: AccountRegistry

    private let locations: StorageLocations
    private let secrets: any SecretStore
    private let makeTransport: @Sendable () -> any HTTPTransport
    private var graphs: [String: AccountGraph] = [:]

    public init(
        locations: StorageLocations,
        secrets: any SecretStore,
        /// Called once per account, so that accounts share no connections.
        makeTransport: @escaping @Sendable () -> any HTTPTransport = { URLSessionTransport() }
    ) throws {
        registry = try AccountRegistry(locations: locations, secrets: secrets)
        self.locations = locations
        self.secrets = secrets
        self.makeTransport = makeTransport
    }

    /// The account's graph, built when first asked for; nil if it isn't signed in.
    public func graph(_ id: String) throws -> AccountGraph? {
        if let graph = graphs[id] { return graph }
        guard let account = registry.state.value.accounts.first(where: { $0.id == id }) else { return nil }
        let graph = try AccountGraph(
            account: account, locations: locations, secrets: secrets, transport: makeTransport()
        )
        graphs[id] = graph
        return graph
    }

    /// Every account's outbox sends, whichever account is shown.
    public func startOutboxes() async throws {
        for account in registry.state.value.accounts { try await graph(account.id)?.outbox.start() }
    }

    /// True while any account still has something on its way out.
    public func isSending() async -> Bool {
        for graph in graphs.values where await graph.outbox.isSending { return true }
        return false
    }

    /// Signs in and shows the account. Signing in to one we already have refreshes its login.
    public func login(server: String, username: String, password: String) async -> LoginResult {
        guard let url = URL.gomuksServer(server) else { return .invalidAddress }
        let credentials = Credentials(
            server: url, username: username.trimmingCharacters(in: .whitespacesAndNewlines), password: password
        )
        switch await GomuksClient.login(credentials, over: makeTransport()) {
        case .success(let token):
            do {
                let account = try await registry.signIn(credentials, token: token)
                let graph = try graph(account.id)
                await graph?.outbox.start()
                // One we had may have given up on its old password.
                await graph?.stream.restart()
                return .success(accountID: account.id)
            } catch {
                return .failed("Couldn't save the login: \(error)")
            }
        case .badCredentials: return .badCredentials
        case .insecureTransport: return .insecureAddress
        case .serverError(let status, let message): return .failed("The server answered \(status): \(message)")
        case .networkError(let error): return .failed(error.message)
        }
    }

    /// Signs the account out and deletes everything kept for it, unsent messages included.
    public func logout(_ id: String) async throws {
        let graph = try? graph(id)
        // While it can still log in.
        await graph?.push.unregister()
        graphs[id] = nil
        try await registry.remove(id)
        await graph?.close()
        for directory in [locations.directory(for: id), locations.media(for: id)]
        where FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}
