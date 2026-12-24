import Foundation

/// Where the gomuks backend lives and how to log in to it (its web username/password).
public struct Credentials: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var server: URL
    public var username: String
    public var password: String

    public init(server: URL, username: String, password: String) {
        self.server = server
        self.username = username
        self.password = password
    }

    /// HTTP Basic sends the password in the clear on plain HTTP; only ever do that over TLS.
    public var isSecure: Bool { server.scheme?.lowercased() == "https" }

    /// Without the password, so it can't end up in a log.
    public var description: String { "Credentials(\(username) at \(server.host() ?? "?"), password: ***)" }
    public var debugDescription: String { description }
}

extension URL {
    /// Parses what a user types into the server field: a scheme is optional (https is assumed), and a
    /// path is kept so gomuks can live under a prefix behind a reverse proxy.
    public static func gomuksServer(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
            ["http", "https"].contains(scheme), let host = parts.host, !host.isEmpty
        else { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        return parts.url
    }

    /// An endpoint under `/_gomuks/` on this server. Segments are escaped, so they may hold anything.
    public func gomuks(_ segments: String..., query: [(String, String)] = []) -> URL {
        var parts = URLComponents(url: self, resolvingAgainstBaseURL: false) ?? URLComponents()
        var prefix = parts.percentEncodedPath
        while prefix.hasSuffix("/") { prefix.removeLast() }
        parts.percentEncodedPath = prefix + "/_gomuks/" + segments.map(Self.escape).joined(separator: "/")
        if !query.isEmpty {
            parts.percentEncodedQuery = query.map { "\(Self.escape($0))=\(Self.escape($1))" }.joined(separator: "&")
        }
        return parts.url ?? self
    }

    /// Everything but RFC 3986's unreserved characters ("+" included: servers read it as a space).
    private static func escape(_ text: String) -> String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}
