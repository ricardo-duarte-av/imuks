import Foundation
import GomuksProtocol
import Testing

@testable import GomuksNetwork

struct GomuksClientTests {
    private func exec(_ transport: ScriptedTransport, _ session: MemorySession = MemorySession()) -> ExecClient {
        ExecClient(
            client: GomuksClient(transport: transport, store: session),
            clock: { 1000 },
            retryDelays: [.milliseconds(1), .milliseconds(1), .milliseconds(1)]
        )
    }

    @Test func writesRetryUnderTheSameTransactionID() async {
        let transport = ScriptedTransport([.response(503), .response(200, #"{"event_id":"$x"}"#)])
        let result = await exec(transport).write("send_message", ["room_id": "!r"])
        #expect(result == .ok(["event_id": "$x"]))
        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].url.path == "/_gomuks/exec/send_message")
        #expect(requests[0].query("txn_id")?.hasPrefix("imuks-") == true)
        #expect(requests[0].query("txn_id") == requests[1].query("txn_id"))
        #expect(requests[1].query("start_ts") == "1000")
        #expect(requests[1].body == Array(#"{"room_id":"!r"}"#.utf8))
    }

    @Test func readsCarryNoEnvelope() async {
        let transport = ScriptedTransport([.response(200, "{}")])
        _ = await exec(transport).read("get_room_state")
        #expect(transport.requests[0].query("txn_id") == nil)
    }

    @Test func commandErrorsAreDecodedNotRetried() async {
        let transport = ScriptedTransport([.response(418, #"{"errcode":"M_FORBIDDEN","error":"nope"}"#)])
        let result = await exec(transport).write("redact_event")
        #expect(result == .commandError(status: 418, errcode: "M_FORBIDDEN", message: "nope"))
        #expect(transport.requests.count == 1)
    }

    @Test func anExpiredTokenIsRefreshedOnceAndTheRequestRepeated() async {
        let transport = ScriptedTransport([.response(401), .response(200, "{}")])
        let session = MemorySession()
        #expect(await exec(transport, session).read("get_event") == .ok([:]))
        #expect(transport.requests.map { $0.headers["Cookie"] } == ["gomuks_auth=tok", "gomuks_auth=fresh"])
        #expect(await session.token() == "fresh")
    }

    @Test func requestsFailingTogetherShareOneLogin() async {
        let transport = ScriptedTransport([.response(200, "{}")])
        let exec = exec(transport, MemorySession(token: nil))
        await withTaskGroup { group in
            for _ in 0..<10 { group.addTask { _ = await exec.read("get_event") } }
        }
        #expect(transport.logins.withLock(\.self) == 1)
        #expect(transport.requests.count == 10)
    }

    /// Being unable to ask for a token must not look like a wrong password.
    @Test func aLoginThatCannotBeMadeIsANetworkErrorNotARejection() async {
        for login in [
            ScriptedTransport.Answer.failure(TransportError("offline", neverReachedServer: false)), .response(502, "bad"),
        ] {
            let transport = ScriptedTransport([.response(401)], login: login)
            guard case .networkError(let error) = await exec(transport).once("send_message", [:], nil) else {
                Issue.record("Expected a network error")
                continue
            }
            #expect(error.neverReachedServer, "the command itself never ran")
        }
        let rejected = ScriptedTransport([.response(401)], login: .response(401))
        guard case .commandError(401, _, _) = await exec(rejected).read("get_event") else {
            Issue.record("Expected a rejection")
            return
        }
    }

    @Test func passwordsNeverGoOverPlainHTTP() async {
        let transport = ScriptedTransport([.response(200)])
        let credentials = Credentials(server: URL(string: "http://a.org")!, username: "u", password: "p")
        #expect(await GomuksClient.login(credentials, over: transport) == .insecureTransport)
        #expect(transport.logins.withLock(\.self) == 0)
    }

    /// Two logins on one server: each client only ever uses its own.
    @Test func accountsOnTheSameServerStayApart() async {
        let transport = ScriptedTransport([.response(200, "{}")])
        _ = await exec(transport, MemorySession(token: "alice")).read("a")
        _ = await exec(transport, MemorySession(token: "bob")).read("b")
        #expect(transport.requests.map { $0.headers["Cookie"] } == ["gomuks_auth=alice", "gomuks_auth=bob"])
    }
}
