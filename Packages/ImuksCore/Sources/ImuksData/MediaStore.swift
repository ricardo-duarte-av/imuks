import Foundation
import GomuksNetwork

/// A file as gomuks serves it.
public struct MediaRequest: Sendable, Hashable {
    public var mxc: String
    /// gomuks decrypts it, with the keys it kept from the event, or with `keys` when it kept none.
    public var isEncrypted = false
    public var keys: Media.Keys?
    /// A small still picture rather than the file itself.
    public var isAvatar = false

    public static func avatar(_ mxc: String) -> MediaRequest { MediaRequest(mxc: mxc, isAvatar: true) }

    public static func file(_ media: Media) -> MediaRequest {
        MediaRequest(mxc: media.mxc, isEncrypted: media.isEncrypted, keys: media.keys)
    }

    public init(mxc: String, isEncrypted: Bool = false, keys: Media.Keys? = nil, isAvatar: Bool = false) {
        self.mxc = mxc
        self.isEncrypted = isEncrypted
        self.keys = keys
        self.isAvatar = isAvatar
    }

    /// `mxc://server/id`, taken apart; nil if it's malformed.
    var parts: (server: String, id: String)? {
        guard mxc.hasPrefix("mxc://") else { return nil }
        let parts = mxc.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    fileprivate var query: [(String, String)] {
        var query: [(String, String)] = []
        if isAvatar { query.append(("thumbnail", "avatar")) }
        if isEncrypted { query.append(("encrypted", "true")) }
        if isEncrypted, let keys {
            query += [
                ("crypto_version", "v2"), ("crypto_key", keys.key), ("crypto_iv", keys.iv), ("crypto_hash", keys.sha256),
            ]
        }
        return query
    }

    /// What it's kept as: nothing in it can lead out of the directory.
    fileprivate var fileName: String {
        let name = String(mxc.dropFirst(6)).utf8.map { byte in
            let isPlain = (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
            return isPlain ? String(UnicodeScalar(byte)) : "_" + String(byte, radix: 16)
        }.joined()
        return name + (isAvatar ? ".avatar" : ".file")
    }
}

public struct MediaError: Error, Equatable { public let status: Int }

/// One account's pictures and files, kept on disk up to a limit. What an `mxc://` URI names never changes, so
/// nothing kept goes stale.
public actor MediaStore {
    private static let retryAfter = Duration.seconds(60)

    private let client: GomuksClient
    private let directory: URL
    private let limit: Int
    private var loading: [MediaRequest: Task<Data, any Error>] = [:]
    /// Not asked for again at once: a list would, each time the row comes back.
    private var failed: [MediaRequest: (at: ContinuousClock.Instant, error: MediaError)] = [:]
    /// What the directory holds; nil until it's been looked at.
    private var size: Int?

    /// Where our own files are until they've been uploaded.
    private let uploads: URL?

    init(client: GomuksClient, directory: URL, uploads: URL? = nil, limit: Int = 300 << 20) {
        self.uploads = uploads
        self.client = client
        self.directory = directory
        self.limit = limit
    }

    public func data(_ request: MediaRequest) async throws -> Data {
        if let name = LocalFile.name(request.mxc) {
            guard let uploads, let data = try? Data(contentsOf: uploads.appendingPathComponent(name)) else {
                throw MediaError(status: 404)
            }
            return data
        }
        if let task = loading[request] { return try await task.value }
        if let failure = failed[request] {
            if ContinuousClock.now - failure.at < Self.retryAfter { throw failure.error }
            failed[request] = nil
        }
        let file = directory.appendingPathComponent(request.fileName)
        if let kept = try? Data(contentsOf: file) {
            // What's been used last goes last.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return kept
        }
        // Its own task: whoever asked first may go away (scrolled past) while others still wait.
        let task = Task { try await download(request) }
        loading[request] = task
        defer { loading[request] = nil }
        do {
            let data = try await task.value
            keep(data, as: file)
            return data
        } catch let error as MediaError {
            failed[request] = (.now, error)
            throw error
        }
    }

    /// A file we've uploaded: no need to fetch it to show it.
    func adopt(_ data: Data, as mxc: String) {
        keep(data, as: directory.appendingPathComponent(MediaRequest(mxc: mxc).fileName))
    }

    private func download(_ request: MediaRequest) async throws -> Data {
        guard let (server, id) = request.parts else { throw MediaError(status: 404) }
        let query = request.query
        let response = try await client.send("GET", { $0.gomuks("media", server, id, query: query) })
        guard response.isSuccess else { throw MediaError(status: response.status) }
        return Data(response.body)
    }

    private func keep(_ data: Data, as file: URL) {
        // One that would push out most of the others isn't worth it.
        guard data.count < limit / 4, file.lastPathComponent.utf8.count < 200 else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch { return } // disk full: it's still shown
        size = (size ?? files().reduce(-data.count) { $0 + $1.size }) + data.count
        if size! > limit { trim() }
    }

    /// Down to three quarters, so that it isn't done for every file.
    private func trim() {
        let files = files().sorted { $0.date < $1.date }
        var total = files.reduce(0) { $0 + $1.size }
        for file in files where total > limit / 4 * 3 {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
        size = total
    }

    private func files() -> [(url: URL, size: Int, date: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        return (urls ?? []).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), let size = values.fileSize else { return nil }
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
    }
}
