#if os(iOS)
import SubaCore
import SwiftUI

/// The whole screen for a picture: pinch or tap twice to zoom, swipe for the next one.
struct PhotosView: View {
    let files: [File]
    let caption: String
    let picture: BlockActions.Picture
    @State private var shown: String
    @Environment(\.dismiss) private var dismiss

    init(files: [File], caption: String, first: String, picture: @escaping BlockActions.Picture) {
        self.files = files
        self.caption = caption
        self.picture = picture
        _shown = State(initialValue: first)
    }

    var body: some View {
        TabView(selection: $shown) {
            ForEach(files) { file in
                PhotoPage(file: file, picture: picture)
                    .accessibilityLabel(label(file.id))
                    .tag(file.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        .background(.black)
        .overlay(alignment: .top) {
            HStack {
                Button { dismiss() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44) }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel(Text("Fermer", bundle: .module))
                Spacer()
                if files.count > 1 {
                    label(shown).font(.subheadline.weight(.semibold)).monospacedDigit().padding(.horizontal, 14).frame(minHeight: 36)
                        .glassEffect()
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
        }
        .overlay(alignment: .bottom) {
            if !caption.isEmpty {
                Text(caption).font(.callout).multilineTextAlignment(.center).lineLimit(3).padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(in: .rect(cornerRadius: 18))
                    .padding(16)
                    .allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func label(_ id: String) -> Text {
        Text("\((files.firstIndex { $0.id == id } ?? 0) + 1) sur \(files.count)", bundle: .module)
    }
}

private struct PhotoPage: View {
    let file: File
    let picture: BlockActions.Picture
    @State private var image: CGImage?
    @State private var hasFailed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if let image = image ?? Pictures.known(file) {
                ZoomView(image: image)
            } else if hasFailed {
                Button { attempt += 1 } label: {
                    Label { Text("Réessayer", bundle: .module) } icon: { Image(systemName: "arrow.clockwise") }.padding().contentShape(.rect)
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) {
            hasFailed = false
            if let url = try? await picture(file, .whole) { image = await Pictures.decode(url, side: 4096) }
            hasFailed = image == nil && !Task.isCancelled
        }
    }
}

/// SwiftUI has no zoom that follows two fingers and slows down by itself: `UIScrollView` does.
private struct ZoomView: UIViewRepresentable {
    let image: CGImage

    func makeUIView(context: Context) -> ZoomingScrollView { ZoomingScrollView() }

    func updateUIView(_ view: ZoomingScrollView, context: Context) {
        view.show(image)
    }
}

private final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        maximumZoomScale = 5
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        picture.contentMode = .scaleAspectFit
        addSubview(picture)
        let twice = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The whole picture takes the place of its preview without losing the zoom.
    func show(_ image: CGImage) {
        guard picture.image?.cgImage !== image else { return }
        picture.image = UIImage(cgImage: image)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = picture.image?.size, bounds.width > 0, bounds.height > 0 else { return }
        if zoomScale == 1 {
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            picture.frame.size = CGSize(width: size.width * scale, height: size.height * scale)
            contentSize = picture.frame.size
        }
        // In the middle, as long as it is smaller than the screen.
        picture.frame.origin = CGPoint(
            x: max(0, (bounds.width - picture.frame.width) / 2), y: max(0, (bounds.height - picture.frame.height) / 2))
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        let isAnimated = !UIAccessibility.isReduceMotionEnabled
        guard zoomScale == 1 else { return setZoomScale(1, animated: isAnimated) }
        let point = tap.location(in: picture), size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size), animated: isAnimated)
    }
}
#endif
