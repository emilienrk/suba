import ImageIO
import SubaCore
import SwiftUI

/// The small picture of a file, or the symbol of its kind. It fills the room that it is given, whatever comes.
public struct FilePreview: View {
    private let file: File
    private let files: Files
    private let symbolSize: CGFloat
    @State private var image: CGImage?

    public init(_ file: File, in files: Files, symbolSize: CGFloat = 34) {
        (self.file, self.files, self.symbolSize) = (file, files, symbolSize)
        _image = State(initialValue: Thumbnails.known(file.id))
    }

    /// A page would have to run to be drawn, and a sound has nothing to show.
    private var hasPreview: Bool { ![.page, .audio, .voice].contains(file.kind) }

    public var body: some View {
        Palette.field
            // The top of a document says more than its middle.
            .overlay(alignment: image != nil && file.kind == .document ? .top : .center) {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: file.kind.symbol).font(.system(size: symbolSize, weight: .light)).foregroundStyle(Palette.muted)
                }
            }
            .clipped()
            .task(id: file.id) {
                guard image == nil, hasPreview else { return }
                // Once more a little later: another device may have sent the message before its preview.
                for pause in [0, 4] {
                    guard (try? await Task.sleep(for: .seconds(pause))) != nil else { return }
                    do {
                        image = try await Thumbnails.image(file, files)
                        return
                    } catch FileProblem.network {} catch { return }
                }
            }
    }
}

/// Decoded away from the main thread, once.
@MainActor
enum Thumbnails {
    private static let known = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 50_000_000
        return cache
    }()

    static func known(_ file: String) -> CGImage? { known.object(forKey: file as NSString) }

    static func image(_ file: File, _ files: Files) async throws -> CGImage {
        if let image = known(file.id) { return image }
        guard let image = await decode(try await files.preview(file)) else { throw FileProblem.unreadable }
        known.setObject(image, forKey: file.id as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    @concurrent nonisolated static func decode(_ url: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 900,
        ] as CFDictionary)
    }
}
