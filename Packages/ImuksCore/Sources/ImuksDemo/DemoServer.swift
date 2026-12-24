import Foundation
import GomuksNetwork
import GomuksProtocol
import ImuksData

/// A made-up gomuks that lives in the app: what UI tests and screenshots show. All names are invented.
///
/// Any address and username will do, with the password `demo`.
public final class DemoServer: HTTPTransport {
    public static let password = "demo"

    public init() {}

    /// The app's accounts, on this server and forgotten when the app quits.
    public static func accounts(signedIn: Bool) async throws -> Accounts {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("imuks-demo-\(UUID())")
        let server = DemoServer()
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
        if request.url.path.contains("/_gomuks/media/") { return HTTPResponse(status: 404) }
        return Self.json([:])
    }

    public func open(_ request: HTTPRequest) async throws -> LineResponse {
        let (lines, output) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        for frame in DemoData.stream(now: Int64(Date().timeIntervalSince1970 * 1000)) {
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
