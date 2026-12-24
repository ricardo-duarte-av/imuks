import GomuksNetwork

/// Holds an account's stream open while it's wanted: the app is in the foreground and showing the account.
public actor StreamController {
    private let connection: GomuksConnection
    private let transport: any HTTPTransport
    private var running: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    private var wanted = false

    init(connection: GomuksConnection, transport: any HTTPTransport) {
        self.connection = connection
        self.transport = transport
    }

    /// Opens the stream, or makes sure that a kept one is still good.
    public func start() async {
        wanted = true
        stopping?.cancel()
        stopping = nil
        await refresh()
    }

    /// Closes the stream, after `linger` so that a quick app switch doesn't cost a reconnect. Returns once
    /// it's closed, or wanted again.
    public func stop(after linger: Duration = .zero) async {
        wanted = false
        stopping?.cancel()
        let stopping = Task {
            if linger > .zero { try? await Task.sleep(for: linger) }
            if !wanted { await close() }
        }
        self.stopping = stopping
        await stopping.value
    }

    /// The network changed: connections made on the old one are no use, and there's no point waiting.
    public func networkChanged() async {
        if wanted { await refresh() }
    }

    /// A fresh attempt now, e.g. the user tapped "retry" or logged in again.
    public func restart() async {
        await close()
        if wanted { await refresh() }
    }

    private func refresh() async {
        // Nothing may go out on a connection left from before.
        await transport.dropIdleConnections()
        if await connection.isStale() { await close() }
        guard wanted else { return }
        if running == nil {
            running = Task {
                await connection.run()
                running = nil // only when it gave up by itself: the login was rejected
            }
        } else {
            await connection.reconnectNow()
        }
    }

    private func close() async {
        guard let task = running else { return }
        task.cancel()
        await task.value
    }
}
