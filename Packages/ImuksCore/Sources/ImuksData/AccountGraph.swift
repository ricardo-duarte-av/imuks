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
    let push: any PushRegistrar

    init(account: Account, locations: StorageLocations, secrets: any SecretStore, transport: any HTTPTransport) throws {
        self.account = account
        let directory = locations.directory(for: account.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let client = GomuksClient(transport: transport, store: AccountSession(account: account, secrets: secrets))
        let exec = ExecClient(client: client)
        let cache = try Self.openCache(locations.cache(for: account.id))
        let ingestor = SyncIngestor(database: cache)
        let outboxDatabase = try OutboxDatabase(at: locations.outbox(for: account.id))
        let connection = GomuksConnection(sse: SSEClient(client: client), resumeStore: ingestor) { frame in
            try await ingestor.apply(frame)
        }
        self.exec = exec
        self.cache = cache
        self.ingestor = ingestor
        self.outboxDatabase = outboxDatabase
        self.connection = connection
        stream = StreamController(connection: connection, transport: transport)
        outbox = Outbox(database: outboxDatabase, transport: exec.once, onAccepted: { _ in })
        push = NoPush()
    }

    /// The cache can always be rebuilt from gomuks, so a damaged one is replaced rather than fatal.
    private static func openCache(_ file: URL) throws -> CacheDatabase {
        do { return try CacheDatabase(at: file) } catch {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
            return try CacheDatabase(at: file)
        }
    }

    func close() async {
        await stream.stop()
        await outbox.stop()
        try? cache.writer.close()
        try? outboxDatabase.writer.close()
    }
}
