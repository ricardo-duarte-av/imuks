import Foundation
import GomuksNetwork
import GomuksProtocol
import ImuksDatabase
import Synchronization
import Testing

@testable import ImuksData

/// Ported from xmuks. The outbox's one promise: a message is never sent twice. Every scenario checks which
/// `txn_id`s reached the transport: gomuks collapses repeats of one, so "twice" means two different txn_ids
/// for one message that could both have reached gomuks.
struct OutboxTests {
    struct Call: Equatable {
        var room: String
        var text: String?
        var txnID: String
        var startTs: Int64
    }

    final class Gomuks: Sendable {
        let now = Mutex<Int64>(1_000_000)
        let calls = Mutex<[Call]>([])
        let answers = Mutex<[String: [ExecResult]]>([:])
        let echoes = Mutex<[Int64]>([])
        /// Rooms whose requests never return.
        let hanging = Mutex<Set<String>>([])

        func execute(_ params: JSONObject, _ envelope: ExecEnvelope) async -> ExecResult {
            let room = params["room_id"]?.string ?? ""
            calls.withLock {
                $0.append(Call(room: room, text: params["text"]?.string, txnID: envelope.txnID, startTs: envelope.startTs))
            }
            if hanging.withLock({ $0.contains(room) }) { try? await Task.sleep(for: .seconds(60)) }
            return answers.withLock { $0[room]?.isEmpty == false ? $0[room]!.removeFirst() : OutboxTests.accepted }
        }

        func advance(_ ms: Int64) { now.withLock { $0 += ms } }
        func answer(_ room: String = "!r", _ results: ExecResult...) { answers.withLock { $0[room] = results } }
        var txnIDs: Set<String> { Set(calls.withLock { $0.map(\.txnID) }) }
        var callCount: Int { calls.withLock(\.count) }
    }

    static let accepted = ExecResult.ok([
        "rowid": 7, "room_id": "!r", "event_id": "", "sender": "@me:x", "type": "m.room.message", "pending": true,
    ])
    static let noAnswer = ExecResult.networkError(TransportError("timed out", neverReachedServer: false))
    static let neverConnected = ExecResult.networkError(TransportError("refused", neverReachedServer: true))

    let gomuks = Gomuks()
    let database: OutboxDatabase
    let outbox: Outbox

    init() throws {
        database = try OutboxDatabase()
        outbox = Outbox(
            database: database,
            clock: { [gomuks] in gomuks.now.withLock(\.self) },
            firstRetry: .milliseconds(10),
            transport: { [gomuks] _, params, envelope in await gomuks.execute(params, envelope) },
            onAccepted: { [gomuks] _, answer in
                if let echo = try? Event(json: answer) { gomuks.echoes.withLock { $0.append(echo.rowID) } }
            }
        )
    }

    private func send(_ room: String = "!r", _ text: String = "hi") async throws {
        try await outbox.enqueue(Outbox.sendMessage, ["room_id": .string(room), "text": .string(text)], in: room)
    }

    private func all(_ room: String = "!r") async throws -> [OutboxEntry] { try await database.entries(in: room) }

    private func eventually(_ condition: @Sendable () async throws -> Bool) async throws {
        for _ in 0..<500 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Didn't happen within 5 s")
    }

    @Test func acceptedLeavesTheOutboxAndBecomesTheLocalEcho() async throws {
        try await send()
        #expect(await outbox.sendNext(in: "!r") == .resolved)
        #expect(try await all().isEmpty)
        #expect(gomuks.echoes.withLock(\.self) == [7])
        #expect(await outbox.sendNext(in: "!r") == .nothingQueued)
    }

    @Test func retriesWithinTheWindowReuseTheSameTransaction() async throws {
        try await send()
        gomuks.answer("!r", Self.noAnswer, Self.noAnswer)
        for _ in 0..<3 {
            _ = await outbox.sendNext(in: "!r")
            gomuks.advance(10_000)
        }
        #expect(gomuks.callCount == 3)
        #expect(gomuks.txnIDs.count == 1)
        #expect(try await all().isEmpty)
    }

    @Test func maybeSentAndTooLateIsNeverSentAgain() async throws {
        try await send()
        gomuks.answer("!r", Self.noAnswer)
        _ = await outbox.sendNext(in: "!r")
        gomuks.advance(Outbox.safeWindowMs + 1)
        for _ in 0..<2 { _ = await outbox.sendNext(in: "!r") }
        #expect(gomuks.callCount == 1)
        #expect(try await all().map(\.state) == [.unknown])
    }

    @Test func aLaterFailureToConnectDoesNotForgetAnEarlierMaybe() async throws {
        try await send()
        gomuks.answer("!r", Self.noAnswer, Self.neverConnected)
        for _ in 0..<2 { _ = await outbox.sendNext(in: "!r") }
        gomuks.advance(Outbox.safeWindowMs + 1)
        _ = await outbox.sendNext(in: "!r")
        #expect(gomuks.txnIDs.count == 1)
        #expect(try await all().map(\.state) == [.unknown])
    }

    @Test(arguments: [neverConnected, .commandError(status: 503, errcode: nil, message: ""), .commandError(status: 401, errcode: nil, message: "")])
    func ifNothingReachedGomuksALateRetryGetsAFreshEnvelope(answer: ExecResult) async throws {
        try await send()
        gomuks.answer("!r", answer)
        _ = await outbox.sendNext(in: "!r")
        gomuks.advance(Outbox.safeWindowMs + 1)
        _ = await outbox.sendNext(in: "!r")
        #expect(gomuks.txnIDs.count == 2) // safe: the first never arrived
        #expect(try await all().isEmpty)
    }

    @Test func aCrashMidRequestCountsAsMaybeSent() async throws {
        // What the outbox writes just before a request leaves, left behind by a killed app.
        var entry = OutboxEntry(
            localID: "crashed", roomID: "!r", createdAt: 1_000_000, command: Outbox.sendMessage, params: "{}",
            txnID: "t1", startTs: 1_000_000
        )
        entry.maybeDelivered = true
        try await database.insert(entry)
        gomuks.advance(Outbox.safeWindowMs + 1)
        _ = await outbox.sendNext(in: "!r")
        #expect(gomuks.callCount == 0)
        #expect(try await all().map(\.state) == [.unknown])
    }

    @Test func aRejectedMessageFailsWithoutRetrying() async throws {
        try await send()
        gomuks.answer("!r", .commandError(status: 418, errcode: "X", message: "unknown command"))
        for _ in 0..<2 { _ = await outbox.sendNext(in: "!r") }
        #expect(gomuks.callCount == 1)
        let entry = try #require(try await all().first)
        #expect(entry.state == .failed)
        #expect(entry.error == "unknown command")
    }

    @Test func anExpiredEnvelopeAfterAPossibleDeliveryIsUnknown() async throws {
        try await send()
        let expired = ExecResult.commandError(status: 400, errcode: "FI.MAU.GOMUKS.REQUEST_EXPIRED", message: "")
        gomuks.answer("!r", Self.noAnswer, expired)
        for _ in 0..<3 { _ = await outbox.sendNext(in: "!r") }
        #expect(gomuks.callCount == 2)
        #expect(gomuks.txnIDs.count == 1)
        #expect(try await all().map(\.state) == [.unknown])
    }

    @Test func resendAndDiscardAreTheUsersChoice() async throws {
        try await send()
        gomuks.answer("!r", .commandError(status: 418, errcode: nil, message: "nope"))
        _ = await outbox.sendNext(in: "!r")
        try await outbox.resend(try #require(try await all().first).localID)
        _ = await outbox.sendNext(in: "!r")
        #expect(gomuks.txnIDs.count == 2)
        #expect(try await all().isEmpty)

        try await send()
        try await outbox.discard(try #require(try await all().first).localID)
        #expect(await outbox.sendNext(in: "!r") == .nothingQueued)
    }

    @Test func aHangingRoomHoldsUpNoOtherAndOrderHoldsWithinARoom() async throws {
        gomuks.hanging.withLock { $0 = ["!stuck"] }
        await outbox.start()
        try await send("!stuck")
        for number in 1...5 { try await send("!ok", "\(number)") }
        try await eventually { try await database.entries(in: "!ok").isEmpty }
        #expect(gomuks.calls.withLock { $0.filter { $0.room == "!ok" }.map(\.text) } == ["1", "2", "3", "4", "5"])
        #expect(await outbox.isSending)
        let stopping = await ContinuousClock().measure { await outbox.stop() }
        #expect(stopping < .seconds(5), "signing out must not wait for a retry")
        #expect(try await all("!stuck").map(\.maybeDelivered) == [true])
    }

    @Test func startingSendsWhatAPreviousRunLeftAndRetriesByItself() async throws {
        try await send("!a")
        try await send("!b")
        #expect(gomuks.callCount == 0, "nothing goes out before it's started")
        gomuks.answer("!a", Self.neverConnected, Self.neverConnected)
        await outbox.start()
        try await eventually { try await database.roomsWithQueued().isEmpty }
        try await eventually { await !outbox.isSending }
        #expect(gomuks.callCount == 4)
    }

    /// Nothing may be stranded when messages are added just as the worker finds nothing left to do.
    @Test func manyQuickSendsAllGoOutOnce() async throws {
        await outbox.start()
        for number in 0..<200 { try await send("!r", "\(number)") }
        try await eventually { try await all().isEmpty }
        #expect(gomuks.calls.withLock { $0.map(\.text) } == (0..<200).map(String.init))
    }

    private final class FileServer: Sendable {
        let uploads = FileManager.default.temporaryDirectory.appendingPathComponent("imuks-uploads-\(UUID())")
        let answers: Mutex<[ExecResult]>
        let sent = Mutex<[JSONObject]>([])
        init(_ answers: [ExecResult]) { self.answers = Mutex(answers) }

        var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: uploads.path)) ?? [] }

        func outbox(_ database: OutboxDatabase) -> Outbox {
            Outbox(
                database: database, firstRetry: .milliseconds(10),
                transport: { [self] _, params, _ in
                    sent.withLock { $0.append(params) }
                    return .ok(.null)
                },
                uploads: uploads,
                upload: { [self] _, _, _ in answers.withLock { $0.isEmpty ? .networkError(.notLoggedIn) : $0.removeFirst() } },
                onAccepted: { _, _ in }
            )
        }
    }

    private static let photo: JSONObject = ["text": "", "base_content": ["msgtype": "m.image", "filename": "a.jpg"]]

    @Test func aFileIsTriedUntilItIsUpAndWhatFollowsWaits() async throws {
        let server = FileServer([
            .networkError(TransportError("lost", neverReachedServer: false)),
            .commandError(status: 502, errcode: nil, message: ""),
            .ok(["msgtype": "m.file", "url": "mxc://x/1", "filename": "a.jpg"]),
        ])
        let database = try OutboxDatabase()
        let outbox = server.outbox(database)
        try await outbox.enqueue(Outbox.sendMessage, Self.photo, in: "!r", file: Data([1]))
        try await outbox.enqueue(Outbox.sendMessage, ["text": "after"], in: "!r")
        #expect(server.files.count == 1)
        await outbox.start()
        for _ in 0..<500 where await outbox.isSending { try await Task.sleep(for: .milliseconds(10)) }
        let sent = server.sent.withLock(\.self)
        #expect(sent.count == 2)
        #expect(sent[0]["base_content"]?["url"] == "mxc://x/1")
        #expect(sent[0]["base_content"]?["msgtype"] == "m.image")
        #expect(sent[1]["text"] == "after")
        #expect(server.files.isEmpty)
    }

    @Test func aRefusedFileFailsAndGoesWithItsEntry() async throws {
        let server = FileServer([.commandError(status: 500, errcode: "M_TOO_LARGE", message: "Too large")])
        let database = try OutboxDatabase()
        let outbox = server.outbox(database)
        let id = try await outbox.enqueue(Outbox.sendMessage, Self.photo, in: "!r", file: Data([1]))
        await outbox.start()
        for _ in 0..<500 where await outbox.isSending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try await database.entry(id)?.state == .failed)
        #expect(try await database.entry(id)?.error == "Too large")
        #expect(server.files.count == 1) // to try again with
        try await outbox.discard(id)
        #expect(server.files.isEmpty)
        #expect(server.sent.withLock(\.self).isEmpty)
    }

    @Test func onlyOurOwnNamesAreLocalFiles() {
        let id = UUID().uuidString
        #expect(LocalFile.name(LocalFile.mxc(id)) == id)
        #expect(LocalFile.name("mxc://imuks.invalid/..") == nil)
        #expect(LocalFile.name("mxc://example.org/\(id)") == nil)
    }
}
