import AVFoundation
import CoreGraphics
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Makes a file ready to leave: lighter unless the original is asked for, without the place where a picture was taken, and with
/// a preview and what a message has to know of it to be drawn at its size.
///
/// Nothing here holds a whole file in memory: the share extension has little of it.
public enum Preparation {
    static let photoSide = 2048, previewSide = 1200
    private static let previewWeight = 1 << 20

    /// `source` is only read, and stays where it is. The result is in a folder of its own, in `folder`.
    ///
    /// - `isExact`: it was chosen as a file, not as a photo. It leaves as it is, without its place all the same.
    /// - `original`: not a byte of it changes.
    @concurrent public static func prepare(
        _ source: URL, name: String? = nil, isExact: Bool = false, original: Bool = false, in folder: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Attachment {
        let id = newID(), place = FilePlace(id, in: folder), name = FilePlace.tidy(name ?? source.lastPathComponent)
        guard source.exists else { throw FileProblem.gone }
        do {
            try place.make()
            let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? UTType(filenameExtension: source.pathExtension) ?? .data
            let ready: Ready
            if type.conforms(to: .image), !original, let photo = try photo(source, name, isExact: isExact, in: place) {
                ready = photo
            } else if type.conforms(to: .movie), !original, let video = try await video(source, name, isExact: isExact, in: place, progress) {
                ready = video
            } else {
                let url = place.content(name)
                try FileManager.default.copyItem(at: source, to: url)
                ready = Ready(url: url, type: type)
            }
            try Task.checkCancellation()
            return try await attachment(id, ready, in: place)
        } catch {
            place.remove()
            throw Task.isCancelled ? CancellationError() : FileProblem(error)
        }
    }

    private struct Ready {
        var url: URL
        var type: UTType
    }

    private static func attachment(_ id: String, _ ready: Ready, in place: FilePlace) async throws -> Attachment {
        guard let size = ready.url.fileSize else { throw FileProblem.gone }
        let kind: File.Kind = switch ready.type {
        case _ where ready.type.conforms(to: .image): .image
        case _ where ready.type.conforms(to: .movie): .video
        case _ where ready.type.conforms(to: .audio): .audio
        case _ where ready.type.conforms(to: .html): .page
        default: .document
        }
        var info = File.Info()
        switch kind {
        case .image: (info.width, info.height) = pictureSize(ready.url)
        case .video, .audio: info = await soundInfo(ready.url)
        default: break
        }
        let file = NewFile(id: id, name: ready.url.lastPathComponent, size: size, kind: kind,
                           mime: ready.type.preferredMIMEType ?? "application/octet-stream", info: info)
        let hasPreview = kind != .page && kind != .audio ? await preview(of: ready.url, to: place.preview) : false
        return Attachment(file: file, url: ready.url, preview: hasPreview ? place.preview : nil)
    }

    // MARK: Pictures

    /// Null: it is not a picture that iOS can draw, or it moves. It then leaves as it is.
    private static func photo(_ source: URL, _ name: String, isExact: Bool, in place: FilePlace) throws -> Ready? {
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(image) > 0,
              let type = (CGImageSourceGetType(image) as String?).flatMap({ UTType($0) }) else { return nil }
        if CGImageSourceGetCount(image) > 1, type == .gif || type == .webP { return nil }
        if isExact {
            guard hasPlace(image) else { return nil }
            let url = place.content(name)
            if copyWithoutPlace(image, type, to: url) { return Ready(url: url, type: type) }
            // iOS cannot take the place out of this one, such as a PNG: it is written again, at the same size.
        }
        guard let small = small(image, side: isExact ? 20_000 : photoSide) else { return nil }
        let isPNG = isExact && type == .png || hasClearPixels(small), kept = isPNG ? UTType.png : .jpeg
        let url = place.content((name as NSString).deletingPathExtension + (isPNG ? ".png" : ".jpg"))
        guard write(small, to: url, as: kept, quality: 0.85) else { throw FileProblem.noRoom }
        return Ready(url: url, type: kept)
    }

    /// Upright, and never bigger than it is.
    static func small(_ image: CGImageSource, side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(image, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCache: false,
        ] as CFDictionary)
    }

    private static func write(_ image: CGImage, to url: URL, as type: UTType, quality: Double) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// Many pictures say that they may be transparent, and are not.
    private static func hasClearPixels(_ image: CGImage) -> Bool {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return false }
        let side = 256
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return (0..<side * side).contains { bytes[$0 * 4 + 3] < 250 }
    }

    private static func hasPlace(_ image: CGImageSource) -> Bool {
        (CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary] != nil
    }

    /// The same bytes of picture, without decoding them.
    private static func copyWithoutPlace(_ image: CGImageSource, _ type: UTType, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
        // Without the merge, only a JPEG loses its place, and its orientation too.
        let isCopied = CGImageDestinationCopyImageSource(destination, image, [
            kCGImageMetadataShouldExcludeGPS: true, kCGImageDestinationMergeMetadata: true,
            kCGImageDestinationMetadata: CGImageMetadataCreateMutable(),
        ] as CFDictionary, nil)
        guard isCopied, let copy = CGImageSourceCreateWithURL(url as CFURL, nil), !hasPlace(copy) else {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        return true
    }

    /// As it is shown, upright.
    private static func pictureSize(_ url: URL) -> (Double?, Double?) {
        guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? Double, let height = values[kCGImagePropertyPixelHeight] as? Double else {
            return (nil, nil)
        }
        let isOnItsSide = (values[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return isOnItsSide ? (height, width) : (width, height)
    }

    // MARK: Videos

    /// Null: iOS cannot read it. It then leaves as it is.
    private static func video(
        _ source: URL, _ name: String, isExact: Bool, in place: FilePlace, _ progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Ready? {
        let asset = AVURLAsset(url: source)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, let size = try? await track.load(.naturalSize) else { return nil }
        let isLight = max(size.width, size.height) <= 1920 && min(size.width, size.height) <= 1080
        if isExact, await !hasPlace(asset) { return nil }
        let preset = isExact || isLight ? AVAssetExportPresetPassthrough : AVAssetExportPreset1920x1080
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { return nil }
        session.metadataItemFilter = .forSharing()  // without the place
        session.shouldOptimizeForNetworkUse = true
        let type = session.supportedFileTypes.contains(.mp4) && preset != AVAssetExportPresetPassthrough ? AVFileType.mp4 : .mov
        let url = place.content((name as NSString).deletingPathExtension + (type == .mp4 ? ".mp4" : ".mov"))
        let states = session.states(updateInterval: 0.2)
        let follower = Task {
            for await state in states {
                if case .exporting(let done) = state { progress(done.fractionCompleted) }
            }
        }
        defer { follower.cancel() }
        try await session.export(to: url, as: type)
        return Ready(url: url, type: type == .mp4 ? .mpeg4Movie : .quickTimeMovie)
    }

    private static func hasPlace(_ asset: AVAsset) async -> Bool {
        let items = (try? await asset.load(.metadata)) ?? []
        return items.contains { item in
            [.commonIdentifierLocation, .quickTimeMetadataLocationISO6709, .quickTimeUserDataLocationISO6709, .identifier3GPUserDataLocation]
                .contains(item.identifier)
        }
    }

    private static func soundInfo(_ url: URL) async -> File.Info {
        let asset = AVURLAsset(url: url)
        var info = File.Info()
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite { info.seconds = (seconds * 10).rounded() / 10 }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, turn) = try? await track.load(.naturalSize, .preferredTransform) {
            let shown = CGRect(origin: .zero, size: size).applying(turn)
            (info.width, info.height) = (shown.width.rounded(), shown.height.rounded())
        }
        return info
    }

    // MARK: Previews

    /// False when there is nothing to show of it.
    @concurrent static func preview(of url: URL, to preview: URL) async -> Bool {
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        let image: CGImage?
        if type.conforms(to: .movie) {
            let frames = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            frames.appliesPreferredTrackTransform = true
            frames.maximumSize = CGSize(width: previewSide, height: previewSide)
            image = try? await frames.image(at: .zero).image
        } else if type.conforms(to: .pdf) {
            image = firstPage(of: url)
        } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 {
            image = small(source, side: previewSide)
        } else if type == .data || type.conforms(to: .html) {
            image = nil
        } else {
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: 600, height: 600), scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        }
        guard let image else { return false }
        let flat = hasClearPixels(image) ? onWhite(image) ?? image : image
        for quality in [0.75, 0.5, 0.25] {
            guard write(flat, to: preview, as: .jpeg, quality: quality) else { break }
            if preview.fileSize ?? .max <= previewWeight { return true }
        }
        try? FileManager.default.removeItem(at: preview)
        return false
    }

    private static func firstPage(of url: URL) -> CGImage? {
        guard let page = CGPDFDocument(url as CFURL)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox), isOnItsSide = page.rotationAngle % 180 != 0
        let shown = isOnItsSide ? CGSize(width: box.height, height: box.width) : box.size
        guard shown.width > 0, shown.height > 0 else { return nil }
        let scale = Double(previewSide) / max(shown.width, shown.height)
        guard let context = canvas(Int(shown.width * scale), Int(shown.height * scale)) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: shown), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private static func onWhite(_ image: CGImage) -> CGImage? {
        guard let context = canvas(image.width, image.height) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    private static func canvas(_ width: Int, _ height: Int) -> CGContext? {
        guard let context = CGContext(data: nil, width: max(width, 1), height: max(height, 1), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    /// What came for a preview is one, and not the page of something in front of our server.
    static func isPicture(_ url: URL) -> Bool {
        guard let image = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(image) > 0
    }

    // MARK: Scans

    /// The pages of the scanner as one PDF. One at a time: a page in memory is some 50 MB.
    @concurrent public static func scan(
        _ count: Int, name: String, in folder: URL, page: @escaping @Sendable (Int) async -> CGImage?
    ) async throws -> Attachment {
        let id = newID(), place = FilePlace(id, in: folder), url = place.content(name)
        do {
            try place.make()
            guard let document = CGContext(url as CFURL, mediaBox: nil, nil) else { throw FileProblem.noRoom }
            for number in 0..<count {
                try Task.checkCancellation()
                guard let image = await page(number), let light = compressed(image) else { throw FileProblem.unreadable }
                // A4 across, whatever the number of pixels.
                var box = CGRect(x: 0, y: 0, width: 595, height: 595 * CGFloat(light.height) / CGFloat(light.width))
                document.beginPage(mediaBox: &box)
                document.draw(light, in: box)
                document.endPage()
            }
            document.closePDF()
            return try await attachment(id, Ready(url: url, type: .pdf), in: place)
        } catch {
            place.remove()
            throw Task.isCancelled ? CancellationError() : FileProblem(error)
        }
    }

    /// A PDF keeps a JPEG as it is. Drawn as pixels, a page would weigh ten times more.
    private static func compressed(_ image: CGImage) -> CGImage? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.7, kCGImageDestinationImageMaxPixelSize: 2480,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
