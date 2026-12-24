import Foundation
import GomuksNetwork
import GomuksProtocol
import ImuksDatabase

/// Everything that belongs to one gomuks account: its login, its files, its stream and what's built on them.
/// Built once per account and kept, also while another is shown: its unsent messages still go out.
public final class AccountGraph: Sendable {
    public let account: Account
    public let exec: ExecClient
    public let cache: CacheDatabase
    public let ingestor: SyncIngestor
    public let connection: GomuksConnection
    public let stream: StreamController
    public let outbox: Outbox
    public let outboxDatabase: OutboxDatabase
    public let timelines: TimelineStore
    public let media: MediaStore
    let push: any PushRegistrar
    private let following: Task<Void, Never>

    init(account: Account, locations: StorageLocations, secrets: any SecretStore, transport: any HTTPTransport) throws {
        self.account = account
        let directory = locations.directory(for: account.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let client = GomuksClient(transport: transport, store: AccountSession(account: account, secrets: secrets))
        let exec = ExecClient(client: client)
        let cache = try Self.openCache(locations.cache(for: account.id))
        let ingestor = SyncIngestor(database: cache)
        let outboxDatabase = try OutboxDatabase(at: locations.outbox(for: account.id))
        let timelines = TimelineStore { roomID, maxTimelineID, limit in
            let params: JSONObject = [
                "room_id": .string(roomID), "max_timeline_id": .int(maxTimelineID), "limit": .int(Int64(limit)),
            ]
            guard case .ok(let page) = await exec.read("paginate", params) else { return nil }
            return try? PaginationResponse(json: page)
        }
        let connection = GomuksConnection(sse: SSEClient(client: client), resumeStore: ingestor) { frame in
            try await ingestor.apply(frame)
            await timelines.apply(frame)
        }
        self.exec = exec
        self.cache = cache
        self.ingestor = ingestor
        self.outboxDatabase = outboxDatabase
        self.connection = connection
        self.timelines = timelines
        let uploads = locations.uploads(for: account.id)
        let media = MediaStore(client: client, directory: locations.media(for: account.id), uploads: uploads)
        self.media = media
        stream = StreamController(connection: connection, transport: transport)
        outbox = Outbox(
            database: outboxDatabase, transport: exec.once, uploads: uploads,
            upload: { await MediaUploader(client: client).upload($0, as: $1, encrypted: $2) },
            onUploaded: { await media.adopt($0, as: $1) },
            onAccepted: { await timelines.accepted($0, answer: $1) }
        )
        push = NoPush()
        // Timelines are only as current as the stream, so they're told when it comes and goes. Ends with the
        // connection, which nothing here holds on to.
        let states = connection.state.values()
        following = Task {
            var live = false
            for await state in states where (state == .live) != live {
                live.toggle()
                await timelines.streamChanged(up: live)
            }
        }
    }

    /// The cache can always be rebuilt from gomuks, so a damaged one is replaced rather than fatal.
    private static func openCache(_ file: URL) throws -> CacheDatabase {
        do { return try CacheDatabase(at: file) } catch {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
            return try CacheDatabase(at: file)
        }
    }

    func close() async {
        following.cancel()
        await stream.stop()
        await outbox.stop()
        try? cache.writer.close()
        try? outboxDatabase.writer.close()
    }
}
