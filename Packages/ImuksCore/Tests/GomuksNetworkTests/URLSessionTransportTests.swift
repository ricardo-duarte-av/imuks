import Foundation
import Testing

@testable import GomuksNetwork

/// Real URLSession against a real socket.
@Suite(.serialized) struct URLSessionTransportTests {
    private static let head = "HTTP/1.1 200 OK\r\nContent-Type: application/jsonl\r\nConnection: close\r\n"

    private func lines(_ server: TestServer, encoding: String = "identity") async throws -> LineResponse {
        try await URLSessionTransport().open(
            HTTPRequest(url: server.url, headers: ["Accept-Encoding": encoding, "Cookie": "gomuks_auth=tok"])
        )
    }

    /// Server and client each wait for the other: a transport that holds data back fails this.
    @Test func linesArriveWhileTheResponseIsStillOpen() async throws {
        let seen = DispatchSemaphore(value: 0)
        let server = try TestServer { connection in
            connection.write(Self.head + "\r\n" + runLine + "\n")
            guard seen.wait(timeout: .now() + 10) == .success else { return }
            connection.write("null\n" + initLine + "\n")
        }
        let received = try await within(.seconds(15)) {
            var received: [String] = []
            for try await line in try await lines(server).lines {
                received.append(String(decoding: line, as: UTF8.self))
                seen.signal()
            }
            return received
        }
        #expect(received == [runLine, "null", initLine])
        let request = try #require(server.requests.first).lowercased()
        #expect(request.contains("accept-encoding: identity"), "URLSession must not ask for compression itself")
        #expect(request.contains("cookie: gomuks_auth=tok"))
    }

    /// Leaving the foreground must close the stream at once, not at the next keepalive.
    @Test func droppingTheLinesClosesTheConnection() async throws {
        let (closed, output) = AsyncStream<Bool>.makeStream()
        let server = try TestServer { connection in
            connection.write(Self.head + "\r\n" + runLine + "\n")
            output.yield(connection.waitForClose(seconds: 5))
        }
        let reading = Task { for try await _ in try await lines(server).lines {} }
        try await Task.sleep(for: .milliseconds(300))
        reading.cancel()
        #expect(try await within(.seconds(8)) { for await value in closed { return value }; return false })
    }

    @Test func bodiesAndStatusesComeBackWhole() async throws {
        let body = String(repeating: "x", count: 300_000)
        let server = try TestServer {
            $0.write("HTTP/1.1 418 Teapot\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body)
        }
        let response = try await URLSessionTransport().send(HTTPRequest(url: server.url))
        #expect(response.status == 418)
        #expect(response.body.count == 300_000)
    }

    @Test func cookiesFromTheServerAreNotKept() async throws {
        let server = try TestServer {
            $0.write("HTTP/1.1 200 OK\r\nSet-Cookie: gomuks_auth=other\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        }
        let transport = URLSessionTransport()
        for _ in 0..<2 { _ = try await transport.send(HTTPRequest(url: server.url)) }
        #expect(server.requests.count == 2)
        #expect(!server.requests[1].lowercased().contains("cookie"))
    }

    @Test func refusedConnectionsNeverReachedTheServerButDroppedOnesMightHave() async throws {
        let refused = await #expect(throws: TransportError.self) {
            _ = try await URLSessionTransport().send(HTTPRequest(url: URL(string: "http://127.0.0.1:1")!))
        }
        #expect(refused?.neverReachedServer == true)
        let server = try TestServer { _ in } // reads the request, then hangs up
        let dropped = await #expect(throws: TransportError.self) {
            _ = try await URLSessionTransport().send(HTTPRequest(method: "POST", url: server.url, body: [1]))
        }
        #expect(dropped?.neverReachedServer == false)
    }

    #if canImport(Darwin)
        /// Not a requirement but a measurement (milestone M1, step 6): what URLSession does with a compressed
        /// stream that's flushed but never ends. The result goes in the log.
        @Test(arguments: [
            ("raw deflate", "deflate", "qlZKzs/NTcxLUbJSKirNi89MUdJRKkotLE0tLgFxrAx0lFISSxKVrKph8lZKhkbGQFU5mcUlqXmpRWAxE6PaWi4AAAAA//8=", "yyvNyeGqRjIxMy+zJB7ILchJLUnFaTBQJwA="),
            ("zlib deflate", "deflate", "eJyqVkrOz81NzEtRslIqKs2Lz0xR0lEqSi0sTS0uAXGsDHSUUhJLEpWsqmHyVkqGRsZAVTmZxSWpealFYDETo9paLgAAAAD//w==", "yyvNyeGqRjIxMy+zJB7ILchJLUnFaTBQJwDvyS0K"),
            ("zstd", "zstd", "KLUv/QRoaAIAeyJjb21tYW5kIjoicnVuX2lkIiwicmVxdWVzdF9pZCI6MCwiZGF0YSI6eyJydW5faWQiOiIxMjMiLCJsaXN0ZW5lcl9pZCI6NDJ9fQo=", "/QAAVAFudWxsCmluaXRfY29tcGxldGV9fQoCEAbc8itOC0Ovoe8="),
        ])
        func probeCompressedStreaming(name: String, encoding: String, first: String, rest: String) async throws {
            let server = try TestServer { connection in
                connection.write(Self.head + "Content-Encoding: \(encoding)\r\n\r\n")
                connection.write(Array(Data(base64Encoded: first)!))
                Thread.sleep(forTimeInterval: 2)
                connection.write(Array(Data(base64Encoded: rest)!))
            }
            let start = ContinuousClock.now
            var report: [String] = []
            do {
                for try await line in try await lines(server, encoding: encoding).lines {
                    let text = String(decoding: line, as: UTF8.self)
                    let decoded = [runLine, initLine, "null"].contains(text)
                    report.append("\(decoded ? "decoded" : "garbled") after \(ContinuousClock.now - start)")
                }
            } catch { report.append("failed: \(error)") }
            print("PROBE \(name): \(report)")
        }
    #endif
}
