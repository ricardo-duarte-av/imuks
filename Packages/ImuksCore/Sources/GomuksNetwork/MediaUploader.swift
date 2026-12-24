import Foundation
import GomuksProtocol

/// `POST /_gomuks/upload`: gomuks looks at the file, encrypts it if asked, uploads it to the homeserver and
/// answers with message content that's ready to send.
public struct MediaUploader: Sendable {
    private let client: GomuksClient

    public init(client: GomuksClient) { self.client = client }

    /// `content` says the file's name and type.
    public func upload(_ file: Data, as content: JSONObject, encrypted: Bool) async -> ExecResult {
        // With progress, gomuks keeps talking while the homeserver takes its time, so the connection doesn't
        // look dead.
        let query = [
            ("filename", content["filename"]?.string ?? "file"), ("encrypt", String(encrypted)), ("progress", "true"),
        ]
        let type = content["info"]?["mimetype"]?.string ?? "application/octet-stream"
        do {
            let response = try await client.open(
                "POST", { $0.gomuks("upload", query: query) }, headers: ["Content-Type": type], body: Array(file)
            )
            var last: JSONValue?
            var text = ""
            for try await line in response.lines {
                if let json = try? JSONValue(parsing: line) { last = json }
                if text.count < 200 { text += String(decoding: line.prefix(200), as: UTF8.self) }
            }
            try Task.checkCancellation()
            guard response.status == 200 else {
                return .commandError(
                    status: response.status, errcode: last?["errcode"]?.string, message: last?["error"]?.string ?? text
                )
            }
            if let code = last?["errcode"]?.string {
                return .commandError(status: 500, errcode: code, message: last?["error"]?.string ?? code)
            }
            // Fractions come first, then the content: without it, it was cut short.
            guard let last, last.object != nil else {
                return .networkError(TransportError("The upload was cut short", neverReachedServer: false))
            }
            return .ok(last)
        } catch {
            return .networkError(error as? TransportError ?? TransportError("Cancelled", neverReachedServer: false))
        }
    }
}
