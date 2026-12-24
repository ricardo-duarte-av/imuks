import Foundation
import GomuksProtocol

/// Thrown by the sink when the local data can't be continued from (e.g. the backend now belongs to a
/// different Matrix user): the connection drops and at once reconnects from a fresh `ResumeStore.load`,
/// which the store has reset to ask for a full sync.
public struct ResyncRequired: Error, Sendable, Equatable {
    public var reason: String
    public init(_ reason: String) { self.reason = reason }
}

public enum ConnectionState: Sendable, Equatable {
    case idle
    case connecting(attempt: Int)
    /// Receiving the initial (or catch-up) sync; `rooms` counts rooms applied so far.
    case initializing(rooms: Int, catchup: Bool)
    case live
    case retrying(attempt: Int, delay: Duration, error: String)
    /// The stored password was rejected; nothing more happens until the user logs in again.
    case authFailed
}

/// Where the stream is up to. `load` decides what to ask for, including the catch-up timestamp, which the
/// store derives from what it has durably applied. `save` records the stream position after each frame.
public protocol ResumeStore: Sendable {
    /// `reconnect` is false for the first connection of a session (cold start, or back from the background)
    /// and true when re-establishing a stream that dropped while in the foreground.
    func load(reconnect: Bool) async throws -> ResumePoint
    func save(_ point: ResumePoint) async throws
}

/// Keeps one `/sse` stream open while `run` is active: reconnects with capped, jittered backoff, resumes
/// from where it left off, and acknowledges applied events so gomuks can free its buffer.
///
/// Every frame goes through the sink *before* the resume point moves past it, so a crash or disconnect
/// mid-apply delivers the frame again rather than losing it.
public actor GomuksConnection {
    public nonisolated let state = CurrentValue(ConnectionState.idle)

    private let sse: SSEClient
    private let resumeStore: any ResumeStore
    private let firstBackoff: Duration
    private let acknowledgeEvery: Duration
    private let sink: @Sendable (GomuksFrame) async throws -> Void

    private var point = ResumePoint()
    private var lastLineAt: ContinuousClock.Instant?
    private var backoff: Task<Void, any Error>?
    private var wakeRequested = false

    public init(
        sse: SSEClient,
        resumeStore: any ResumeStore,
        firstBackoff: Duration = .seconds(1),
        acknowledgeEvery: Duration = .seconds(10),
        sink: @escaping @Sendable (GomuksFrame) async throws -> Void
    ) {
        self.sse = sse
        self.resumeStore = resumeStore
        self.firstBackoff = firstBackoff
        self.acknowledgeEvery = acknowledgeEvery
        self.sink = sink
    }

    /// A stream that says it's live but hasn't delivered anything, not even gomuks' ~15 s keepalive, for
    /// more than one keepalive: its socket most likely died while the app was suspended.
    public func isStale(now: ContinuousClock.Instant = .now) -> Bool {
        guard state.value == .live, let lastLineAt else { return false }
        return now - lastLineAt > .seconds(20)
    }

    /// Skips the current backoff wait, e.g. when the network comes back.
    public func reconnectNow() {
        wakeRequested = true
        backoff?.cancel()
    }

    /// Runs until cancelled (typically: the app leaves the foreground) or the password is rejected.
    public func run() async {
        var attempt = 0
        var reconnect = false
        while !Task.isCancelled {
            state.set(.connecting(attempt: attempt))
            wakeRequested = false
            let (error, wentLive) = await connect(reconnect: reconnect)
            if Task.isCancelled { break }
            reconnect = true
            if wentLive || error is ResyncRequired { attempt = 0 }
            if (error as? HTTPStatusError)?.status == 401 {
                state.set(.authFailed) // must outlive the loop: it's what makes the UI ask for the password
                return
            }
            if error is ResyncRequired { continue }

            let delay = backoffDelay(attempt)
            attempt += 1
            state.set(.retrying(attempt: attempt, delay: delay, error: Self.describe(error)))
            if await wait(delay) { attempt = 0 }
        }
        state.set(.idle)
    }

    /// One connection's lifetime. Returns why it ended (nil: the server closed it cleanly).
    private func connect(reconnect: Bool) async -> (error: (any Error)?, wentLive: Bool) {
        var wentLive = false
        do {
            point = try await resumeStore.load(reconnect: reconnect)
            let lines = try await sse.open(point)
            let acknowledging = Task { await acknowledgeLoop() }
            defer { acknowledging.cancel() }
            for try await line in lines {
                lastLineAt = .now
                guard let frame = try FrameDecoder.decode(line) else { continue }
                if case .runID(let run) = frame.event { begin(run) }
                try await sink(frame)
                track(frame.event)
                try await advance(past: frame)
                if frame.event == .initComplete {
                    wentLive = true
                    state.set(.live)
                }
            }
            return (nil, wentLive)
        } catch {
            return (error, wentLive)
        }
    }

    /// A new backend run invalidates buffered request IDs; a resumed run keeps them.
    private func begin(_ run: RunID) {
        if run.runID != point.runID { point.lastRequestID = 0 }
        point.runID = run.runID
        point.listenerID = run.listenerID
    }

    /// The catch-up timestamp is deliberately not moved here: only the store knows whether the data behind
    /// it is complete (a full sync interrupted halfway must not be resumed as a catch-up).
    private func advance(past frame: GomuksFrame) async throws {
        if frame.requestID < 0 {
            point.lastRequestID = frame.requestID
        } else if case .runID = frame.event {
            // Saved below.
        } else {
            return
        }
        try await resumeStore.save(point)
    }

    private func track(_ event: GomuksEvent) {
        guard case .sync(let sync) = event, state.value != .live else { return }
        var before = 0
        if case .initializing(let rooms, _) = state.value { before = rooms }
        state.set(.initializing(rooms: before + sync.rooms.count, catchup: sync.catchup))
    }

    private func acknowledgeLoop() async {
        var acknowledged: Int64 = 0
        while (try? await Task.sleep(for: acknowledgeEvery)) != nil {
            let current = point
            if current.lastRequestID != acknowledged, await sse.acknowledge(current) {
                acknowledged = current.lastRequestID
            }
        }
    }

    /// Waits out the backoff. True if `reconnectNow` cut it short (or was called during the attempt).
    private func wait(_ delay: Duration) async -> Bool {
        if wakeRequested { return true }
        let sleeping = Task { try await Task.sleep(for: delay) }
        backoff = sleeping
        await withTaskCancellationHandler {
            _ = await sleeping.result
        } onCancel: {
            sleeping.cancel()
        }
        backoff = nil
        return wakeRequested
    }

    private func backoffDelay(_ attempt: Int) -> Duration {
        let base = min(firstBackoff * (1 << min(attempt, 5)), .seconds(30))
        return base / 2 + base / 2 * Double.random(in: 0...1)
    }

    private static func describe(_ error: (any Error)?) -> String {
        switch error {
        case nil: "Stream closed"
        case let error as TransportError: error.message
        case let error as HTTPStatusError: "HTTP \(error.status)"
        case let error?: "\(error)"
        }
    }
}
