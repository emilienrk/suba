import AVFoundation
import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SubaCore

@Suite struct PreparationTests {
    private let folder = URL.temporaryDirectory.appending(path: "preparation-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var out: URL { folder.appending(path: "out", directoryHint: .isDirectory) }

    // MARK: Pictures

    /// Its left half is red, and the other one blue, or nothing.
    private func image(_ width: Int, _ height: Int, isClear: Bool = false) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: isClear ? 0 : 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        return try #require(context.makeImage())
    }

    private func photo(_ name: String, _ type: UTType, _ image: CGImage, orientation: Int = 1, count: Int = 1) throws -> URL {
        let url = folder.appending(path: name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, count, nil))
        for _ in 0..<count {
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyOrientation: orientation,
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 45.76, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 4.83,
                    kCGImagePropertyGPSLongitudeRef: "E",
                ],
            ] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func properties(_ url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// Red, green, blue at a place between 0 and 1, from the top left.
    private func color(_ url: URL, _ x: Double, _ y: Double) throws -> [UInt8] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel: [UInt8] = [0, 0, 0, 0]
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let (width, height) = (Double(image.width), Double(image.height))
        context.draw(image, in: CGRect(x: -x * width, y: -(1 - y) * height, width: width, height: height))
        return pixel
    }

    @Test(arguments: [("IMG_1.HEIC", UTType.heic), ("IMG_1.jpg", .jpeg), ("IMG_1.tiff", .tiff)])
    func aPhotoIsLighterUprightAndSaysNoPlace(_ name: String, _ type: UTType) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Taken with the iPhone upright: its pixels lie on their side, and a word says to turn them.
        let source = try photo(name, type, image(4032, 3024), orientation: 6)
        #expect(try properties(source)[kCGImagePropertyGPSDictionary] != nil)
        let ready = try await Preparation.prepare(source, in: out)
        #expect(ready.file.name == "IMG_1.jpg" && ready.file.mime == "image/jpeg" && ready.file.kind == .image)
        #expect(ready.file.info.width == 1536 && ready.file.info.height == 2048 && ready.file.size == ready.url.fileSize)
        let written = try properties(ready.url)
        #expect(written[kCGImagePropertyGPSDictionary] == nil && written[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
        // The left of the pixels is now the top.
        let (top, bottom) = try (color(ready.url, 0.5, 0.2), color(ready.url, 0.5, 0.8))
        #expect(top[0] > 200 && top[2] < 60 && bottom[2] > 200 && bottom[0] < 60)
        let preview = try #require(ready.preview)
        #expect(try preview.fileSize! < 1 << 20 && properties(preview)[kCGImagePropertyPixelHeight] as? Int == 1200)
        #expect(source.exists)
    }

    @Test func theOriginalIsNotTouched() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try photo("IMG_1.HEIC", .heic, image(4032, 3024), orientation: 6)
        let ready = try await Preparation.prepare(source, original: true, in: out)
        #expect(try Data(contentsOf: ready.url) == Data(contentsOf: source))
        #expect(ready.file.name == "IMG_1.HEIC" && ready.file.mime == "image/heic")
        #expect(ready.file.info.width == 3024 && ready.file.info.height == 4032 && ready.preview != nil)
    }

    @Test func aSmallPhotoDoesNotGrow() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let ready = try await Preparation.prepare(photo("a.jpg", .jpeg, image(400, 300)), in: out)
        #expect(ready.file.info.width == 400 && ready.file.info.height == 300)
    }

    /// Only when something shows through it. Its preview is on white.
    @Test func whatIsTransparentStaysSo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clear = try await Preparation.prepare(photo("logo.png", .png, image(3000, 1000, isClear: true)), in: out)
        #expect(clear.file.name == "logo.png" && clear.file.mime == "image/png" && clear.file.info.width == 2048)
        #expect(try color(clear.url, 0.8, 0.5)[3] == 0)
        #expect(try color(#require(clear.preview), 0.8, 0.5) == [255, 255, 255, 255])
        let opaque = try await Preparation.prepare(photo("capture.png", .png, image(300, 100)), in: out)
        #expect(opaque.file.name == "capture.jpg")
    }

    @Test func whatMovesIsLeftAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try photo("chat.gif", .gif, image(60, 60), count: 3), ready = try await Preparation.prepare(source, in: out)
        #expect(try ready.file.name == "chat.gif" && Data(contentsOf: ready.url) == Data(contentsOf: source))
    }

    /// Chosen as a file: its pixels do not change, but it does not say where it was taken.
    @Test(arguments: [("a.jpg", UTType.jpeg, 6), ("a.png", .png, 1), ("a.HEIC", .heic, 6)])
    func aPictureSentAsAFile(_ name: String, _ type: UTType, orientation: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try photo(name, type, image(4032, 3024), orientation: orientation)
        let ready = try await Preparation.prepare(source, isExact: true, in: out)
        #expect(ready.file.name == name && ready.file.info.width == (orientation == 1 ? 4032 : 3024))
        #expect(try properties(ready.url)[kCGImagePropertyGPSDictionary] == nil && color(ready.url, 0.2, 0.5) == color(source, 0.2, 0.5))
    }

    // MARK: Files

    @Test func anyFileLeavesAsItIs() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appending(path: "Bilan.html"), data = folder.appending(path: "export-stats.csv"), photo = folder.appending(path: "faux.jpg")
        for url in [page, data, photo] { try Data("<h1>a;b</h1>".utf8).write(to: url) }
        let first = try await Preparation.prepare(page, in: out), second = try await Preparation.prepare(data, in: out)
        #expect(first.file.kind == .page && first.file.mime == "text/html" && first.preview == nil)
        #expect(second.file.kind == .document && second.file.mime == "text/csv" && second.file.name == "export-stats.csv" && second.file.size == 12)
        // It says that it is a photo, and is not.
        let third = try await Preparation.prepare(photo, in: out)
        #expect(third.preview == nil && third.file.info.width == nil && third.file.size == 12)
        await #expect(throws: FileProblem.gone) { try await Preparation.prepare(folder.appending(path: "rien.txt"), in: out) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path()).count == 3)
    }

    @Test func aScan() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = try image(3000, 4000)
        let scan = try await Preparation.scan(3, name: "Document scanné.pdf", in: out) { _ in page }
        let document = try #require(CGPDFDocument(scan.url as CFURL))
        #expect(document.numberOfPages == 3 && scan.file.mime == "application/pdf" && scan.file.size < 2 << 20)
        let box = try #require(document.page(at: 1)).getBoxRect(.mediaBox)
        #expect(box.width == 595 && abs(box.height - 793) < 1)
        #expect(try color(#require(scan.preview), 0.2, 0.5)[0] > 200)
    }

    @Test(arguments: [("a/b\u{0}c.txt", "a_b_c.txt"), (".env", "env"), ("../../x", "_.._x"), ("", "file"), ("...", "file"), ("a\nb", "a_b")])
    func aName(_ name: String, _ expected: String) {
        #expect(FilePlace.tidy(name) == expected)
        let long = FilePlace.tidy(String(repeating: "é👩‍👩‍👧", count: 100) + ".numbers")
        #expect(long.utf8.count <= 200 && long.hasSuffix(".numbers"))
    }

    // MARK: Videos

    /// Two seconds, taken with the iPhone upright.
    private func video(_ name: String, _ width: Int, _ height: Int) async throws -> URL {
        let url = folder.appending(path: name), writer = try AVAssetWriter(url: url, fileType: .mov)
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709
        place.value = "+45.7600+004.8300/" as NSString
        writer.metadata = [place]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<20 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(pixels.pixelBufferPool), &buffer)
            #expect(pixels.append(try #require(buffer), withPresentationTime: CMTime(value: Int64(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    private func place(of url: URL) async throws -> String? {
        try await AVURLAsset(url: url).load(.metadata).first { $0.identifier == .quickTimeMetadataLocationISO6709 }?.load(.stringValue)
    }

    @Test func aVideoIsLighterAndSaysNoPlace() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await video("IMG_2.MOV", 3840, 2160)
        #expect(try await place(of: source) != nil)
        let ready = try await Preparation.prepare(source, in: out)
        #expect(ready.file.name == "IMG_2.mp4" && ready.file.mime == "video/mp4" && ready.file.kind == .video)
        #expect(ready.file.info.width == 1080 && ready.file.info.height == 1920 && ready.file.info.seconds == 2 && ready.preview != nil)
        #expect(try await place(of: ready.url) == nil)
    }

    /// Nothing is lost for a video that is small enough, but its place.
    @Test func aSmallVideoIsNotEncodedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await video("IMG_3.MOV", 1920, 1080), ready = try await Preparation.prepare(source, in: out)
        #expect(ready.file.name == "IMG_3.mov" && ready.file.mime == "video/quicktime" && ready.file.info.width == 1080)
        #expect(try await place(of: ready.url) == nil)
        let same = try await Preparation.prepare(source, original: true, in: out)
        #expect(try await place(of: same.url) != nil)
        #expect(try Data(contentsOf: same.url) == Data(contentsOf: source))
    }
}
