import Foundation
import GomuksNetwork
import GomuksProtocol
import ImuksDatabase

/// The durable outbox: everything the user sends is written here first, then handed to gomuks over `/exec`,
/// and it is never sent twice.
///
/// gomuks collapses repeats of one `txn_id` while its `start_ts` is under ~2.5 minutes old, so:
/// - within `safeWindowMs` an entry is simply retried under the same envelope;
/// - past it, an entry no attempt can have reached gomuks with gets a fresh envelope and goes again;
/// - one that *may* have reached gomuks without an answer becomes `unknown`: never re-sent automatically,
///   the user decides.
///
/// Once gomuks accepts it the entry is gone and gomuks' own local echo (then the real event) takes over;
/// delivery to the homeserver is gomuks' job from there, with failures as the event's `send_error`.
///
/// Order holds within a room. Rooms are independent: each sends on its own, so one stuck request holds up
/// nothing else.
public actor Outbox {
    /// One attempt under the caller's envelope (`ExecClient.once`).
    public typealias Transport = @Sendable (String, JSONObject, ExecEnvelope) async -> ExecResult
    /// Uploads a file described by this content, encrypted or not: the content to send it with.
    public typealias Uploader = @Sendable (Data, JSONObject, Bool) async -> ExecResult

    public static let sendMessage = "send_message"
    public static let sendEvent = "send_event"
    public static let redactEvent = "redact_event"
    /// gomuks' limit is 2.5 minutes; margin for clock skew and transit.
    static let safeWindowMs: Int64 = 120_000

    private struct Worker {
        var task: Task<Void, Never>?
        var backoff: Task<Void, any Error>?
        /// Something changed since the worker last looked.
        var poked = false
    }

    private let database: OutboxDatabase
    private let transport: Transport
    private let onAccepted: @Sendable (OutboxEntry, JSONValue) async -> Void
    private let uploads: URL
    private let upload: Uploader
    private let onUploaded: @Sendable (_ file: Data, _ mxc: String) async -> Void
    private let clock: @Sendable () -> Int64
    private let firstRetry: Duration

    private var started = false
    private var workers: [String: Worker] = [:]
    private var attempts: [String: Int] = [:]

    public init(
        database: OutboxDatabase,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        firstRetry: Duration = .seconds(1),
        transport: @escaping Transport,
        /// Where files wait to be uploaded.
        uploads: URL = FileManager.default.temporaryDirectory,
        upload: @escaping Uploader = { _, _, _ in .networkError(.notLoggedIn) },
        /// A file is up, under this `mxc://` URI from now on.
        onUploaded: @escaping @Sendable (_ file: Data, _ mxc: String) async -> Void = { _, _ in },
        /// gomuks accepted an entry, with this answer: for a message, its local echo. The entry is still in the
        /// database, so that what it shows never goes missing in between.
        onAccepted: @escaping @Sendable (OutboxEntry, JSONValue) async -> Void
    ) {
        self.uploads = uploads
        self.upload = upload
        self.onUploaded = onUploaded
        self.database = database
        self.clock = clock
        self.firstRetry = firstRetry
        self.transport = transport
        self.onAccepted = onAccepted
    }

    // MARK: What the app calls

    /// Starts sending, beginning with what a previous run left. Again: tries everything now rather than at
    /// the next retry (e.g. the connection came back).
    public func start() async {
        if !started { await removeForgottenFiles() }
        started = true
        for roomID in (try? await database.roomsWithQueued()) ?? [] { poke(roomID) }
    }

    /// Stops sending, for good: the account is signing out. Unsent entries stay in the database.
    public func stop() async {
        started = false
        let tasks = workers.values.compactMap(\.task)
        for worker in workers.values {
            worker.backoff?.cancel()
            worker.task?.cancel()
        }
        for task in tasks { await task.value }
    }

    /// True while something is still on its way: worth asking iOS for a moment before being suspended.
    public var isSending: Bool { !workers.isEmpty }

    /// `file` is uploaded first: the params' `base_content` describes it.
    @discardableResult
    public func enqueue(
        _ command: String, _ params: JSONObject, in roomID: String, file: Data? = nil, encryptsFile: Bool = false
    ) async throws -> String {
        let now = clock()
        var params = params
        var name: String?
        if let file {
            let id = UUID().uuidString
            try FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)
            try file.write(to: uploads.appendingPathComponent(id), options: .atomic)
            var content = params["base_content"]?.object ?? [:]
            content["url"] = .string(LocalFile.mxc(id))
            params["base_content"] = .object(content)
            name = id
        }
        let entry = OutboxEntry(
            localID: UUID().uuidString, roomID: roomID, createdAt: now, command: command,
            params: JSONValue.object(params).serialized, txnID: ExecEnvelope.newTxnID(), startTs: now,
            file: name, encryptsFile: encryptsFile
        )
        try await database.insert(entry)
        poke(roomID)
        return entry.localID
    }

    /// The user chose to send a failed or maybe-sent entry again: a new, independent attempt.
    public func resend(_ localID: String) async throws {
        guard var entry = try await database.entry(localID), entry.state != .queued else { return }
        entry.state = .queued
        entry.txnID = ExecEnvelope.newTxnID()
        entry.startTs = clock()
        entry.maybeDelivered = false
        entry.error = nil
        try await database.update(entry)
        attempts[localID] = nil
        poke(entry.roomID)
    }

    public func discard(_ localID: String) async throws {
        let file = try await database.entry(localID)?.file
        try await database.delete(localID)
        if let file { remove(file) }
        attempts[localID] = nil
    }

    // MARK: Files

    private func remove(_ file: String) {
        try? FileManager.default.removeItem(at: uploads.appendingPathComponent(file))
    }

    /// Those whose entry never made it into the database, as when the app was killed between the two. Not
    /// recent ones: they may be about to.
    private func removeForgottenFiles() async {
        guard let needed = try? await database.files(),
            let files = try? FileManager.default.contentsOfDirectory(atPath: uploads.path)
        else { return }
        for file in files where UUID(uuidString: file) != nil && !needed.contains(file) {
            let path = uploads.appendingPathComponent(file).path
            let changed = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if let changed, changed.timeIntervalSinceNow < -3600 { remove(file) }
        }
    }

    /// Uploads the entry's file and puts what came of it in its message. Doing that twice is harmless: a file
    /// nobody was sent is all that's left of the first. nil when the entry is ready to go.
    private func uploadFile(of entry: inout OutboxEntry) async throws -> Step? {
        guard let file = entry.file else { return nil }
        guard let data = try? Data(contentsOf: uploads.appendingPathComponent(file)) else {
            return try await failed(entry, "The file to send is missing")
        }
        var params = try JSONValue(parsing: entry.params).object ?? [:]
        let ours = params["base_content"]?.object ?? [:]
        switch await upload(data, ours, entry.encryptsFile) {
        case .ok(let content):
            guard var content = content.object, let mxc = EventContent.media(content)?.mxc else {
                return try await failed(entry, "The server's answer to the upload makes no sense")
            }
            // Discarded meanwhile.
            guard try await database.entry(entry.localID) != nil else { return .resolved }
            content["msgtype"] = ours["msgtype"] ?? content["msgtype"]
            params["base_content"] = .object(content)
            entry.params = JSONValue.object(params).serialized
            entry.file = nil
            await onUploaded(data, mxc)
            try await database.update(entry)
            remove(file)
            return nil
        case .networkError, .commandError(401, _, _), .commandError(502, _, _), .commandError(503, _, _),
            .commandError(504, _, _):
            return .retry(backoff(entry))
        case .commandError(_, _, let message):
            return try await failed(entry, message)
        }
    }

    // MARK: Sending

    private func poke(_ roomID: String) {
        guard started else { return }
        workers[roomID, default: Worker()].poked = true
        workers[roomID]?.backoff?.cancel()
        if workers[roomID]?.task == nil {
            workers[roomID]?.task = Task { await run(roomID) }
        }
    }

    /// Sends a room's entries until none are left.
    private func run(_ roomID: String) async {
        while started {
            workers[roomID]?.poked = false
            switch await sendNext(in: roomID) {
            case .resolved: continue
            case .retry(let delay): await wait(delay, in: roomID)
            case .nothingQueued:
                // Unless something was added while we looked.
                if workers[roomID]?.poked == true { continue }
                workers[roomID] = nil
                return
            }
        }
        workers[roomID] = nil
    }

    private func wait(_ delay: Duration, in roomID: String) async {
        // Stopping cancels the backoffs there are; it must not have to sit out one that starts after.
        if !started || workers[roomID]?.poked == true { return }
        let sleeping = Task { try await Task.sleep(for: delay) }
        workers[roomID]?.backoff = sleeping
        _ = await sleeping.result
        workers[roomID]?.backoff = nil
    }

    enum Step: Equatable {
        case resolved
        case retry(Duration)
        case nothingQueued
    }

    /// One try at the room's oldest queued entry.
    func sendNext(in roomID: String) async -> Step {
        do {
            guard let entry = try await database.nextQueued(in: roomID) else { return .nothingQueued }
            return try await attempt(entry)
        } catch {
            // The database is failing (disk full?). Sending without recording it could send twice.
            return .retry(.seconds(30))
        }
    }

    private func attempt(_ queued: OutboxEntry) async throws -> Step {
        var entry = queued
        if let step = try await uploadFile(of: &entry) { return step }
        let now = clock()
        if now - entry.startTs > Self.safeWindowMs {
            if entry.maybeDelivered { return try await unknown(entry) }
            // Nothing ever reached gomuks: a fresh envelope is safe.
            entry.txnID = ExecEnvelope.newTxnID()
            entry.startTs = now
        }
        let deliveredBefore = entry.maybeDelivered
        // Record the risk before the request leaves: if the app dies mid-request, the entry counts as
        // possibly sent.
        entry.maybeDelivered = true
        try await database.update(entry)
        let params = try JSONValue(parsing: entry.params).object ?? [:]
        let result = await transport(entry.command, params, ExecEnvelope(txnID: entry.txnID, startTs: entry.startTs))

        switch result {
        case .ok(let data):
            await onAccepted(entry, data)
            try await database.delete(entry.localID)
            attempts[entry.localID] = nil
            return .resolved
        case .networkError(let error):
            entry.maybeDelivered = deliveredBefore || !error.neverReachedServer
            try await database.update(entry)
            return .retry(backoff(entry))
        case .commandError(let status, let errcode, let message):
            return try await rejected(entry, status, errcode, message, deliveredBefore)
        }
    }

    private func rejected(
        _ rejected: OutboxEntry, _ status: Int, _ errcode: String?, _ message: String, _ deliveredBefore: Bool
    ) async throws -> Step {
        var entry = rejected
        switch (errcode, status) {
        // gomuks refused the envelope before running anything.
        case ("FI.MAU.GOMUKS.REQUEST_EXPIRED", _):
            if deliveredBefore { return try await unknown(entry) }
            entry.txnID = ExecEnvelope.newTxnID()
            entry.startTs = clock()
            entry.maybeDelivered = false
            try await database.update(entry)
            return .retry(backoff(entry))
        case ("FI.MAU.GOMUKS.TIME_DESYNC", _):
            return try await failed(entry, "This device's clock is ahead of the server's")
        // Never ran: the login was refused, or a proxy couldn't reach gomuks.
        case (_, 401), (_, 502), (_, 503):
            entry.maybeDelivered = deliveredBefore
            try await database.update(entry)
            return .retry(backoff(entry))
        // The proxy gave up waiting: gomuks may be running it.
        case (_, 504):
            return .retry(backoff(entry))
        // gomuks ran the command and it failed: nothing was sent.
        default:
            return try await failed(entry, message)
        }
    }

    private func failed(_ rejected: OutboxEntry, _ message: String) async throws -> Step {
        var entry = rejected
        entry.state = .failed
        entry.error = message
        entry.maybeDelivered = false
        try await database.update(entry)
        attempts[entry.localID] = nil
        return .resolved
    }

    private func unknown(_ unanswered: OutboxEntry) async throws -> Step {
        var entry = unanswered
        entry.state = .unknown
        entry.maybeDelivered = true
        try await database.update(entry)
        attempts[entry.localID] = nil
        return .resolved
    }

    private func backoff(_ entry: OutboxEntry) -> Duration {
        let count = attempts[entry.localID, default: 0]
        attempts[entry.localID] = count + 1
        return min(firstRetry * (1 << min(count, 5)), .seconds(30))
    }
}
