import Foundation

/// A file of ours that isn't uploaded yet, named as if it were: everything that shows media then shows it too.
enum LocalFile {
    /// `.invalid` can never be a real server.
    private static let prefix = "mxc://imuks.invalid/"

    static func mxc(_ name: String) -> String { prefix + name }

    /// nil for anything else, and for what isn't a name we give: anyone can write such a URI.
    static func name(_ mxc: String) -> String? {
        guard mxc.hasPrefix(prefix) else { return nil }
        let name = String(mxc.dropFirst(prefix.count))
        return UUID(uuidString: name) == nil ? nil : name
    }
}
