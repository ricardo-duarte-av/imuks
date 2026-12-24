import GomuksProtocol

extension EventContent {
    static let galleryTypes: Set = ["m.gallery", "dm.filament.gallery"]

    /// Unencrypted media has `url`; encrypted media has `file.url`.
    static func media(_ content: JSONObject) -> Media? {
        let file = content["file"]
        guard let mxc = content["url"]?.string ?? file?["url"]?.string, mxc.hasPrefix("mxc://") else { return nil }
        let info = content["info"]
        let thumbnailFile = info?["thumbnail_file"]
        // MSC4193: the key clients send today, and the stable one.
        let spoilers = ["page.codeberg.everypizza.msc4193.spoiler", "m.spoiler"]
        return Media(
            mxc: mxc,
            isEncrypted: file?.object != nil,
            mimeType: info?["mimetype"]?.string,
            width: info?["w"]?.int,
            height: info?["h"]?.int,
            size: info?["size"]?.int64,
            blurhash: info?["xyz.amorgan.blurhash"]?.string ?? content["xyz.amorgan.blurhash"]?.string,
            thumbnail: info?["thumbnail_url"]?.string ?? thumbnailFile?["url"]?.string,
            isThumbnailEncrypted: thumbnailFile?.object != nil,
            name: content["filename"]?.string ?? content["body"]?.string,
            isSpoiler: spoilers.contains { content[$0]?.bool == true },
            spoilerReason: spoilers.lazy.compactMap { content["\($0).reason"]?.string.nonBlank }.first
        )
    }

    /// An image, video, sound or file; nil when it has none.
    static func mediaMessage(_ type: String?, _ content: JSONObject, caption: FormattedText?) -> MessageContent? {
        guard let media = media(content) else { return nil }
        switch type {
        case "m.image": return .image(media, caption: caption)
        case "m.video": return .video(media, caption: caption)
        case "m.audio": return .audio(audio(media, content))
        case "m.file": return .file(media, caption: caption)
        default: return nil
        }
    }

    /// nil when none of its items can be shown.
    static func gallery(_ content: JSONObject, caption: FormattedText?) -> MessageContent? {
        let items = (content["itemtypes"]?.array ?? []).compactMap { item -> MessageContent? in
            guard var object = item.object else { return nil }
            object["msgtype"] = object["itemtype"]
            guard var message = mediaMessage(object["msgtype"]?.string, object, caption: nil) else { return nil }
            // gomuks doesn't keep the keys of these, as it does for a message's own file.
            message.setKeys(keys(object["file"]), thumbnail: keys(object["info"]?["thumbnail_file"]))
            return message
        }
        return items.isEmpty ? nil : .gallery(items, caption: caption)
    }

    private static func keys(_ file: JSONValue?) -> Media.Keys? {
        guard let key = file?["key"]?["k"]?.string, let iv = file?["iv"]?.string,
            let sha256 = file?["hashes"]?["sha256"]?.string
        else { return nil }
        return Media.Keys(key: key, iv: iv, sha256: sha256)
    }

    private static func audio(_ media: Media, _ content: JSONObject) -> Audio {
        let extra = content["org.matrix.msc1767.audio"] ?? content["m.audio"]
        // Senders use different ranges (0 to 1024 in the spec, 0 to 256 from gomuks): scale to the loudest.
        let samples = (extra?["waveform"]?.array ?? []).compactMap(\.double).map { max(0, $0) }
        let loudest = max(1, samples.max() ?? 1)
        return Audio(
            media: media,
            durationMs: content["info"]?["duration"]?.int64 ?? extra?["duration"]?.int64,
            waveform: samples.map { $0 / loudest },
            isVoice: content["org.matrix.msc3245.voice"] != nil || content["m.voice"] != nil
        )
    }

    /// The previews bundled in a message: Beeper's key, or MSC4095's.
    static func linkPreviews(_ content: JSONObject) -> [LinkPreview] {
        let list = content["com.beeper.linkpreviews"]?.array ?? content["m.url_previews"]?.array ?? []
        return list.compactMap { preview in
            guard let url = preview["og:url"]?.string ?? preview["matched_url"]?.string else { return nil }
            let title = preview["og:title"]?.string.nonBlank
            let file = preview["beeper:image:encryption"]
            let image = (file?["url"]?.string ?? preview["og:image"]?.string).flatMap { mxc in
                mxc.hasPrefix("mxc://")
                    ? Media(
                        mxc: mxc,
                        isEncrypted: file?.object != nil,
                        mimeType: preview["og:image:type"]?.string,
                        width: preview["og:image:width"]?.int,
                        height: preview["og:image:height"]?.int,
                        size: preview["matrix:image:size"]?.int64,
                        blurhash: preview["matrix:image:blurhash"]?.string
                    ) : nil
            }
            // Nothing beyond the link itself, which the message has already.
            guard title != nil || image != nil else { return nil }
            return LinkPreview(
                url: url, title: title, description: preview["og:description"]?.string.nonBlank, image: image
            )
        }
    }
}

extension MessageContent {
    fileprivate mutating func setKeys(_ keys: Media.Keys?, thumbnail: Media.Keys?) {
        func with(_ media: Media) -> Media {
            var media = media
            media.keys = keys
            media.thumbnailKeys = thumbnail
            return media
        }
        switch self {
        case .image(let media, let caption): self = .image(with(media), caption: caption)
        case .video(let media, let caption): self = .video(with(media), caption: caption)
        case .file(let media, let caption): self = .file(with(media), caption: caption)
        case .audio(var audio):
            audio.media = with(audio.media)
            self = .audio(audio)
        default: break
        }
    }
}
