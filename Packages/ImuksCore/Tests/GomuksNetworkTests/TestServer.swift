import Foundation
import Synchronization

#if canImport(Glibc)
    import Glibc
    private let streamSocket = Int32(SOCK_STREAM.rawValue)
#else
    import Darwin
    private let streamSocket = SOCK_STREAM
#endif

/// A tiny HTTP server on localhost, for what a fake can't show: how URLSession really behaves. Each
/// connection gets a thread and the handler writes the raw response itself, whenever it likes.
final class TestServer: Sendable {
    struct Connection: Sendable {
        let descriptor: Int32

        func write(_ text: String) { write(Array(text.utf8)) }

        func write(_ bytes: [UInt8]) {
            var sent = 0
            while sent < bytes.count {
                let count = bytes[sent...].withUnsafeBytes { send(descriptor, $0.baseAddress, $0.count, TestServer.noSignal) }
                guard count > 0 else { return }
                sent += count
            }
        }

        /// Blocks until the client closes its end. False if it hasn't within `seconds`.
        func waitForClose(seconds: Int) -> Bool {
            var limit = timeval(tv_sec: .init(seconds), tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            var byte: UInt8 = 0
            let count = recv(descriptor, &byte, 1, 0)
            return count == 0 || (count < 0 && errno == ECONNRESET)
        }
    }

    #if canImport(Glibc)
        fileprivate static let noSignal = Int32(MSG_NOSIGNAL)
    #else
        fileprivate static let noSignal: Int32 = 0
    #endif

    private final class Heads: Sendable { let list = Mutex<[String]>([]) }

    let url: URL
    private let listener: Int32
    private let heads = Heads()

    /// Request heads (request line and headers) received so far.
    var requests: [String] { heads.list.withLock(\.self) }

    init(_ handler: @escaping @Sendable (Connection) -> Void) throws {
        let listener = socket(AF_INET, streamSocket, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard listener >= 0, ready else { throw POSIXError(.EADDRNOTAVAIL) }
        self.listener = listener
        url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))")!
        Thread.detachNewThread { [heads] in
            while true {
                let descriptor = accept(listener, nil, nil)
                guard descriptor >= 0 else { return }
                #if canImport(Darwin)
                    var on: Int32 = 1
                    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                #endif
                Thread.detachNewThread {
                    var head: [UInt8] = []
                    var byte: UInt8 = 0
                    while !head.suffix(4).elementsEqual([13, 10, 13, 10]), recv(descriptor, &byte, 1, 0) == 1 {
                        head.append(byte)
                    }
                    heads.list.withLock { $0.append(String(decoding: head, as: UTF8.self)) }
                    handler(Connection(descriptor: descriptor))
                    close(descriptor)
                }
            }
        }
    }

    deinit {
        shutdown(listener, Int32(2))
        close(listener)
    }
}
