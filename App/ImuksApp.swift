import ImuksUI
import SwiftUI

@main
struct ImuksApp: App {
    /// "0.0.1 (42)": what a tester reads out when reporting a problem.
    private var build: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let number = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(number))"
    }

    var body: some Scene {
        WindowGroup { HomeView(build: build) }
    }
}
