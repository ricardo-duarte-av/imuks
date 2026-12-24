import Foundation
import Synchronization

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// `HTTPTransport` over `URLSession`. Each account has its own, so nothing (connections, cookies) is
/// shared between accounts. Built on the delegate rather than `bytes(for:)`, which Linux doesn't have.
public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession
    private let delegate = TaskRouter()

    /// `idleTimeout`: how long a connection may deliver nothing before it fails. For `/sse` that must be
    /// a few of gomuks' ~15 s keepalives.
    public init(idleTimeout: TimeInterval = 45) {
        let configuration = URLSessionConfiguration.ephemeral
        // The token is sent explicitly. A cookie jar would mix up two logins on one server.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = idleTimeout
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let (status, chunks) = try await start(request)
        var body: [UInt8] = []
        for try await chunk in chunks { body.append(contentsOf: chunk) }
        try Task.checkCancellation() // a cancelled task's stream just ends: that's not a whole body
        return HTTPResponse(status: status, body: body)
    }

    public func open(_ request: HTTPRequest) async throws -> LineResponse {
        let (status, chunks) = try await start(request)
        let (lines, output) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        // Holds the transport: letting go of it closes its connections, this one included.
        let splitting = Task { [self] in
            defer { withExtendedLifetime(self) {} }
            var splitter = LineSplitter()
            do {
                for try await chunk in chunks {
                    for line in splitter.append(chunk) { output.yield(line) }
                }
                if !Task.isCancelled, let last = splitter.finish() { output.yield(last) }
                output.finish()
            } catch {
                output.finish(throwing: error)
            }
        }
        output.onTermination = { _ in splitting.cancel() }
        return LineResponse(status: status, lines: lines)
    }

    #if canImport(Darwin)
        public func dropIdleConnections() async { await session.flush() }
    #endif

    private func start(_ request: HTTPRequest) async throws -> (Int, AsyncThrowingStream<Data, any Error>) {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        urlRequest.httpBody = request.body.map { Data($0) }
        let task = session.dataTask(with: urlRequest)
        let (chunks, output) = AsyncThrowingStream<Data, any Error>.makeStream()
        output.onTermination = { reason in
            if case .cancelled = reason { task.cancel() }
        }
        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.add(task, .init(headers: continuation, body: output))
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return (status, chunks)
    }
}

extension TransportError {
    /// Errors from before a request could be sent: name lookup, connecting and the TLS handshake.
    /// Anything else (a timeout, a lost connection) may have reached the server.
    private static let beforeSending: Set<URLError.Code> = [
        .badURL, .unsupportedURL, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet,
        .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
        .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
        .clientCertificateRequired, .internationalRoamingOff, .dataNotAllowed,
    ]

    init(_ error: any Error) {
        let code = (error as? URLError)?.code
        self.init(error.localizedDescription, neverReachedServer: code.map(Self.beforeSending.contains) ?? false)
    }
}

/// Hands each task's callbacks to whoever started it.
private final class TaskRouter: NSObject, URLSessionDataDelegate, Sendable {
    struct Receiver: Sendable {
        /// Resumed once, with the response status or the reason there is none; nil after that.
        var headers: CheckedContinuation<Int, any Error>?
        var body: AsyncThrowingStream<Data, any Error>.Continuation
    }

    private let receivers = Mutex<[Int: Receiver]>([:])

    func add(_ task: URLSessionTask, _ receiver: Receiver) {
        receivers.withLock { $0[task.taskIdentifier] = receiver }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let waiting = receivers.withLock { receivers in
            defer { receivers[dataTask.taskIdentifier]?.headers = nil }
            return receivers[dataTask.taskIdentifier]?.headers
        }
        waiting?.resume(returning: (response as? HTTPURLResponse)?.statusCode ?? 0)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let body = receivers.withLock { $0[dataTask.taskIdentifier]?.body }
        body?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let receiver = receivers.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        guard let error else {
            receiver.headers?.resume(throwing: TransportError("No response", neverReachedServer: false))
            receiver.body.finish()
            return
        }
        let reason: any Error =
            (error as? URLError)?.code == .cancelled ? CancellationError() : TransportError(error)
        receiver.headers?.resume(throwing: reason)
        receiver.body.finish(throwing: reason)
    }
}
