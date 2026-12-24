import ImuksData
import SwiftUI

/// A picture on its own, to zoom into and share.
struct ImageViewer: View {
    let media: Media
    @State private var image: UIImage?
    @State private var hasFailed = false
    @Environment(\.media) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black
                if let image {
                    ZoomableImage(image: image)
                        .accessibilityElement()
                        .accessibilityLabel(media.name.map { Text("Photo, \($0)", bundle: .module) } ?? Text("Photo", bundle: .module))
                        .accessibilityAddTraits(.isImage)
                } else if hasFailed {
                    ContentUnavailableView {
                        Label { Text("Couldn't load the picture", bundle: .module) } icon: { Image(systemName: "photo.badge.exclamationmark") }
                    }
                } else {
                    ProgressView()
                }
            }
            .ignoresSafeArea()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(role: .close) { dismiss() } }
                if let image {
                    ToolbarItem(placement: .topBarTrailing) {
                        let shown = Image(uiImage: image)
                        ShareLink(item: shown, preview: SharePreview(media.name ?? "", image: shown)).accessibilityIdentifier("share")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            guard let store else { return }
            image = await MediaImage.load(.file(media), from: store, pixels: 4096)
            hasFailed = image == nil
        }
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomView { ZoomView(image: image) }
    func updateUIView(_ view: ZoomView, context: Context) {}
}

private final class ZoomView: UIScrollView, UIScrollViewDelegate {
    private let picture: UIImageView

    init(image: UIImage) {
        picture = UIImageView(image: image)
        super.init(frame: .zero)
        picture.contentMode = .scaleAspectFit
        addSubview(picture)
        delegate = self
        maximumZoomScale = 6
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Not from a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == 1, picture.frame.size != bounds.size {
            picture.frame = bounds
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if zoomScale > 1 { return setZoomScale(1, animated: true) }
        let (point, size) = (tap.location(in: picture), CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5))
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}
