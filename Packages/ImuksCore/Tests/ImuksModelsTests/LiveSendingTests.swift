import Foundation
import ImuksData
import Testing

@testable import ImuksModels

/// Against a real gomuks: only when asked for, with its address and login in the environment. Sends in rooms whose
/// name starts with `TEST`, nowhere else, and deletes what it sent.
@MainActor
struct LiveSendingTests {
    private nonisolated static let environment = ProcessInfo.processInfo.environment

    private struct NotInTime: Error { let what: String }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NotInTime(what: what)
    }

    @Test(.enabled(if: environment["IMUKS_LIVE_SERVER"] != nil), arguments: [false, true])
    func everythingWeSendArrives(encrypted: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("imuks-live-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let accounts = try Accounts(locations: StorageLocations(root: root), secrets: MemorySecretStore())
        let app = AppModel(accounts: accounts)
        let running = Task { await app.run() }
        defer { running.cancel() }
        await app.activate()
        let result = await accounts.login(
            server: Self.environment["IMUKS_LIVE_SERVER"] ?? "", username: Self.environment["IMUKS_LIVE_USER"] ?? "",
            password: Self.environment["IMUKS_LIVE_PASS"] ?? ""
        )
        guard case .success = result else { throw NotInTime(what: "login") }
        try await eventually("rooms") { app.account?.status == .live && app.account?.rooms.isComplete == true }
        let account = try #require(app.account)
        let found = account.rooms.rooms.first {
            $0.name.hasPrefix("TEST") && $0.isEncrypted == encrypted && !$0.isReplaced
        }
        guard let found else { return print("live: no TEST room with encryption \(encrypted)") }

        let room = RoomModel(roomID: found.id, account: account)
        let following = Task { await room.run() }
        defer { following.cancel() }
        try await eventually("timeline") { room.phase == .ready }
        #expect(room.canPost)
        let mark = String(UUID().uuidString.prefix(8))
        func mine(_ text: String) -> MessageItem? {
            room.rows.lazy.compactMap(\.message).first { $0.isMine && $0.content.text?.body.contains(text) == true }
        }

        room.composer.text = "imuks test \(mark) **one**"
        room.send()
        try await eventually("text") { mine("\(mark) one")?.sendState == .sent || mine("\(mark) **one**")?.sendState == .sent }
        let first = try #require(room.rows.lazy.compactMap(\.message).first { $0.isMine })
        #expect(first.isAtServer)
        #expect(first.content.text?.html?.contains("<strong>one</strong>") == true)

        room.reply(to: first)
        room.composer.text = "imuks reply \(mark)"
        room.send()
        try await eventually("reply") { mine("reply \(mark)")?.sendState == .sent }
        #expect(mine("reply \(mark)")?.reply?.eventID == first.eventID)

        room.edit(first)
        #expect(room.composer.text == "imuks test \(mark) **one**")
        room.composer.text = "imuks edited \(mark)"
        room.send()
        try await eventually("edit") { mine("edited \(mark)")?.sendState == .sent }
        #expect(mine("edited \(mark)")?.eventID == first.eventID)

        func thumb() -> Reaction? { room.message(first.eventID)?.reactions.first { $0.key == "👍" } }
        room.toggle("👍", on: first)
        try await eventually("reaction") { thumb()?.myEventID?.hasPrefix("$") == true }
        #expect(thumb()?.count == 1)
        room.toggle("👍", on: try #require(room.message(first.eventID)))
        try await eventually("reaction gone") { thumb() == nil }

        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let data = try #require(Data(base64Encoded: png))
        room.composer.add(Photo(data: data, mimeType: "image/png", name: "imuks.png", width: 1, height: 1))
        room.composer.text = "imuks photo \(mark)"
        room.send()
        try await eventually("photo") { mine("photo \(mark)")?.sendState == .sent }
        let media = try #require(mine("photo \(mark)")?.content.media)
        #expect(media.isEncrypted == encrypted)
        #expect(media.name == "imuks.png")
        #expect(media.width == 1)

        for text in ["edited \(mark)", "reply \(mark)", "photo \(mark)"] { room.delete(try #require(mine(text))) }
        try await eventually("deleted") { mine(mark) == nil }
        for _ in 0..<200 where await accounts.isSending() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await !accounts.isSending())
        print("live: all sent, encryption \(encrypted)")
        await app.deactivate(linger: .zero)
    }
}
