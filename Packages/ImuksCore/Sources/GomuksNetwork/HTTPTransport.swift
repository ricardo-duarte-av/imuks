import Foundation

public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: [UInt8]?

    public init(method: String = "GET", url: URL, headers: [String: String] = [:], body: [UInt8]? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var body: [UInt8]

    public var isSuccess: Bool { (200..<300).contains(status) }

    public init(status: Int, body: [UInt8] = []) {
        self.status = status
        self.body = body
    }
}

/// A request that got no HTTP response.
public struct TransportError: Error, Sendable, Equatable {
    public var message: String
    /// The request provably never got to the server, so it can't have had any effect. False when in doubt:
    /// the outbox relies on this to never send a message twice.
    public var neverReachedServer: Bool

    public init(_ message: String, neverReachedServer: Bool) {
        self.message = message
        self.neverReachedServer = neverReachedServer
    }

    public static let notLoggedIn = TransportError("Not logged in", neverReachedServer: true)
}

/// A response whose body arrives over time, as lines without their terminators.
public struct LineResponse: Sendable {
    public var status: Int
    public var lines: AsyncThrowingStream<[UInt8], any Error>

    public init(status: Int, lines: AsyncThrowingStream<[UInt8], any Error>) {
        self.status = status
        self.lines = lines
    }
}

/// How requests leave the app. Both calls throw `TransportError`, or `CancellationError` when cancelled.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    /// Returns once the response headers are in. Dropping the lines closes the connection.
    func open(_ request: HTTPRequest) async throws -> LineResponse
    /// Makes the next requests use fresh connections. One left from before the app was suspended, or from
    /// another network, may have died silently, and a request on it hangs until it times out.
    func dropIdleConnections() async
}

extension HTTPTransport {
    public func dropIdleConnections() async {}
}
