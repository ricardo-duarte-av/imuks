import Foundation
import GomuksNetwork

/// A signed-in gomuks account. `id` is ours and random, never the Matrix ID: two gomuks could serve the same
/// user. It's never reused, so nothing left from one account can turn up in another.
public struct Account: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var server: URL
    public var username: String
    /// The name the user gave it, for telling it from the others.
    public var name: String?
}

/// The accounts signed in on this device, and which one the app shows. Secrets are in the `SecretStore`, the
/// rest in a file.
public actor AccountRegistry {
    public struct State: Codable, Sendable, Equatable {
        /// In the order they were added.
        public internal(set) var accounts: [Account] = []
        /// The account on screen; nil when none is signed in. For the UI: what belongs to an account never
        /// looks at this.
        public internal(set) var shownID: String?

        public var shown: Account? { accounts.first { $0.id == shownID } }
    }

    public nonisolated let state: CurrentValue<State>

    private let file: URL
    private let secrets: any SecretStore

    public init(locations: StorageLocations, secrets: any SecretStore) throws {
        file = locations.accountList
        self.secrets = secrets
        guard FileManager.default.fileExists(atPath: file.path) else {
            // The Keychain outlives the app: after a reinstall it still holds the old logins.
            try secrets.removeAll()
            state = CurrentValue(State())
            return
        }
        // There but unreadable (iOS can launch us before the phone's first unlock) must not pass for a new
        // install: that would throw the logins away.
        var saved = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        if saved.shown == nil { saved.shownID = saved.accounts.first?.id }
        state = CurrentValue(saved)
    }

    /// The signed-in account that is this user on this gomuks, if any.
    func existing(_ credentials: Credentials) -> Account? {
        state.value.accounts.first { $0.server == credentials.server && $0.username == credentials.username }
    }

    /// Adds the account (or refreshes the login of one we have) and shows it.
    func signIn(_ credentials: Credentials, token: String) throws -> Account {
        let known = existing(credentials)
        let account =
            known
            ?? Account(id: UUID().uuidString.lowercased(), server: credentials.server, username: credentials.username)
        try secrets.setSecret(credentials.password, for: Self.password(account.id))
        try secrets.setSecret(token, for: Self.token(account.id))
        try change { state in
            if known == nil { state.accounts.append(account) }
            state.shownID = account.id
        }
        return account
    }

    public func show(_ id: String) throws {
        try change { if $0.accounts.contains(where: { $0.id == id }) { $0.shownID = id } }
    }

    public func rename(_ id: String, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try change { state in
            guard let index = state.accounts.firstIndex(where: { $0.id == id }) else { return }
            state.accounts[index].name = trimmed.isEmpty ? nil : trimmed
        }
    }

    /// Forgets the account. If it was shown, the first of the others is.
    func remove(_ id: String) throws {
        try change { state in
            state.accounts.removeAll { $0.id == id }
            if state.shownID == id { state.shownID = state.accounts.first?.id }
        }
        try secrets.setSecret(nil, for: Self.password(id))
        try secrets.setSecret(nil, for: Self.token(id))
    }

    private func change(_ body: (inout State) -> Void) throws {
        var new = state.value
        body(&new)
        guard new != state.value else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(new).write(to: file, options: .atomic)
        state.set(new)
    }

    fileprivate static func password(_ id: String) -> String { "\(id).password" }
    fileprivate static func token(_ id: String) -> String { "\(id).token" }
}

/// One account's login, for its `GomuksClient`.
struct AccountSession: SessionStore {
    let account: Account
    let secrets: any SecretStore

    /// nil once signed out, or if the Keychain lost it: the user logs in again.
    func credentials() -> Credentials? {
        secrets.secret(AccountRegistry.password(account.id)).map {
            Credentials(server: account.server, username: account.username, password: $0)
        }
    }

    func token() -> String? { secrets.secret(AccountRegistry.token(account.id)) }

    func saveToken(_ token: String?) {
        // A login still under way while signing out must not leave its token behind.
        guard token == nil || credentials() != nil else { return }
        try? secrets.setSecret(token, for: AccountRegistry.token(account.id))
    }
}
