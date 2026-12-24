import ImageIO
import ImuksData
import SwiftUI

/// A picture from gomuks, filling its frame.
struct MediaImage: View {
    private enum Phase { case loading, failed, shown(UIImage) }

    let request: MediaRequest
    /// How large it can get on screen: larger pictures aren't kept larger in memory.
    let pixels: Int

    @State private var phase = Phase.loading
    @Environment(\.media) private var media

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 100 << 20
        return cache
    }()

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if case .failed = phase {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
            } else {
                Color(.tertiarySystemFill)
            }
        }
        .task(id: request) {
            guard image == nil, let media else { return }
            if let image = await Self.load(request, from: media, pixels: pixels) {
                phase = .shown(image)
            } else if !Task.isCancelled {
                phase = .failed
            }
        }
    }

    private var image: UIImage? {
        if case .shown(let image) = phase { return image }
        return Self.cache.object(forKey: Self.key(request, pixels))
    }

    private static func key(_ request: MediaRequest, _ pixels: Int) -> NSString { "\(pixels) \(request.mxc)" as NSString }

    static func load(_ request: MediaRequest, from media: MediaStore, pixels: Int) async -> UIImage? {
        if let image = cache.object(forKey: key(request, pixels)) { return image }
        guard let data = try? await media.data(request), let image = await decode(data, pixels: pixels) else { return nil }
        cache.setObject(image, forKey: key(request, pixels), cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
        return image
    }

    /// Straight to the size it's shown at, off the main thread.
    @concurrent private nonisolated static func decode(_ data: Data, pixels: Int) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // turned the way it was taken
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

/// A message's picture, at the size it says it has, so that nothing moves when it arrives.
struct PictureView: View {
    let media: Media
    var limit = CGSize(width: 260, height: 320)
    let open: () -> Void
    @State private var isRevealed = false

    private var isCovered: Bool { media.isSpoiler && !isRevealed }

    var body: some View {
        let size = size
        Button {
            if isCovered { withAnimation { isRevealed = true } } else { open() }
        } label: {
            ZStack {
                if isCovered {
                    Rectangle().fill(Color(.tertiarySystemFill))
                    Label { media.spoilerReason.map { Text(verbatim: $0) } ?? Text("Spoiler", bundle: .module) } icon: {
                        Image(systemName: "eye.slash")
                    }
                    .font(.subheadline.weight(.medium))
                    .padding()
                } else {
                    MediaImage(request: .file(media), pixels: Int(max(limit.width, limit.height) * 3))
                }
            }
            .aspectRatio(size.width / size.height, contentMode: .fit)
            .frame(maxWidth: size.width, maxHeight: size.height)
            .clipped()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(media.name.map { Text("Photo, \($0)", bundle: .module) } ?? Text("Photo", bundle: .module))
        .accessibilityAddTraits(.isImage)
    }

    private var size: CGSize {
        guard let width = media.width, let height = media.height, width > 0, height > 0 else {
            return CGSize(width: 220, height: 160)
        }
        let scale = min(limit.width / CGFloat(width), limit.height / CGFloat(height), 1)
        // Neither slivers nor specks: what doesn't fit is cropped.
        return CGSize(width: max(CGFloat(width) * scale, 80), height: max(CGFloat(height) * scale, 60))
    }
}
