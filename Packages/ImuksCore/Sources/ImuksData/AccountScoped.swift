/// State that belongs to one gomuks account. Everything that implements this is wiped when its account
/// signs out: anything kept would show under whichever account is signed in next.
public protocol AccountScoped: Sendable {
    /// Last chance to talk to gomuks as this account (still logged in): undo what it holds for us.
    func beforeLogout() async
    func clearAccountData() async throws
}

extension AccountScoped {
    public func beforeLogout() async {}
}
