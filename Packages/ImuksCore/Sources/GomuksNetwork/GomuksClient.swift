import Foundation
import GomuksProtocol

/// One account's login, as the network layer needs it. Implemented over the Keychain.
public protocol SessionStore: Sendable {
    func credentials() async -> Credentials?
    func token() async -> String?
    func saveToken(_ token: String?) async
}

public enum AuthResult: Sendable, Equatable {
    case success(token: String)
    /// Username/password rejected.
    case badCredentials
    /// Refused to send a password over plain HTTP.
    case insecureTransport
    case serverError(status: Int, message: String)
    case networkError(TransportError)
}

/// Requests to one account's gomuks, logged in as that account. Holding its own session is what keeps two
/// accounts apart even when they're on the same server.
///
/// The token goes as the `gomuks_auth` cookie. On a 401 a fresh one is fetched with the stored password and
/// the request is repeated once: a 401 means the command never ran, so that can't run it twice.
public actor GomuksClient {
    private let transport: any HTTPTransport
    private let store: any SessionStore
    private var refreshing: Task<String?, any Error>?

    public init(transport: any HTTPTransport, store: any SessionStore) {
        self.transport = transport
        self.store = store
    }

    /// `POST /_gomuks/auth` with HTTP Basic: the session token, valid for 7 days.
    public static func login(_ credentials: Credentials, over transport: any HTTPTransport) async -> AuthResult {
        guard credentials.isSecure else { return .insecureTransport }
        let basic = Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
        let request = HTTPRequest(
            method: "POST",
            url: credentials.server.gomuks("auth", query: [("output", "json"), ("no_prompt", "true")]),
            headers: ["Authorization": "Basic \(basic)"],
            body: []
        )
        do {
            let response = try await transport.send(request)
            if response.status == 401 { return .badCredentials }
            guard response.isSuccess else {
                return .serverError(status: response.status, message: response.errorText)
            }
            guard let token = try? JSONValue(parsing: response.body)["token"]?.string, !token.isEmpty else {
                return .serverError(status: response.status, message: "No token in the response")
            }
            return .success(token: token)
        } catch {
            return .networkError(error as? TransportError ?? TransportError("Cancelled", neverReachedServer: false))
        }
    }

    public func send(
        _ method: String = "GET",
        _ endpoint: @Sendable (URL) -> URL,
        headers: [String: String] = [:],
        body: [UInt8]? = nil
    ) async throws -> HTTPResponse {
        let transport = transport
        return try await authorized(method, endpoint, headers, body, transport.send) { $0.status }
    }

    public func open(
        _ method: String, _ endpoint: @Sendable (URL) -> URL, headers: [String: String], body: [UInt8]? = nil
    ) async throws -> LineResponse {
        let transport = transport
        return try await authorized(method, endpoint, headers, body, transport.open) { $0.status }
    }

    private func authorized<Response: Sendable>(
        _ method: String,
        _ endpoint: @Sendable (URL) -> URL,
        _ headers: [String: String],
        _ body: [UInt8]?,
        _ perform: @Sendable (HTTPRequest) async throws -> Response,
        status: @Sendable (Response) -> Int
    ) async throws -> Response {
        guard let server = await store.credentials()?.server else { throw TransportError.notLoggedIn }
        var request = HTTPRequest(method: method, url: endpoint(server), headers: headers, body: body)

        var token = await store.token()
        if token == nil { token = try await refresh(replacing: nil) }
        request.headers["Cookie"] = token.map { "gomuks_auth=\($0)" }
        let response = try await perform(request)
        guard status(response) == 401, let rejected = token,
            let fresh = try await refresh(replacing: rejected)
        else { return response }
        request.headers["Cookie"] = "gomuks_auth=\(fresh)"
        return try await perform(request)
    }

    /// A new token, or nil if the password was rejected. Requests that fail together share one login.
    ///
    /// Not being able to ask (offline, server down) throws instead: it must not look like a wrong password,
    /// which signs the user out of the stream until they log in again.
    private func refresh(replacing rejected: String?) async throws -> String? {
        if let refreshing { return try await refreshing.value }
        if let current = await store.token(), current != rejected { return current }
        if let refreshing { return try await refreshing.value } // started while we read the token
        let task = Task { [store, transport] () throws -> String? in
            guard let credentials = await store.credentials() else { throw TransportError.notLoggedIn }
            switch await Self.login(credentials, over: transport) {
            case .success(let token):
                await store.saveToken(token)
                return token
            case .badCredentials:
                await store.saveToken(nil)
                return nil
            // The request waiting for this token hasn't been sent, whatever happened to the login.
            case .insecureTransport:
                throw TransportError("Won't send the password without TLS", neverReachedServer: true)
            case .serverError(let status, let message):
                throw TransportError("Login failed (HTTP \(status)): \(message)", neverReachedServer: true)
            case .networkError(let error):
                throw TransportError(error.message, neverReachedServer: true)
            }
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }
}

extension HTTPResponse {
    /// The start of an error body, for showing.
    var errorText: String { String(decoding: body.prefix(200), as: UTF8.self) }
}
