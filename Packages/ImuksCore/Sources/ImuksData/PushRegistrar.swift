/// Keeps gomuks pushing to this device, for one account. Push needs a paid Apple account, so for now there's
/// only `NoPush`.
public protocol PushRegistrar: Sendable {
    func ensureRegistered() async
    /// The account is signing out, and can still talk to gomuks.
    func unregister() async
}

public struct NoPush: PushRegistrar {
    public init() {}
    public func ensureRegistered() async {}
    public func unregister() async {}
}
