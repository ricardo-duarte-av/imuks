import Foundation
import GomuksProtocol

/// Where to pick the stream up from. All-zero means "fresh initial sync".
public struct ResumePoint: Sendable, Equatable {
    /// Backend run the other fields belong to; resuming only works within the same run.
    public var runID: String?
    /// Most recent (most negative) buffered request ID applied locally.
    public var lastRequestID: Int64
    public var listenerID: Int64
    /// `server_timestamp` of the last fully applied sync. With a cache that is still intact, gomuks sends
    /// only what changed since (a catch-up) instead of the full snapshot.
    public var lastServerTs: Int64

    public init(runID: String? = nil, lastRequestID: Int64 = 0, listenerID: Int64 = 0, lastServerTs: Int64 = 0) {
        self.runID = runID
        self.lastRequestID = lastRequestID
        self.listenerID = listenerID
        self.lastServerTs = lastServerTs
    }

    var query: [(String, String)] {
        var query: [(String, String)] = []
        if let runID { query.append(("run_id", runID)) }
        if lastRequestID != 0 { query.append(("last_received_event", String(lastRequestID))) }
        if listenerID != 0 { query.append(("prev_listener_id", String(listenerID))) }
        if lastServerTs != 0 { query.append(("last_server_ts", String(lastServerTs))) }
        return query
    }
}

public struct HTTPStatusError: Error, Sendable, Equatable {
    public var status: Int
}

/// One `GET /_gomuks/sse` connection in `application/jsonl` form: one JSON object per line, `null` as the
/// keepalive (every ~15 s). Reconnecting is `GomuksConnection`'s job.
public struct SSEClient: Sendable {
    /// About a quarter of the size. gomuks' deflate has no zlib header, which Apple's URLSession decodes, as
    /// it arrives; it doesn't know zstd, and Linux (only for tests) does neither.
    #if canImport(Darwin)
        private static let encoding = "deflate"
    #else
        private static let encoding = "identity"
    #endif

    private let client: GomuksClient

    public init(client: GomuksClient) { self.client = client }

    /// The raw lines, keepalives included. Ends when the server closes the stream.
    public func open(_ resume: ResumePoint) async throws -> AsyncThrowingStream<[UInt8], any Error> {
        let response = try await client.open(
            "GET", { $0.gomuks("sse", query: resume.query) },
            // Left to itself, URLSession also offers encodings that gomuks would send in a form it can't read.
            headers: ["Accept": "application/jsonl", "Accept-Encoding": Self.encoding]
        )
        guard response.status == 200 else { throw HTTPStatusError(status: response.status) }
        return response.lines
    }

    /// `POST /_gomuks/sse/ping`: tells gomuks which buffered events are applied here, so it can drop them.
    func acknowledge(_ point: ResumePoint) async -> Bool {
        guard let runID = point.runID, point.lastRequestID != 0, point.listenerID != 0 else { return false }
        let query = [
            ("run_id", runID),
            ("listener_id", String(point.listenerID)),
            ("last_received_event", String(point.lastRequestID)),
        ]
        let response = try? await client.send("POST", { $0.gomuks("sse", "ping", query: query) }, body: [])
        return response?.isSuccess ?? false
    }
}
