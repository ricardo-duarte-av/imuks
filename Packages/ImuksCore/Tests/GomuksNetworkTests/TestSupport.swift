import Foundation
import GomuksProtocol
import Synchronization

@testable import GomuksNetwork

let runLine = #"{"command":"run_id","request_id":0,"data":{"run_id":"123","listener_id":42}}"#
let initLine = #"{"command":"init_complete","request_id":0,"data":{}}"#

actor MemorySession: SessionStore {
    var creds: Credentials?
    var current: String?

    init(server: String = "https://gomuks.example.org", token: String? = "tok", password: String = "pw") {
        creds = Credentials(server: URL(string: server)!, username: "alice", password: password)
        current = token
    }

    func credentials() -> Credentials? { creds }
    func token() -> String? { current }
    func saveToken(_ token: String?) { current = token }
}

/// Answers requests from a script, and remembers them. The last answer repeats.
final class ScriptedTransport: HTTPTransport {
    enum Answer: Sendable {
        case response(Int, String = "")
        case failure(TransportError)
        /// Lines, then the connection closes (or hangs open).
        case lines([String], open: Bool = false)
    }

    private let state: Mutex<(answers: [Answer], requests: [HTTPRequest])>
    /// What `/auth` answers; not part of the script, nor counted in `requests`.
    let login: Answer
    let logins = Mutex(0)

    init(_ answers: [Answer], login: Answer = .response(200, #"{"token":"fresh"}"#)) {
        state = Mutex((answers, []))
        self.login = login
    }

    var requests: [HTTPRequest] { state.withLock(\.requests) }

    private func answer(_ request: HTTPRequest) async -> Answer {
        if request.url.path.hasSuffix("/auth") {
            logins.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(20)) // long enough for others to pile up
            return login
        }
        return state.withLock { state in
            state.requests.append(request)
            return state.answers.count > 1 ? state.answers.removeFirst() : state.answers[0]
        }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        switch await answer(request) {
        case .response(let status, let body): return HTTPResponse(status: status, body: Array(body.utf8))
        case .failure(let error): throw error
        case .lines: return HTTPResponse(status: 200)
        }
    }

    func open(_ request: HTTPRequest) async throws -> LineResponse {
        let (stream, output) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        switch await answer(request) {
        case .response(let status, _):
            output.finish()
            return LineResponse(status: status, lines: stream)
        case .failure(let error): throw error
        case .lines(let lines, let open):
            for line in lines { output.yield(Array(line.utf8)) }
            if open { Task { [output] in try? await Task.sleep(for: .seconds(30)); output.finish() } } else { output.finish() }
            return LineResponse(status: 200, lines: stream)
        }
    }
}

extension HTTPRequest {
    func query(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

struct TimedOut: Error {}

/// Fails rather than hanging the suite.
func within<T: Sendable>(_ limit: Duration, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(for: limit)
            throw TimedOut()
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
