import Foundation
import ImageIO
import ImuksData
import UniformTypeIdentifiers

/// Makes a picture from the library fit to be sent: a JPEG any client can show, no larger than it needs to be,
/// and without what the camera wrote into it, such as where it was taken.
enum PhotoPreparer {
    private nonisolated static let maxPixels = 2560

    /// nil if it isn't a picture.
    @concurrent nonisolated static func prepare(_ data: Data, name: String) async -> Photo? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { return nil }
        // A moving one stays as it is, or it would stop.
        if type == .gif, let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return Photo(data: data, mimeType: "image/gif", name: name + ".gif", width: image.width, height: image.height)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // turned the way it was taken
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        // Only the picture goes in: none of the original's metadata.
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let format: UTType = type == .png && hasAlpha ? .png : .jpeg
        guard let destination = CGImageDestinationCreateWithData(out, format.identifier as CFString, 1, nil) else {
            return nil
        }
        let quality = [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
        CGImageDestinationAddImage(destination, image, quality)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Photo(
            data: out as Data, mimeType: format == .png ? "image/png" : "image/jpeg",
            name: name + (format == .png ? ".png" : ".jpg"), width: image.width, height: image.height
        )
    }
}
