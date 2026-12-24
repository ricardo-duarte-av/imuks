import GomuksProtocol

enum EventContent {
    /// What the sender wrote under a file: its body, when that isn't just the file's name.
    static func caption(_ content: JSONObject) -> String? {
        guard let body = content["body"]?.string, let name = content["filename"]?.string, body != name else {
            return nil
        }
        return body.isBlank ? nil : body
    }

    /// nil for anything that isn't Matrix media: nothing is ever loaded from elsewhere.
    static func mxc(_ url: String) -> String? { url.hasPrefix("mxc://") ? url : nil }

    /// gomuks' sanitised HTML for the room list's preview, only when the sender formatted what it shows.
    static func previewHTML(_ content: JSONObject, _ local: LocalContent?) -> String? {
        guard let local, let html = local.sanitizedHTML.nonBlank, !local.wasPlaintext,
            local.previewText.nonBlank != nil, content["format"]?.string == "org.matrix.custom.html"
        else { return nil }
        switch content["msgtype"]?.string {
        case "m.text", "m.notice", "m.emote", nil: return html
        case "m.image", "m.video", "m.audio", "m.file": return caption(content) == nil ? nil : html
        case let type? where galleryTypes.contains(type): return html
        default: return nil
        }
    }
}

extension String? {
    /// nil for text with nothing to show.
    var nonBlank: String? { self.flatMap { $0.isBlank ? nil : $0 } }
}

extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
