import Foundation

/// Where everything on disk lives. The only place that knows: when there's a notification extension, this is
/// what moves to an App Group.
public struct StorageLocations: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public static func standard() throws -> StorageLocations {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return StorageLocations(root: support.appendingPathComponent("imuks", isDirectory: true))
    }

    var accountList: URL { root.appendingPathComponent("accounts.json") }

    func directory(for accountID: String) -> URL {
        root.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(accountID, isDirectory: true)
    }

    func cache(for accountID: String) -> URL { directory(for: accountID).appendingPathComponent("cache.db") }
    func outbox(for accountID: String) -> URL { directory(for: accountID).appendingPathComponent("outbox.db") }
}
