import Foundation
import Testing

@testable import GomuksNetwork

struct CredentialsTests {
    @Test(arguments: [
        ("gomuks.example.org", "https://gomuks.example.org"),
        ("  https://Gomuks.example.org// ", "https://gomuks.example.org"),
        ("http://10.0.0.2:29325", "http://10.0.0.2:29325"),
        ("example.org/chat/", "https://example.org/chat"),
        ("https://u:p@example.org/?a=1#x", "https://example.org"),
    ])
    func parsesServers(input: String, expected: String) {
        let parsed = URL.gomuksServer(input)?.absoluteString
        #expect(parsed == expected || parsed == expected + "/")
    }

    @Test(arguments: ["", "   ", "ftp://example.org", "https://", "a b"])
    func rejectsNonsense(input: String) { #expect(URL.gomuksServer(input) == nil) }

    @Test func endpointsKeepThePrefixAndEscape() {
        let server = URL(string: "https://example.org/chat")!
        let url = server.gomuks("media", "a/b", "x", query: [("q", "1+1 &é")])
        #expect(url.absoluteString == "https://example.org/chat/_gomuks/media/a%2Fb/x?q=1%2B1%20%26%C3%A9")
    }

    @Test func passwordStaysOutOfDescriptions() {
        let credentials = Credentials(server: URL(string: "https://a.org")!, username: "u", password: "hunter2")
        #expect(!"\(credentials) \(String(reflecting: credentials))".contains("hunter2"))
    }
}
