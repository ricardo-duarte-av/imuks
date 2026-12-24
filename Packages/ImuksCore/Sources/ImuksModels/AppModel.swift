import Foundation
import GomuksNetwork
import ImuksData
import Observation

/// The app: which account is on screen, and whether the app itself is.
@Observable
public final class AppModel {
    /// The account shown; nil when none is signed in.
    public private(set) var account: AccountModel?
    /// False until we know whether there's an account, so that the login doesn't flash by.
    public private(set) var isReady = false
    public let login: LoginModel

    @ObservationIgnored private let accounts: Accounts
    @ObservationIgnored private var isActive = false

    public init(accounts: Accounts) {
        self.accounts = accounts
        login = LoginModel(accounts: accounts)
    }

    /// Follows the account to show, for as long as the app runs.
    public func run() async {
        try? await accounts.startOutboxes()
        for await state in accounts.registry.state.values() {
            await show(state.shownID)
            isReady = true
        }
    }

    private func show(_ id: String?) async {
        guard id != account?.id else { return }
        let old = account
        old?.unfollow()
        if let id, let graph = try? await accounts.graph(id) {
            account = AccountModel(graph: graph, accounts: accounts)
        } else {
            account = nil
        }
        account?.follow()
        if isActive, let account { Task { await account.graph.stream.start() } }
        await old?.graph.stream.stop()
    }

    /// The app came to the foreground.
    public func activate() async {
        isActive = true
        guard let account else { return }
        await account.graph.stream.start()
        await account.graph.timelines.refreshWatched()
    }

    /// The app went to the background. Returns when there's nothing left worth staying awake for: the stream
    /// is closed and messages on their way are out (or it has taken `limit`).
    public func deactivate(linger: Duration = .seconds(5), limit: Duration = .seconds(20)) async {
        isActive = false
        await account?.graph.stream.stop(after: linger)
        let deadline = ContinuousClock.now + limit
        while !isActive, ContinuousClock.now < deadline, await accounts.isSending() {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The network came back, or changed.
    public func networkChanged() async {
        await account?.graph.stream.networkChanged()
        try? await accounts.startOutboxes()
    }
}

/// The login form.
@Observable
public final class LoginModel {
    public enum Problem: Equatable {
        case invalidAddress
        /// Not HTTPS.
        case insecureAddress
        case badCredentials
        case other(String)
    }

    public var server = ""
    public var username = ""
    public var password = ""
    public private(set) var isBusy = false
    public private(set) var problem: Problem?

    @ObservationIgnored private let accounts: Accounts

    init(accounts: Accounts) { self.accounts = accounts }

    public var canSubmit: Bool {
        !isBusy && !password.isEmpty
            && [server, username].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// True once logged in.
    @discardableResult
    public func submit() async -> Bool {
        guard canSubmit else { return false }
        isBusy = true
        problem = nil
        defer { isBusy = false }
        switch await accounts.login(server: server, username: username, password: password) {
        case .success:
            password = ""
            return true
        case .invalidAddress: problem = .invalidAddress
        case .insecureAddress: problem = .insecureAddress
        case .badCredentials: problem = .badCredentials
        case .failed(let message): problem = .other(message)
        }
        return false
    }
}
