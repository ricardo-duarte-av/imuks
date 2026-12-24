import Foundation
import GomuksNetwork
import GomuksProtocol
import ImuksData
import Synchronization

/// A made-up gomuks that lives in the app: what UI tests and screenshots show. All names are invented.
///
/// Any address and username will do, with the password `demo`.
public final class DemoServer: HTTPTransport {
    public static let password = "demo"

    /// What the app has marked read: event IDs, in order.
    public let marked = Mutex<[String]>([])
    private let data = DemoData(now: Int64(Date().timeIntervalSince1970 * 1000))
    /// How long it takes to answer a request for older messages.
    private let historyDelay: Duration

    public init(historyDelay: Duration = .zero) { self.historyDelay = historyDelay }

    /// The app's accounts, on this server and forgotten when the app quits.
    public static func accounts(
        signedIn: Bool, on server: DemoServer = DemoServer(historyDelay: .seconds(1))
    ) async throws -> Accounts {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("imuks-demo-\(UUID())")
        let accounts = try Accounts(locations: StorageLocations(root: root), secrets: MemorySecretStore()) { server }
        if signedIn { _ = await accounts.login(server: "gomuks.example.org", username: "robin", password: password) }
        return accounts
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.url.path.hasSuffix("/_gomuks/auth") {
            let expected = Data("robin:\(Self.password)".utf8).base64EncodedString()
            return request.headers["Authorization"] == "Basic \(expected)"
                ? Self.json(["token": "demo"]) : HTTPResponse(status: 401)
        }
        if request.url.path.contains("/_gomuks/media/") {
            guard let picture = DemoPicture.named(request.url.lastPathComponent) else { return HTTPResponse(status: 404) }
            return HTTPResponse(status: 200, body: picture)
        }
        let params = (try? JSONValue(parsing: request.body ?? [])) ?? [:]
        switch request.url.lastPathComponent {
        case "paginate":
            let before = params["max_timeline_id"]?.int64 ?? 0
            if before != 0 { try await Task.sleep(for: historyDelay) }
            return Self.json(data.page(of: params["room_id"]?.string ?? "", before: before, limit: params["limit"]?.int ?? 50))
        case "get_specific_room_state": return Self.json(data.members(params["keys"]?.array ?? []))
        case "mark_read":
            marked.withLock { $0.append(params["event_id"]?.string ?? "") }
            return Self.json(true)
        default: return Self.json([:])
        }
    }

    public func open(_ request: HTTPRequest) async throws -> LineResponse {
        let (lines, output) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        for frame in data.stream() {
            output.yield(Array(frame.serialized.utf8))
        }
        let keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                output.yield(Array("null".utf8))
            }
        }
        output.onTermination = { _ in keepAlive.cancel() }
        return LineResponse(status: 200, lines: lines)
    }

    private static func json(_ value: JSONValue) -> HTTPResponse {
        HTTPResponse(status: 200, body: Array(value.serialized.utf8))
    }
}
