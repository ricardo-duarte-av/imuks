import Synchronization

/// A value that any number of tasks can follow, each seeing the current value first and then the latest
/// one whenever it changes (values in between may be skipped).
public final class CurrentValue<Value: Sendable & Equatable>: Sendable {
    private struct State {
        var value: Value
        var nextID = 0
        var followers: [Int: AsyncStream<Value>.Continuation] = [:]
    }

    private let state: Mutex<State>

    public init(_ value: Value) { state = Mutex(State(value: value)) }

    public var value: Value { state.withLock(\.value) }

    /// True while anyone is following.
    public var isFollowed: Bool { state.withLock { !$0.followers.isEmpty } }

    public func set(_ value: Value) { update { $0 = value } }

    public func update(_ change: (inout Value) -> Void) {
        // Yielding inside the lock keeps every follower's values in order.
        state.withLock { state in
            let old = state.value
            change(&state.value)
            guard state.value != old else { return }
            for follower in state.followers.values { follower.yield(state.value) }
        }
    }

    public func values() -> AsyncStream<Value> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = state.withLock { state in
                state.nextID += 1
                state.followers[state.nextID] = continuation
                continuation.yield(state.value)
                return state.nextID
            }
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { _ = $0.followers.removeValue(forKey: id) }
            }
        }
    }
}
