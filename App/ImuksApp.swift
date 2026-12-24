import ImuksData
import ImuksModels
import ImuksUI
import Network
import SwiftUI

#if DEBUG
    import ImuksDemo
#endif

@main
struct ImuksApp: App {
    @State private var launch = Launch()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let app = launch.app {
                    RootView(app: app, build: launch.build)
                        .preferredColorScheme(launch.colorScheme)
                } else if let problem = launch.problem {
                    LaunchProblemView(problem: problem) { Task { await launch.start() } }
                }
            }
            .task { await launch.start() }
        }
        .onChange(of: phase, initial: true) { _, phase in launch.phaseChanged(to: phase) }
    }
}

/// Builds the app's model, and tells it what iOS says about the app and the network.
@MainActor @Observable
final class Launch {
    private(set) var app: AppModel?
    private(set) var problem: String?
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var isActive = false

    /// "0.0.1 (42)": what a tester reads out when reporting a problem.
    let build: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let number = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(number))"
    }()

    /// The system's, but for the dark screenshots: UI tests can't switch the simulator reliably.
    let colorScheme: ColorScheme? = {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--dark") { return .dark }
        #endif
        return nil
    }()

    func start() async {
        // Each window asks.
        guard app == nil, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            let app = AppModel(accounts: try await Self.accounts())
            self.app = app
            problem = nil
            Task { await app.run() }
            Task { await followNetwork() }
            if isActive { await app.activate() }
        } catch {
            problem = "\(error)"
        }
    }

    private static func accounts() async throws -> Accounts {
        #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--demo") { return try await DemoServer.accounts(signedIn: true) }
            if arguments.contains("--demo-login") { return try await DemoServer.accounts(signedIn: false) }
        #endif
        return try Accounts(locations: .standard(), secrets: KeychainSecretStore())
    }

    func phaseChanged(to phase: ScenePhase) {
        switch phase {
        case .active:
            guard !isActive else { return } // only a notification banner or the like went by
            isActive = true
            if let app { Task { await app.activate() } }
        case .background:
            guard isActive else { return }
            isActive = false
            guard let app else { return }
            // A moment to finish sending and close the stream before iOS suspends us.
            let time = BackgroundTime()
            Task {
                await app.deactivate()
                time.end()
            }
        default: break
        }
    }

    private func followNetwork() async {
        var isFirst = true
        for await path in NWPathMonitor() {
            // The first only says how things are.
            if !isFirst, path.status == .satisfied { await app?.networkChanged() }
            isFirst = false
        }
    }
}

/// Keeps the app running for a while after it goes to the background: until ended, or iOS says enough.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
