import Foundation
import GRDB
import GomuksNetwork
import GomuksProtocol
import ImuksDatabase
import Synchronization
import Testing

@testable import ImuksData

/// Ported from xmuks. The cache must never show what no longer exists: one test per way it could.
struct SyncIngestorTests {
    final class Clock: Sendable {
        let now = Mutex<Int64>(1_790_000_000_000)
        func advance(_ ms: Int64) { now.withLock { $0 += ms } }
        var value: Int64 { now.withLock(\.self) }
    }

    let clock = Clock()
    let database: CacheDatabase
    let ingestor: SyncIngestor

    init() throws {
        database = try CacheDatabase()
        ingestor = SyncIngestor(database: database, clock: { [clock] in clock.value })
    }

    // MARK: Builders

    /// Frames are built from JSON, so these tests cover the wire format too.
    private func sync(_ data: JSONValue, requestID: Int64 = 0) throws -> GomuksFrame {
        var object = data.object ?? [:]
        object["server_timestamp"] = object["server_timestamp"] ?? .int(clock.value)
        return GomuksFrame(command: "sync_complete", requestID: requestID, event: .sync(try SyncComplete(json: .object(object))))
    }

    private let done = GomuksFrame(command: "init_complete", requestID: 0, event: .initComplete)

    private func room(_ id: String, _ meta: JSONObject = [:], _ rest: JSONObject = [:]) -> JSONValue {
        var room = rest
        room["meta"] = .object(meta.merging(["room_id": .string(id)]) { $1 })
        return .object(room)
    }

    private func event(_ room: String, _ rowID: Int64, _ extra: JSONObject = [:]) -> JSONValue {
        .object(
            [
                "rowid": .int(rowID), "room_id": .string(room), "event_id": .string("$e\(rowID)"), "sender": "@b:x",
                "type": "m.room.message",
            ].merging(extra) { $1 }
        )
    }

    private func initialSync(_ rooms: JSONObject) async throws {
        try await ingestor.apply(sync(["clear_state": true, "rooms": .object(rooms)]))
        try await ingestor.apply(done)
    }

    private func state(_ user: String, _ device: String, name: String = "") throws -> GomuksFrame {
        let json: JSONValue = [
            "is_logged_in": true, "user_id": .string(user), "device_id": .string(device), "displayname": .string(name),
        ]
        return GomuksFrame(command: "client_state", requestID: 0, event: .clientState(try ClientState(json: json)))
    }

    private func count(_ table: String) async throws -> Int {
        try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
    }

    private func row(_ id: String) async throws -> RoomRecord? {
        try await database.writer.read { try RoomRecord.fetchOne($0, key: id) }
    }

    private func eventRowIDs() async throws -> [Int64] {
        try await database.writer.read { try Int64.fetchAll($0, sql: "SELECT rowID FROM events ORDER BY rowID") }
    }

    private func meta() async throws -> SyncMetaRecord? {
        try await database.writer.read { try SyncMetaRecord.fetchOne($0, key: 0) }
    }

    // MARK: Tests

    @Test func metadataIsReplacedNotMerged() async throws {
        try await initialSync(["!a:x": room("!a:x", ["name": "Old", "avatar": "mxc://x/old"])])
        try await ingestor.apply(sync(["catchup": true, "rooms": ["!a:x": room("!a:x")]]))
        let row = try #require(try await row("!a:x"))
        #expect(row.name == nil)
        #expect(row.avatar == nil)
    }

    @Test func aRoomLeftWhileOfflineIsGoneWithEverythingAttachedToIt() async throws {
        try await initialSync([
            "!space:x": room("!space:x", ["creation_content": ["type": "m.space"]]),
            "!a:x": room(
                "!a:x", ["preview_event_rowid": 1],
                [
                    "events": [event("!a:x", 1)], "state": ["m.room.member": ["@b:x": 1]],
                    "account_data": ["m.tag": ["type": "m.tag"]],
                ]
            ),
        ])
        try await ingestor.apply(
            sync(["space_edges": ["!space:x": [["child_id": "!a:x"]]], "top_level_spaces": ["!space:x"]])
        )
        #expect(try await row("!space:x")?.isSpace == true)
        #expect(try await count("space_edges") == 1)
        try await ingestor.apply(sync(["catchup": true, "left_rooms": ["!a:x", "!space:x"]]))
        for table in ["rooms", "events", "room_state", "account_data", "space_edges", "top_level_spaces"] {
            #expect(try await count(table) == 0, "\(table)")
        }
    }

    @Test func aSpacesChildListIsReplacedWhole() async throws {
        try await ingestor.apply(sync(["space_edges": ["!s:x": [["child_id": "!a:x"], ["child_id": "!b:x"]]]]))
        try await ingestor.apply(sync(["space_edges": ["!s:x": [["child_id": "!b:x", "order": "1"]]]]))
        let edges = try await database.writer.read { try SpaceEdgeRecord.fetchAll($0) }
        #expect(edges.map(\.childID) == ["!b:x"])
        #expect(edges.first?.order == "1")
    }

    @Test func anInterruptedFullSyncIsRedoneInFullThenSweeps() async throws {
        try await initialSync(["!a:x": room("!a:x"), "!gone:x": room("!gone:x")])
        #expect(try await ingestor.load(reconnect: true).lastServerTs == clock.value)

        clock.advance(1)
        let partial = try sync(["clear_state": true, "rooms": ["!a:x": room("!a:x")]])
        try await ingestor.apply(partial) // ...connection drops here
        #expect(try await ingestor.load(reconnect: true) == ResumePoint(), "no catch-up from half a snapshot")
        #expect(try await row("!gone:x") != nil, "still shown until the snapshot is complete")

        try await ingestor.apply(partial)
        try await ingestor.apply(done)
        #expect(try await row("!gone:x") == nil)
        #expect(try await row("!a:x") != nil)
        #expect(try await ingestor.load(reconnect: true).lastServerTs == clock.value)
    }

    @Test func onlyPreviewsAndMemberEventsAreKept() async throws {
        let member = event("!a:x", 50, ["type": "m.room.member", "state_key": "@b:x"])
        try await initialSync([
            "!a:x": room(
                "!a:x", ["preview_event_rowid": 2],
                [
                    "events": [event("!a:x", 1), event("!a:x", 2), member],
                    "state": ["m.room.member": ["@b:x": 50], "m.room.topic": ["": 1]],
                ]
            )
        ])
        #expect(try await eventRowIDs() == [2, 50])

        // A new preview arrives: the old one is no longer referenced and goes.
        let next = room("!a:x", ["preview_event_rowid": 3], ["events": [event("!a:x", 3)]])
        try await ingestor.apply(sync(["rooms": ["!a:x": next]]))
        #expect(try await eventRowIDs() == [3, 50])
    }

    @Test func anEditedPreviewIsUpdatedEvenWithoutMetadata() async throws {
        try await initialSync(["!a:x": room("!a:x", ["preview_event_rowid": 2], ["events": [event("!a:x", 2)]])])
        let redacted = event("!a:x", 2, ["redacted_by": "$r"])
        try await ingestor.apply(sync(["rooms": ["!a:x": ["events": [redacted, event("!a:x", 9)]]]]))
        let events = try await database.writer.read { try EventRecord.fetchAll($0) }
        #expect(events.map(\.rowID) == [2])
        #expect(events.first?.redactedBy == "$r")
    }

    @Test func aLateDecryptionBecomesThePreview() async throws {
        try await initialSync(["!a:x": room("!a:x", ["preview_event_rowid": 2, "sorting_timestamp": 50], ["events": [event("!a:x", 2)]])])
        let decrypted = event(
            "!a:x", 7,
            [
                "type": "m.room.encrypted", "decrypted_type": "m.room.message", "decrypted": ["body": "late"],
                "local_content": ["preview_text": "late"],
            ]
        )
        let data: JSONValue = [
            "room_id": "!a:x", "preview_event_rowid": 7, "sorting_timestamp": 40, "events": [decrypted],
        ]
        try await ingestor.apply(
            GomuksFrame(command: "events_decrypted", requestID: -1, event: .eventsDecrypted(try EventsDecrypted(json: data)))
        )
        let stored = try await database.writer.read { try EventRecord.fetchAll($0) }
        #expect(stored.map(\.rowID) == [7])
        #expect(stored.first?.type == "m.room.message")
        #expect(stored.first?.previewText == "late")
        #expect(try await row("!a:x")?.sortingTs == 50, "never moves a room back")
    }

    @Test func globalAccountDataAndInvitesMissingFromAFullSyncAreSwept() async throws {
        try await ingestor.apply(
            sync([
                "clear_state": true, "account_data": ["m.direct": ["type": "m.direct"], "old": ["type": "old"]],
                "invited_rooms": [["room_id": "!inv:x"]],
            ])
        )
        try await ingestor.apply(done)
        #expect(try await count("invited_rooms") == 1)
        try await ingestor.apply(sync(["clear_state": true, "account_data": ["m.direct": ["type": "m.direct"]]]))
        try await ingestor.apply(done)
        #expect(try await count("invited_rooms") == 0)
        #expect(try await database.writer.read { try AccountDataRecord.fetchAll($0) }.map(\.type) == ["m.direct"])
    }

    @Test func invitesShowTheirRoomAndGoWhenJoined() async throws {
        let member: JSONValue = [
            "type": "m.room.member", "sender": "@carol:x", "content": ["membership": "invite", "is_direct": true],
        ]
        let name: JSONValue = ["type": "m.room.name", "content": ["name": "Party"]]
        try await ingestor.apply(sync(["invited_rooms": [["room_id": "!a:x", "invite_state": [name, member]]]]))
        let invite = try #require(try await database.writer.read { try InvitedRoomRecord.fetchOne($0, key: "!a:x") })
        #expect(invite.name == "Party")
        #expect(invite.inviter == "@carol:x")
        #expect(invite.isDirect)
        try await ingestor.apply(sync(["rooms": ["!a:x": room("!a:x")]]))
        #expect(try await count("invited_rooms") == 0)
    }

    @Test func aDifferentUserBehindTheSameBackendWipesEverything() async throws {
        try await ingestor.apply(state("@alice:x", "D1"))
        try await initialSync(["!a:x": room("!a:x")])
        try await ingestor.save(ResumePoint(runID: "run", lastRequestID: -9, listenerID: 3, lastServerTs: clock.value))
        await #expect(throws: ResyncRequired.self) { try await ingestor.apply(state("@bob:x", "D2")) }
        #expect(try await count("rooms") == 0)
        #expect(try await ingestor.load(reconnect: true) == ResumePoint())
        try await ingestor.apply(state("@bob:x", "D2")) // the reconnect that follows is fine
    }

    @Test func theResumePointCarriesTheStreamPositionAndAStaleFullSyncForcesANewOne() async throws {
        try await initialSync(["!a:x": room("!a:x")])
        try await ingestor.save(ResumePoint(runID: "run", lastRequestID: -10, listenerID: 3, lastServerTs: 0))
        clock.advance(10)
        try await ingestor.apply(sync([:]))
        #expect(
            try await ingestor.load(reconnect: true)
                == ResumePoint(runID: "run", lastRequestID: -10, listenerID: 3, lastServerTs: clock.value)
        )
        #expect(
            try await ingestor.load(reconnect: false)
                == ResumePoint(runID: "run", listenerID: 3, lastServerTs: clock.value),
            "the first connection of a session catches up, never resumes"
        )
        let full = ResumePoint(runID: "run", listenerID: 3)
        clock.advance(25 * 60 * 60 * 1000)
        #expect(try await ingestor.load(reconnect: true) == full, "a day-old snapshot is refreshed in full")
        clock.advance(-25 * 60 * 60 * 1000)
        #expect(try await ingestor.load(reconnect: true) != full)
        try await ingestor.requestFullResync()
        #expect(try await ingestor.load(reconnect: true) == full)
    }

    @Test func ownProfileComesFromClientStateAndIsRefreshed() async throws {
        try await ingestor.apply(state("@me:x", "D", name: "Me"))
        #expect(try await meta()?.displayName == "Me")
        try await ingestor.updateOwnProfile(userID: "@me:x", displayName: "New me", avatar: " ")
        try await ingestor.updateOwnProfile(userID: "@other:x", displayName: "Nope", avatar: nil)
        #expect(try await meta()?.displayName == "New me")
        #expect(try await meta()?.avatar == nil)
    }

    @Test func clearingAccountDataEmptiesTheCache() async throws {
        try await initialSync(["!a:x": room("!a:x")])
        try await ingestor.clearAccountData()
        #expect(try await count("rooms") == 0)
        #expect(try await ingestor.load(reconnect: true) == ResumePoint())
    }

    @Test func theFileSurvivesReopeningButNotASchemaChange() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).db")
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        }
        try await CacheDatabase(at: file).writer.write { try RoomRecord(roomID: "!a:x", generation: 1).insert($0) }
        let reopened = try CacheDatabase(at: file)
        #expect(try await reopened.writer.read { try RoomRecord.fetchCount($0) } == 1)
        try await reopened.writer.write { try $0.execute(sql: "PRAGMA user_version = 999") }
        let rebuilt = try CacheDatabase(at: file)
        #expect(try await rebuilt.writer.read { try RoomRecord.fetchCount($0) } == 0)
    }
}
