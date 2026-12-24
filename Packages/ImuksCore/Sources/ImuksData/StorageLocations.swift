import Foundation

/// Where everything on disk lives. The only place that knows: when there's a notification extension, this is
/// what moves to an App Group.
public struct StorageLocations: Sendable {
    public let root: URL
    /// What iOS may delete when space runs out.
    let caches: URL

    public init(root: URL, caches: URL? = nil) {
        self.root = root
        self.caches = caches ?? root.appendingPathComponent("caches", isDirectory: true)
    }

    public static func standard() throws -> StorageLocations {
        func directory(_ kind: FileManager.SearchPathDirectory) throws -> URL {
            try FileManager.default.url(for: kind, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("imuks", isDirectory: true)
        }
        let root = try directory(.applicationSupportDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #if canImport(Darwin)
            // The logins never leave this device, and everything else comes back from gomuks.
            var excluded = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try excluded.setResourceValues(values)
        #endif
        return StorageLocations(root: root, caches: try directory(.cachesDirectory))
    }

    var accountList: URL { root.appendingPathComponent("accounts.json") }

    func directory(for accountID: String) -> URL {
        root.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(accountID, isDirectory: true)
    }

    func media(for accountID: String) -> URL { caches.appendingPathComponent(accountID, isDirectory: true) }
    func cache(for accountID: String) -> URL { directory(for: accountID).appendingPathComponent("cache.db") }
    /// Photos waiting to be sent.
    func uploads(for accountID: String) -> URL {
        directory(for: accountID).appendingPathComponent("uploads", isDirectory: true)
    }
    func outbox(for accountID: String) -> URL { directory(for: accountID).appendingPathComponent("outbox.db") }
}
