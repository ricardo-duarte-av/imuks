import ImuksData
import SwiftUI

extension EnvironmentValues {
    /// Where the account on screen gets its pictures.
    @Entry var media: MediaStore?
}

/// A picture, or a coloured initial while there's none.
struct AvatarView: View {
    let id: String
    let name: String
    let mxc: String?
    let size: CGFloat
    var isSpace = false

    @Environment(\.media) private var media
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (mxc: String, image: UIImage)?

    private static let cache = NSCache<NSString, UIImage>()
    private static let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .indigo, .brown]

    var body: some View {
        let shape = isSpace ? AnyShape(.rect(cornerRadius: size / 4)) : AnyShape(.circle)
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(verbatim: initial)
                    .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(color.gradient)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true) // the name is always next to it
        .task(id: mxc) { await load() }
    }

    private var image: UIImage? {
        guard let mxc else { return nil }
        return loaded?.mxc == mxc ? loaded?.image : Self.cache.object(forKey: key(mxc))
    }

    private func key(_ mxc: String) -> NSString { "\(Int(size)) \(mxc)" as NSString }

    private func load() async {
        guard let mxc, image == nil, let media, let data = try? await media.data(.avatar(mxc)) else { return }
        let pixels = CGSize(width: size * displayScale, height: size * displayScale)
        guard let image = await UIImage(data: data)?.byPreparingThumbnail(ofSize: pixels) else { return }
        Self.cache.setObject(image, forKey: key(mxc))
        loaded = (mxc, image)
    }

    private var initial: String {
        name.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "#"
    }

    /// Always the same one for the same person or room.
    private var color: Color {
        let sum = id.utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) }
        return Self.colors[Int(sum % UInt32(Self.colors.count))]
    }
}
