import Foundation
import GomuksNetwork
import ImuksData
import ImuksDemo
import Testing

@testable import ImuksModels

/// The app without its screens, against the demo server.
@MainActor
struct AppModelTests {
    private func eventually(_ condition: () async -> Bool, at location: SourceLocation = #_sourceLocation) async {
        for _ in 0..<500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Didn't happen within 5 s", sourceLocation: location)
    }

    private func launch(signedIn: Bool) async throws -> (AppModel, Task<Void, Never>) {
        let app = AppModel(accounts: try await DemoServer.accounts(signedIn: signedIn))
        let running = Task { await app.run() }
        await app.activate()
        await eventually { app.isReady }
        return (app, running)
    }

    @Test func loggingInShowsTheRoomsAndSigningOutTheLogin() async throws {
        let (app, running) = try await launch(signedIn: false)
        defer { running.cancel() }
        #expect(app.account == nil)
        #expect(!app.login.canSubmit)

        app.login.server = "gomuks.example.org"
        app.login.username = "robin"
        app.login.password = "wrong"
        await app.login.submit()
        #expect(app.login.problem == .badCredentials)
        #expect(!app.login.isBusy)
        app.login.server = "http://gomuks.example.org"
        app.login.password = DemoServer.password
        await app.login.submit()
        #expect(app.login.problem == .insecureAddress)
        app.login.server = "gomuks.example.org"
        await app.login.submit()
        #expect(app.login.problem == nil)
        #expect(app.login.password.isEmpty)

        await eventually { app.account?.status == .live && app.account?.rooms.isComplete == true }
        let account = try #require(app.account)
        #expect(account.rooms.rooms.first?.name == "Community Garden")
        #expect(account.rooms.directMessages.count == 3)
        #expect(account.rooms.spaces.map(\.name) == ["Neighbourhood", "Hobbies"])
        #expect(account.rooms.profile?.name == "Robin")
        #expect(account.search(" book ").map(\.name) == ["Book Club"])
        #expect(account.search("").count == account.rooms.rooms.count)

        try await account.signOut()
        await eventually { app.account == nil }
        #expect(account.graph.connection.state.value == .idle)
    }

    @Test func theStreamClosesInTheBackgroundAndComesBack() async throws {
        let (app, running) = try await launch(signedIn: true)
        defer { running.cancel() }
        await eventually { app.account?.status == .live }
        let account = try #require(app.account)
        await app.deactivate(linger: .zero)
        #expect(account.graph.connection.state.value == .idle)
        await app.activate()
        await eventually { account.graph.connection.state.value == .live }
    }

    @Test func refreshingFetchesEverythingAgain() async throws {
        let (app, running) = try await launch(signedIn: true)
        defer { running.cancel() }
        await eventually { app.account?.rooms.isComplete == true }
        let account = try #require(app.account)
        await account.refresh()
        #expect(account.graph.connection.state.value == .live)
        #expect(!account.rooms.rooms.isEmpty)
    }
}
