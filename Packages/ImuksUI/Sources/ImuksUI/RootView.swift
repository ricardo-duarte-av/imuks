import ImuksModels
import SwiftUI

public struct RootView: View {
    private let app: AppModel
    private let build: String

    public init(app: AppModel, build: String) {
        self.app = app
        self.build = build
    }

    public var body: some View {
        if let account = app.account {
            HomeView(account: account, login: app.login, build: build)
                .environment(\.media, account.graph.media)
                .id(account.id) // nothing on screen carries over to another account
        } else if app.isReady {
            LoginView(login: app.login, build: build)
        }
    }
}

/// The app's own files couldn't be opened.
public struct LaunchProblemView: View {
    private let problem: String
    private let retry: () -> Void

    public init(problem: String, retry: @escaping () -> Void) {
        self.problem = problem
        self.retry = retry
    }

    public var body: some View {
        ContentUnavailableView {
            Label { Text("Couldn't open your accounts", bundle: .module) } icon: { Image(systemName: "lock.trianglebadge.exclamationmark") }
        } description: {
            Text(verbatim: problem)
        } actions: {
            Button(action: retry) { Text("Try again", bundle: .module) }
        }
    }
}
