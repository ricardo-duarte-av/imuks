import Foundation
import Testing

@testable import GomuksProtocol

/// Opt-in: decodes a stream captured from a real gomuks, to catch payloads the fixture doesn't have.
/// Prints counts only: a capture holds real people's rooms.
///
///     IMUKS_STREAM_FILE=/path/to/stream.jsonl scripts/test-core.sh --filter CapturedStreamTests
struct CapturedStreamTests {
    static let path = ProcessInfo.processInfo.environment["IMUKS_STREAM_FILE"]

    @Test(.enabled(if: path != nil)) func decodesEveryLine() throws {
        let text = try String(contentsOfFile: #require(Self.path), encoding: .utf8)
        var rooms = 0
        var events = 0
        var unknown: Set<String> = []
        for line in text.split(separator: "\n") {
            guard let frame = try FrameDecoder.decode(String(line)) else { continue }
            switch frame.event {
            case .sync(let sync):
                rooms += sync.rooms.count
                events += sync.rooms.values.reduce(0) { $0 + $1.events.count }
            case .unknown(let command, _): unknown.insert(command)
            default: break
            }
        }
        print("Captured stream: \(rooms) rooms, \(events) events, unknown commands: \(unknown.sorted())")
        #expect(rooms > 0)
    }
}
