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
    /// Commands other than reading, in order: what tests look at.
    public let received = Mutex<[(command: String, params: JSONValue)]>([])
    private struct Live {
        var output: AsyncThrowingStream<[UInt8], any Error>.Continuation?
        var room = DemoRoomChanges()
        var frame: Int64 = -1
    }
    private let live = Mutex(Live())
    /// Pictures sent to us, by the ID they were given.
    private let pictures = Mutex<[String: [UInt8]]>([:])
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
            let id = request.url.lastPathComponent
            guard let picture = DemoPicture.named(id) ?? pictures.withLock({ $0[id] }) else { return HTTPResponse(status: 404) }
            return HTTPResponse(status: 200, body: picture)
        }
        let params = (try? JSONValue(parsing: request.body ?? [])) ?? [:]
        let command = request.url.lastPathComponent
        if ["send_message", "send_event", "redact_event", "resend_event", "set_typing"].contains(command) {
            received.withLock { $0.append((command, params)) }
            return try await carryOut(command, params)
        }
        switch command {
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

    /// Takes what's sent, answers with its local echo, and lets it come round on the stream a moment later.
    private func carryOut(_ command: String, _ params: JSONValue) async throws -> HTTPResponse {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        // For showing what that looks like.
        if params["text"]?.string == Self.refused {
            return HTTPResponse(status: 418, body: Array(#"{"errcode":"M_FORBIDDEN","error":"You can't say that"}"#.utf8))
        }
        guard let (echo, events) = live.withLock({ $0.room.carryOut(command, params, in: data, now: now) }) else {
            return Self.json([:])
        }
        let roomID = params["room_id"]?.string ?? ""
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            live.withLock { live in
                live.frame -= 1
                live.output?.yield(Array(DemoData.live(roomID, events, frame: live.frame).serialized.utf8))
            }
        }
        return Self.json(echo)
    }

    /// The message this server won't take.
    public static let refused = "Please refuse this"

    public func open(_ request: HTTPRequest) async throws -> LineResponse {
        if request.url.lastPathComponent == "upload" { return upload(request) }
        let (lines, output) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        for frame in data.stream() {
            output.yield(Array(frame.serialized.utf8))
        }
        live.withLock { $0.output = output }
        let keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                output.yield(Array("null".utf8))
            }
        }
        output.onTermination = { _ in keepAlive.cancel() }
        return LineResponse(status: 200, lines: lines)
    }

    private func upload(_ request: HTTPRequest) -> LineResponse {
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { query.first { $0.name == name }?.value ?? "" }
        let id = pictures.withLock { pictures in
            let id = "sent\(pictures.count)"
            pictures[id] = request.body ?? []
            return id
        }
        let url = JSONValue.string("mxc://example.org/\(id)")
        var content: JSONObject = [
            "msgtype": "m.image", "body": .string(value("filename")), "filename": .string(value("filename")),
            "info": [
                "w": 900, "h": 600, "mimetype": .string(request.headers["Content-Type"] ?? ""),
                "size": .int(Int64(request.body?.count ?? 0)),
            ],
        ]
        if value("encrypt") == "true" { content["file"] = ["url": url] } else { content["url"] = url }
        let (lines, output) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        output.yield(Array("0.5".utf8))
        output.yield(Array(JSONValue.object(content).serialized.utf8))
        output.finish()
        return LineResponse(status: 200, lines: lines)
    }

    private static func json(_ value: JSONValue) -> HTTPResponse {
        HTTPResponse(status: 200, body: Array(value.serialized.utf8))
    }
}
