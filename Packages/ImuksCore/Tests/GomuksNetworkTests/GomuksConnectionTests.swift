import Foundation
import GomuksProtocol
import Synchronization
import Testing

@testable import GomuksNetwork

struct GomuksConnectionTests {
    private actor MemoryResume: ResumeStore {
        var point: ResumePoint
        var reconnects: [Bool] = []

        init(_ point: ResumePoint = ResumePoint()) { self.point = point }

        func load(reconnect: Bool) -> ResumePoint {
            reconnects.append(reconnect)
            return point
        }

        func save(_ point: ResumePoint) { self.point = point }
    }

    private func connection(
        _ transport: ScriptedTransport,
        _ resume: MemoryResume = MemoryResume(),
        firstBackoff: Duration = .milliseconds(10),
        acknowledgeEvery: Duration = .seconds(10),
        sink: @escaping @Sendable (GomuksFrame) async throws -> Void = { _ in }
    ) -> GomuksConnection {
        GomuksConnection(
            sse: SSEClient(client: GomuksClient(transport: transport, store: MemorySession())),
            resumeStore: resume,
            firstBackoff: firstBackoff,
            acknowledgeEvery: acknowledgeEvery,
            sink: sink
        )
    }

    private func wait(
        _ connection: GomuksConnection,
        until condition: @escaping @Sendable (ConnectionState) -> Bool
    ) async throws {
        try await within(.seconds(10)) {
            for await state in connection.state.values() where condition(state) { return }
        }
    }

    @Test func reconnectsFromTheLastAppliedEventWithTheStoresCatchUpTimestamp() async throws {
        let transport = ScriptedTransport([
            .lines([
                #"{"command":"run_id","request_id":0,"data":{"run_id":"7","listener_id":3}}"#,
                #"{"command":"sync_complete","request_id":0,"data":{"server_timestamp":500,"clear_state":true}}"#,
                initLine,
                #"{"command":"typing","request_id":-10,"data":{"room_id":"!r"}}"#,
                #"{"command":"sync_complete","request_id":-11,"data":{"server_timestamp":600}}"#,
            ]),
            .response(503),
        ])
        // The store owns the catch-up timestamp (only it knows the data behind it is complete).
        let resume = MemoryResume(ResumePoint(lastServerTs: 450))
        let applied = Mutex(0)
        let connection = connection(transport, resume) { _ in applied.withLock { $0 += 1 } }
        let running = Task { await connection.run() }
        try await wait(connection) { if case .retrying(_, _, "HTTP 503") = $0 { true } else { false } }
        running.cancel()
        await running.value

        #expect(applied.withLock(\.self) == 5)
        let second = transport.requests[1]
        #expect(second.query("run_id") == "7")
        #expect(second.query("last_received_event") == "-11")
        #expect(second.query("prev_listener_id") == "3")
        #expect(second.query("last_server_ts") == "450")
        #expect(await resume.point == ResumePoint(runID: "7", lastRequestID: -11, listenerID: 3, lastServerTs: 450))
        #expect(await resume.reconnects.prefix(2) == [false, true])
        #expect(connection.state.value == .idle)
    }

    @Test func aRejectedPasswordStopsTheLoop() async throws {
        let transport = ScriptedTransport([.response(401)], login: .response(401))
        let connection = connection(transport)
        try await within(.seconds(10)) { await connection.run() }
        #expect(connection.state.value == .authFailed)
        #expect(transport.requests.count == 1)
    }

    @Test func aFrameThatFailsToApplyIsNotSkipped() async throws {
        struct DiskFull: Error {}
        let transport = ScriptedTransport([
            .lines([runLine, #"{"command":"typing","request_id":-10,"data":{"room_id":"!r"}}"#])
        ])
        let resume = MemoryResume()
        let connection = connection(transport, resume) { if $0.requestID < 0 { throw DiskFull() } }
        let running = Task { await connection.run() }
        try await wait(connection) { if case .retrying = $0 { true } else { false } }
        running.cancel()
        await running.value
        #expect(await resume.point.lastRequestID == 0)
    }

    @Test func resyncReconnectsWithoutBackingOff() async throws {
        let transport = ScriptedTransport([.lines([runLine]), .lines([runLine, initLine], open: true)])
        let first = Mutex(true)
        let connection = connection(transport, firstBackoff: .seconds(60)) { _ in
            if first.withLock({ value in defer { value = false }; return value }) { throw ResyncRequired("other user") }
        }
        let running = Task { await connection.run() }
        try await wait(connection) { $0 == .live }
        running.cancel()
        try await within(.seconds(2)) { await running.value }
    }

    @Test func reconnectNowSkipsTheWait() async throws {
        let transport = ScriptedTransport([.response(503), .lines([runLine, initLine], open: true)])
        let connection = connection(transport, firstBackoff: .seconds(60))
        let running = Task { await connection.run() }
        try await wait(connection) { if case .retrying = $0 { true } else { false } }
        await connection.reconnectNow()
        try await wait(connection) { $0 == .live }
        #expect(await !connection.isStale())
        #expect(await connection.isStale(now: .now + .seconds(21)))
        running.cancel()
    }

    @Test func appliedEventsAreAcknowledgedOnce() async throws {
        let transport = ScriptedTransport([
            .lines([runLine, initLine, #"{"command":"typing","request_id":-10,"data":{"room_id":"!r"}}"#], open: true),
            .response(200),
        ])
        let connection = connection(transport, acknowledgeEvery: .milliseconds(20))
        let running = Task { await connection.run() }
        @Sendable func pings() -> [HTTPRequest] { transport.requests.filter { $0.url.path.hasSuffix("/sse/ping") } }
        try await within(.seconds(10)) {
            while pings().isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        }
        // Time for a second one, which mustn't come.
        try await Task.sleep(for: .milliseconds(200))
        running.cancel()
        let pings = pings()
        #expect(pings.count == 1)
        #expect(pings.first?.query("last_received_event") == "-10")
        #expect(pings.first?.query("listener_id") == "42")
    }
}
