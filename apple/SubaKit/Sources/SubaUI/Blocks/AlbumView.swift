import ImageIO
#if os(macOS)
import QuickLook
#endif
import SubaCore
import SwiftUI

/// Pictures in lines of two or three, and the whole screen for each one. Also for the pictures of a message, or of several
/// that `Album.groups` puts together. Its height never depends on what is loaded.
public struct AlbumView: View {
    private let files: [File]
    private let caption: String
    private let picture: BlockActions.Picture
    @State private var opened: Opened?
    #if os(macOS)
    /// In Quick Look, once they are here whole.
    @State private var shown: URL?
    @State private var urls: [URL] = []
    #endif
    @Namespace private var space

    private struct Opened: Identifiable { let id: String }

    public init(_ files: [File], caption: String = "", picture: @escaping BlockActions.Picture) {
        self.files = files
        self.caption = caption
        self.picture = picture
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: Self.gap) {
                let lines = Album.lines(files.count)
                ForEach(lines.indices, id: \.self) { line in
                    HStack(spacing: Self.gap) {
                        let first = lines[..<line].reduce(0, +)
                        ForEach(first..<first + lines[line], id: \.self, content: tile)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 20))
            if !caption.isEmpty {
                Text(caption).font(.subheadline).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        #if os(iOS)
        .fullScreenCover(item: $opened) { opened in
            PhotosView(files: files, caption: caption, first: opened.id, picture: picture)
                .navigationTransition(.zoom(sourceID: opened.id, in: space))
        }
        #else
        .quickLookPreview($shown, in: urls)
        .task(id: opened?.id) {
            guard let first = opened?.id else { return }
            var found: [URL] = []
            for file in files {
                guard let url = try? await picture(file, .whole) else { continue }
                found.append(url)
                if file.id == first { (urls, shown) = (found, url) }  // the others join it as they come
            }
            guard !Task.isCancelled else { return }
            urls = found
            opened = nil
        }
        #endif
    }

    private static let gap: CGFloat = 3

    private func tile(_ index: Int) -> some View {
        let file = files[index], hidden = index == Album.most - 1 ? files.count - Album.most : 0
        return PictureTile(file: file, picture: picture) { opened = Opened(id: file.id) }
            .aspectRatio(files.count == 1 ? file.ratio : 1, contentMode: .fit)
            .overlay {
                if hidden > 0 {
                    Text(verbatim: "+\(hidden + 1)")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black.opacity(0.55))
                        .allowsHitTesting(false)
                }
            }
            .modifier(TransitionSource(id: file.id, space: space))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(files.count == 1 ? Text("Image", bundle: .module)
                : Text("Image \(index + 1) sur \(files.count)", bundle: .module))
            .accessibilityValue(file.name)
            .accessibilityAddTraits([.isButton, .isImage])
            .accessibilityAction { opened = Opened(id: file.id) }
    }
}

private struct TransitionSource: ViewModifier {
    let id: String
    let space: Namespace.ID

    func body(content: Content) -> some View {
        #if os(iOS)
        content.matchedTransitionSource(id: id, in: space)
        #else
        content
        #endif
    }
}

private struct PictureTile: View {
    let file: File
    let picture: BlockActions.Picture
    let open: () -> Void
    @State private var image: CGImage?
    @State private var hasFailed = false
    @State private var attempt = 0

    init(file: File, picture: @escaping BlockActions.Picture, open: @escaping () -> Void) {
        self.file = file
        self.picture = picture
        self.open = open
        _image = State(initialValue: Pictures.known(file))
    }

    var body: some View {
        Button {
            if hasFailed { attempt += 1 } else { open() }
        } label: {
            Palette.card
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        Image(systemName: hasFailed ? "photo.badge.exclamationmark" : "photo").font(.title2).foregroundStyle(Palette.muted)
                    }
                }
                .clipped()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .task(id: attempt) {
            guard image == nil else { return }
            hasFailed = false
            image = await Pictures.preview(file, picture)
            hasFailed = image == nil && !Task.isCancelled
        }
    }
}

/// Pictures decoded away from the main thread, at the size they are shown.
@MainActor
enum Pictures {
    private static let previews = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 60_000_000
        return cache
    }()

    static func known(_ file: File) -> CGImage? {
        previews.object(forKey: file.id as NSString)
    }

    static func preview(_ file: File, _ picture: BlockActions.Picture) async -> CGImage? {
        if let known = known(file) { return known }
        guard let url = try? await picture(file, .preview), let image = await decode(url, side: 1200) else { return nil }
        previews.setObject(image, forKey: file.id as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    /// `side` is the longest one, in pixels.
    @concurrent nonisolated static func decode(_ url: URL, side: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }
}
