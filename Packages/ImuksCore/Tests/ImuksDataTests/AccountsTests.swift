import Foundation
import GomuksNetwork
import GomuksProtocol
import ImuksDatabase
import Synchronization
import Testing

@testable import ImuksData

/// Several gomuks accounts side by side must never see each other's logins, rooms or messages.
final class AccountsTests {
    /// Every gomuks there is: answers by who's asking, as the real ones do.
    final class Internet: Sendable {
        let requests = Mutex<[(path: String, cookie: String?)]>([])
        let offline = Mutex(false)

        struct Transport: HTTPTransport {
            let internet: Internet

            func send(_ request: HTTPRequest) async throws -> HTTPResponse {
                if internet.offline.withLock(\.self) { throw TransportError("offline", neverReachedServer: true) }
                if request.url.path.hasSuffix("/auth") {
                    let basic = request.headers["Authorization"]?.dropFirst(6) ?? ""
                    let login = Data(base64Encoded: String(basic)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                    let parts = login.split(separator: ":")
                    guard parts.last == "pw" else { return HTTPResponse(status: 401) }
                    return HTTPResponse(status: 200, body: Array(#"{"token":"\#(parts[0])"}"#.utf8))
                }
                internet.requests.withLock { $0.append((request.url.path, request.headers["Cookie"])) }
                return HTTPResponse(status: 200, body: Array("{}".utf8))
            }

            func open(_ request: HTTPRequest) async throws -> LineResponse {
                internet.requests.withLock { $0.append((request.url.path, request.headers["Cookie"])) }
                let user = request.headers["Cookie"]?.split(separator: "=").last.map(String.init) ?? "?"
                let (lines, output) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
                for line in [
                    #"{"command":"run_id","data":{"run_id":"1","listener_id":1}}"#,
                    #"{"command":"client_state","data":{"user_id":"@\#(user):x","device_id":"D"}}"#,
                    #"{"command":"sync_complete","data":{"server_timestamp":5,"clear_state":true,"rooms":{"!\#(user)":{"meta":{"room_id":"!\#(user)"}}}}}"#,
                    #"{"command":"init_complete","data":{}}"#,
                ] { output.yield(Array(line.utf8)) }
                // Stays open, like the real one, until the client lets go.
                let open = Task { try? await Task.sleep(for: .seconds(60)); output.finish() }
                output.onTermination = { _ in open.cancel() }
                return LineResponse(status: 200, lines: lines)
            }
        }
    }

    let internet = Internet()
    let secrets = MemorySecretStore()
    let locations = StorageLocations(
        root: FileManager.default.temporaryDirectory.appendingPathComponent("imuks-\(UUID())")
    )

    deinit { try? FileManager.default.removeItem(at: locations.root) }

    /// The app, as if just launched.
    private func launch() throws -> Accounts {
        try Accounts(locations: locations, secrets: secrets) { [internet] in Internet.Transport(internet: internet) }
    }

    private func login(_ accounts: Accounts, _ user: String, server: String = "gomuks.example.org") async throws -> AccountGraph {
        guard case .success(let id) = await accounts.login(server: server, username: user, password: "pw") else {
            throw CancellationError()
        }
        return try #require(try await accounts.graph(id))
    }

    private func goLive(_ graph: AccountGraph) async {
        await graph.stream.start()
        for await state in graph.connection.state.values() where state == .live { return }
    }

    private func rooms(_ graph: AccountGraph) async throws -> [String] {
        try await graph.cache.writer.read { try RoomRecord.fetchAll($0) }.map(\.roomID)
    }

    @Test func twoLoginsOnOneServerKeepEverythingApart() async throws {
        let accounts = try launch()
        let alice = try await login(accounts, "alice")
        let bob = try await login(accounts, "bob")
        #expect(alice.account.id != bob.account.id)
        await goLive(alice)
        await goLive(bob)
        #expect(try await rooms(alice) == ["!alice"])
        #expect(try await rooms(bob) == ["!bob"])
        _ = await alice.exec.read("only_alice")
        let asked = internet.requests.withLock { $0.filter { $0.path.hasSuffix("only_alice") }.map(\.cookie) }
        #expect(asked == ["gomuks_auth=alice"])
        #expect(accounts.registry.state.value.shownID == bob.account.id)
        await alice.stream.stop()
        await bob.stream.stop()
        #expect(alice.connection.state.value == .idle)
    }

    @Test func signingInAgainRefreshesTheSameAccount() async throws {
        let accounts = try launch()
        let first = try await login(accounts, "alice")
        _ = try await login(accounts, "bob")
        let again = try await login(accounts, " alice ", server: "https://gomuks.example.org/")
        #expect(again.account.id == first.account.id)
        #expect(accounts.registry.state.value.accounts.count == 2)
        #expect(accounts.registry.state.value.shownID == first.account.id)
        _ = try await login(accounts, "alice", server: "other.example.org")
        #expect(accounts.registry.state.value.accounts.count == 3)
    }

    @Test func rejectedLoginsAddNothing() async throws {
        let accounts = try launch()
        #expect(await accounts.login(server: "a.org", username: "alice", password: "wrong") == .badCredentials)
        #expect(await accounts.login(server: "http://a.org", username: "alice", password: "pw") == .insecureAddress)
        #expect(await accounts.login(server: "", username: "alice", password: "pw") == .invalidAddress)
        internet.offline.withLock { $0 = true }
        #expect(await accounts.login(server: "a.org", username: "alice", password: "pw") == .failed("offline"))
        #expect(accounts.registry.state.value == .init())
    }

    @Test func signingOutLeavesNothingBehindAndTheOthersAlone() async throws {
        let accounts = try launch()
        let alice = try await login(accounts, "alice")
        let bob = try await login(accounts, "bob")
        await goLive(alice)
        await goLive(bob)
        try await accounts.logout(bob.account.id)

        #expect(bob.connection.state.value == .idle)
        #expect(accounts.registry.state.value.shownID == alice.account.id)
        #expect(secrets.secret("\(bob.account.id).password") == nil)
        #expect(!FileManager.default.fileExists(atPath: locations.directory(for: bob.account.id).path))
        #expect(try await accounts.graph(bob.account.id) == nil)
        #expect(alice.connection.state.value == .live)
        #expect(try await rooms(alice) == ["!alice"])

        let newBob = try await login(accounts, "bob")
        #expect(newBob.account.id != bob.account.id)
        #expect(try await rooms(newBob).isEmpty)
        #expect(try await newBob.ingestor.load(reconnect: false) == ResumePoint())
        await alice.stream.stop()
    }

    /// Written offline as one account, then another is shown and the app is killed: it still goes out, as
    /// the account that wrote it.
    @Test func unsentMessagesOutliveSwitchingAndRestarting() async throws {
        var accounts = try launch()
        let alice = try await login(accounts, "alice")
        _ = try await login(accounts, "bob")
        internet.offline.withLock { $0 = true }
        try await alice.outbox.enqueue(Outbox.sendMessage, ["room_id": "!r"], in: "!r")
        await alice.outbox.stop() // as good as killed

        internet.offline.withLock { $0 = false }
        accounts = try launch()
        #expect(accounts.registry.state.value.accounts.map(\.username) == ["alice", "bob"])
        #expect(accounts.registry.state.value.shown?.username == "bob")
        try await accounts.startOutboxes()
        var sent: [String?] = []
        for _ in 0..<500 where sent.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
            sent = internet.requests.withLock { $0.filter { $0.path.hasSuffix("send_message") }.map(\.cookie) }
        }
        #expect(sent == ["gomuks_auth=alice"])
    }

    /// iOS keeps the Keychain when an app is deleted.
    @Test func aReinstallForgetsOldSecrets() async throws {
        secrets.setSecret("old", for: "someone.password")
        _ = try launch()
        #expect(secrets.secret("someone.password") == nil)
    }

    /// Before the phone's first unlock the list is there but can't be read.
    @Test func anUnreadableAccountListKeepsTheLogins() async throws {
        secrets.setSecret("mine", for: "someone.password")
        try FileManager.default.createDirectory(at: locations.accountList, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try launch() }
        #expect(secrets.secret("someone.password") == "mine")
    }

    @Test func aDamagedCacheIsRebuilt() async throws {
        let alice = try await login(try launch(), "alice")
        await alice.close()
        let file = locations.cache(for: alice.account.id)
        try Data(repeating: 7, count: 8192).write(to: file)
        let reopened = try #require(try await launch().graph(alice.account.id))
        #expect(try await rooms(reopened).isEmpty)
    }

    @Test func theStreamSurvivesAQuickAppSwitchAndClosesAfterALongOne() async throws {
        let alice = try await login(try launch(), "alice")
        await goLive(alice)
        let leaving = Task { await alice.stream.stop(after: .seconds(5)) }
        try await Task.sleep(for: .milliseconds(50))
        await alice.stream.start()
        await leaving.value
        #expect(alice.connection.state.value == .live)
        #expect(internet.requests.withLock { $0.filter { $0.path.hasSuffix("/sse") }.count } == 1)
        await alice.stream.stop(after: .milliseconds(20))
        #expect(alice.connection.state.value == .idle)
    }
}
