import Foundation
import Testing

@testable import GomuksProtocol

/// Ported from xmuks' FrameDecoderTest, over the same fixture.
struct FrameDecoderTests {
    let lines: [String]
    let frames: [GomuksFrame]

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "stream", withExtension: "jsonl", subdirectory: "Fixtures"))
        lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        frames = try lines.compactMap { try FrameDecoder.decode($0) }
    }

    private func sync(_ index: Int, in list: [GomuksFrame]? = nil) throws -> SyncComplete {
        guard case .sync(let sync) = (list ?? frames)[index].event else {
            throw MissingFieldError(type: "GomuksFrame", field: "sync at \(index)")
        }
        return sync
    }

    @Test func pingsAndBlankLinesProduceNoFrame() throws {
        #expect(try FrameDecoder.decode("null") == nil)
        #expect(try FrameDecoder.decode("") == nil)
        #expect(frames.count == lines.count { !$0.isEmpty && $0 != "null" })
    }

    @Test func connectionHandshake() throws {
        guard case .runID(let run) = frames[0].event, case .clientState(let state) = frames[1].event,
            case .syncStatus(let status) = frames[2].event
        else {
            Issue.record("Unexpected handshake")
            return
        }
        #expect(run.runID == "1789575625497552244")
        #expect(run.listenerID == 42)
        #expect(state.isLoggedIn)
        #expect(state.userID == "@alice:example.org")
        #expect(status.type == "ok")
        #expect(frames[3].event == .imageAuthToken("eyJ1c2VybmFtZSI6ImFsaWNlIn0.sig"))
    }

    @Test func initialSyncCarriesSpacesEdgesAndAccountData() throws {
        let sync = try sync(4)
        #expect(sync.clearState)
        #expect(sync.serverTimestamp == 1_790_374_225_978)
        #expect(sync.topLevelSpaces == ["!space:example.org"])
        #expect(sync.rooms["!space:example.org"]?.meta?.isSpace == true)
        let edges = try #require(sync.spaceEdges["!space:example.org"])
        #expect(edges.map(\.childID) == ["!dev:example.org", "!sub:example.org"])
        #expect(edges[1].suggested)
        #expect(sync.accountData["m.direct"]?.type == "m.direct")
    }

    @Test func roomPayloadDecodesMetaEventsReceiptsAndNotifications() throws {
        let sync = try sync(5)
        #expect(sync.topLevelSpaces == nil, "absent top_level_spaces must stay nil, not become empty")
        let room = try #require(sync.rooms["!dev:example.org"])
        let meta = try #require(room.meta)
        #expect(!meta.isSpace)
        #expect(meta.unreadNotifications == 3)
        #expect(meta.lazyLoadSummary?.heroes == ["@bob:example.org"])
        let message = try #require(room.events.first { $0.rowID == meta.previewEventRowID })
        #expect(message.effectiveType == "m.room.message")
        #expect(message.localContent?.previewText == "pushed a fix for the SSE keepalive")
        #expect(message.reactions?["mxc://example.org/partyparrot"] == 1)
        #expect(message.reactions?["👍"] == 2)
        #expect(room.state["m.room.member"]?["@bob:example.org"] == 1135)
        #expect(room.receipts["$msg"]?.first?.userID == "@bob:example.org")
        #expect(room.notifications.map(\.highlight) == [true])
        #expect(sync.leftRooms == ["!gone:example.org"])
        #expect(sync.invitedRooms.map(\.roomID) == ["!invite:example.org"])
    }

    @Test func liveEventsKeepTheirNegativeRequestIDs() throws {
        let live = Array(frames.drop { $0.event != .initComplete }.dropFirst())
        #expect(live.map(\.requestID) == [-51010, -51011, -51012, -51013, -51014])
        let room = try #require(try sync(2, in: live).rooms["!dev:example.org"])
        #expect(room.timeline.map(\.timelineRowID) == [900])
        #expect(room.dismissNotifications)
    }

    @Test func unknownCommandsAreKeptAndReorderedKeysStillDecode() throws {
        let unknown = try #require(frames.first { $0.command == "some_future_command" })
        #expect(unknown.event == .unknown(command: "some_future_command", data: ["anything": [1, 2, 3]]))
        guard case .typing(let typing) = frames.last?.event else {
            Issue.record("Last frame isn't typing")
            return
        }
        #expect(typing.roomID == "!dev:example.org")
    }

    @Test func nullsReadAsDefaultsButIdentifiersAreRequired() throws {
        let event = #"{"rowid":1,"room_id":"!a","event_id":"$a","sender":"@a","type":"t","content":null,"pending":null}"#
        #expect(try Event(json: JSONValue(parsing: event)).content.isEmpty)
        #expect(throws: MissingFieldError(type: "Event", field: "rowid")) { try Event(json: ["room_id": "!a"]) }
    }

    /// Negative timeline rows are back-paginated history, not errors.
    @Test func negativeTimelineRowsDecode() throws {
        let page = try PaginationResponse(
            json: JSONValue(
                parsing:
                    #"{"events":[{"rowid":5,"timeline_rowid":-7,"room_id":"!a","event_id":"$a","sender":"@a","type":"t"}],"has_more":true}"#
            )
        )
        #expect(page.events.map(\.timelineRowID) == [-7])
        #expect(page.hasMore)
    }

    /// A big account's full sync is ~1.9 MB in all; decoding that much must not be noticeable.
    @Test func decodesALargeSyncQuickly() throws {
        let line = lines[5]
        let copies = 2_000_000 / line.utf8.count
        let elapsed = try ContinuousClock().measure {
            for _ in 0..<copies { _ = try FrameDecoder.decode(line) }
        }
        print("Decoded 2 MB of sync in \(elapsed)")
        #expect(elapsed < .seconds(10), "Generous: this is a debug build on a shared machine")
    }
}
