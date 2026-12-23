import CoreGraphics
import Foundation
import ImageIO
import SubaTesting
import Testing
@testable import SubaCore

/// What is kept of the files on the iPhone.
@MainActor @Suite(.serialized) struct FilesTests {
    private static let repository = (0..<6).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    private let folder = URL.temporaryDirectory.appending(path: "cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let nowhere = API(Credentials(pairing: Pairing(url: URL(string: "http://127.0.0.1:9")!, headers: [:], device: "d"), key: DeviceKey()),
                              shelf: .none)

    private func files(_ api: API? = nil, limit: Int = Files.limit) -> Files {
        Files(api: api ?? nowhere, folder: folder.appending(path: "kept"), outgoing: folder.appending(path: "leaving"), transfers: Transfers(),
              limit: limit)
    }

    private func file(_ id: String, _ name: String, _ size: Int, _ kind: File.Kind = .document, _ mime: String = "text/plain") -> File {
        File(id: id, kind: kind, name: name, mime: mime, size: size, info: .init(), complete: true, createdAt: .now)
    }

    private func isHere(_ id: String) -> Bool { folder.appending(path: "kept/\(id)").exists }

    /// As if it had just been sent.
    private func adopt(_ id: String, _ size: Int, _ files: Files) async throws {
        let place = FilePlace(id, in: folder.appending(path: "sent"))
        try place.make()
        try Data(count: size).write(to: place.content("\(id).txt"))
        await files.adopt(id, from: place)
        try await Task.sleep(for: .milliseconds(15))  // dates have to differ
    }

    @Test func theOldestLeaveFirst() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files(limit: 1_000)
        for id in ["a", "b", "c"] { try await adopt(id, 300, files) }
        _ = await files.local(file("a", "a.txt", 300))  // opened again: it is not the oldest one any more
        try await adopt("d", 300, files)
        #expect(isHere("a") && !isHere("b") && isHere("c") && isHere("d"))
        // Too big for the cache: it is there to be opened, and alone.
        try await adopt("huge", 5_000, files)
        #expect(isHere("huge") && !isHere("a") && !isHere("c") && !isHere("d"))
        try await adopt("e", 300, files)
        #expect(isHere("e") && !isHere("huge"))
        // The count is the same for an app that has just started.
        let again = self.files(limit: 1_000)
        for id in ["f", "g", "h"] { try await adopt(id, 300, again) }
        #expect(!isHere("e") && isHere("f"))
    }

    @Test func aFileOfAnotherSizeIsNotTheFile() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files()
        try await adopt("a", 299, files)
        #expect(await files.local(file("a", "a.txt", 300)) == nil)
        #expect(!isHere("a"))
        await #expect(throws: FileProblem.network) { try await files.whole(file("a", "a.txt", 300)) }
        #expect(files.transfer("a").state == .failed(.network))
    }

    /// An agent sends a picture, which has no preview, and a page. The network breaks in the middle of a download.
    @Test func theFilesOfAnAgent() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await LaunchedServer(repository: Self.repository.appending(path: "server")), server = launched.server
        let proxy = try await Proxy(to: server.port)
        let link = try #require(PairingLink(server.link(port: proxy.port))), api = API(try await API.pair(link, name: "Test"), shelf: .none)
        let picture = server.folder.appending(path: "plan.png"), page = server.folder.appending(path: "bilan.html")
        try draw(3000, 2000, to: picture)
        try Data("<h1>Bilan</h1>".utf8).write(to: page)
        _ = try await api.sendIncognito(OutgoingMessage(text: "SAY Voici\\nMEDIA:\(picture.path())\\nMEDIA:\(page.path())"), to: "c")
        var found: [File] = []
        let end = ContinuousClock.now + .seconds(20)
        while found.count < 2, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            found = try await api.files()
        }
        let plan = try #require(found.first { $0.name == "plan.png" }), report = try #require(found.first { $0.kind == .page })
        #expect(plan.conversation == "c" && plan.role == .agent && plan.message != nil)

        let files = files(api), preview = try await files.preview(plan)
        let image = try #require(CGImageSourceCreateWithURL(preview as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(image.width == 1200 && image.height == 800)
        await #expect(throws: FileProblem.unreadable) { try await files.preview(report) }
        proxy.close()
        #expect(try await files.preview(plan) == preview)  // it was made once
        #expect(try await files.whole(plan).lastPathComponent == "plan.png")
        await #expect(throws: FileProblem.network) { try await files.whole(report) }
        try await proxy.open()

        // Each connection dies before the end of the file. What came of it is never taken for the file.
        let big = server.folder.appending(path: "gros.bin")
        try Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: big)
        _ = try await api.sendIncognito(OutgoingMessage(text: "SAY Voici\\nMEDIA:\(big.path())"), to: "d")
        while found.first?.name != "gros.bin", ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            found = try await api.files()
        }
        let heavy = try #require(found.first)
        proxy.cutConnections(after: 500_000)
        proxy.cut()
        await #expect(throws: FileProblem.network) { try await files.whole(heavy) }
        #expect(await files.local(heavy) == nil)
        #expect(!isHere(heavy.id) && files.transfer(heavy.id).state == .failed(.network))
        proxy.cutConnections(after: nil)
        proxy.cut()
        async let first = files.whole(heavy), second = files.whole(heavy)
        let (one, two) = try await (first, second)
        #expect(try one == two && Data(contentsOf: one) == Data(contentsOf: big) && files.transfer(heavy.id).state == .idle)
        #expect(try await files.whole(report).lastPathComponent == "bilan.html")
    }

    private func draw(_ width: Int, _ height: Int, to url: URL) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    // MARK: What waits above the field

    @Test func whatIsAttachedSurvivesTheApp() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drafts = AttachmentDrafts(folder: folder.appending(path: "c")), source = folder.appending(path: "a.txt")
        #expect(drafts.waiting().isEmpty)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("bonjour".utf8).write(to: source)
        let ready = try await Preparation.prepare(source, in: drafts.folder), page = file("page", "Bilan.html", 12, .page)
        try drafts.keep(.ready(ready))
        try drafts.keep(.known(page))
        _ = try await Preparation.prepare(source, in: drafts.folder)  // the app dies before this one is kept
        let again = AttachmentDrafts(folder: folder.appending(path: "c")).waiting()
        #expect(again.map(\.id) == [ready.id, "page"])
        guard case .ready(let kept) = again[0], case .known(let known) = again[1] else { Issue.record("not the same"); return }
        #expect(try kept.file == ready.file && Data(contentsOf: kept.url) == Data("bonjour".utf8) && known.name == "Bilan.html")
        #expect(try FileManager.default.contentsOfDirectory(atPath: drafts.folder.path()).count == 2)
        drafts.remove(ready.id)
        #expect(drafts.waiting().map(\.id) == ["page"])
        drafts.removeAll()
        #expect(drafts.waiting().isEmpty)
    }
}
