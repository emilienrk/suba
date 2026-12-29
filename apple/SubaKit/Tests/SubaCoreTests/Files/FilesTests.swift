import CoreGraphics
import Foundation
import ImageIO
import SubaTesting
import Testing
@testable import SubaCore

/// What is kept of the files on the iPhone.
@MainActor @Suite(.serialized) struct FilesTests {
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
        let launched = try await launch(), server = launched.server
        let proxy = try await Proxy(to: server.port)
        let api = API(try await pair(server, port: proxy.port), shelf: .none)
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

    // MARK: Folders

    @Test func aFolder() async throws {
        let launched = try await launch(), server = launched.server
        let api = API(try await pair(server), shelf: .none)
        let paths = ["a.txt", "b.txt"].map { server.folder.appending(path: $0) }
        for path in paths { try Data("x".utf8).write(to: path) }
        _ = try await api.sendIncognito(OutgoingMessage(text: "SAY Voici" + paths.map { "\\nMEDIA:\($0.path())" }.joined()), to: "c")
        var page = FilePage()
        let end = ContinuousClock.now + .seconds(20)
        while page.files.count < 2, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            page = try await api.filePage()
        }
        #expect(page.files.count == 2 && page.folders == [])
        let file = try #require(page.files.first { $0.name == "a.txt" }), name = try #require(FilePage.Folder.name("  Été   2026 "))
        try await api.put([file.id], in: name)
        page = try await api.filePage(FileQuery(folder: name))
        #expect(page.files.map(\.id) == [file.id] && page.files.first?.folder == "Été 2026" && page.folders == [.init(name: name, files: 1)])
        try await api.put([file.id], in: nil)
        page = try await api.filePage()
        #expect(page.files.count == 2 && page.files.allSatisfy { $0.folder == nil } && page.folders == [])
    }

    @Test func aDeletedFile() async throws {
        let launched = try await launch(), server = launched.server
        let api = API(try await pair(server), shelf: .none), path = server.folder.appending(path: "a.txt")
        try Data("x".utf8).write(to: path)
        _ = try await api.sendIncognito(OutgoingMessage(text: "SAY Voici\\nMEDIA:\(path.path())"), to: "c")
        var found: [File] = []
        let end = ContinuousClock.now + .seconds(20)
        while found.isEmpty, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            found = try await api.files()
        }
        let file = try #require(found.first)
        #expect(!file.isDeleted)
        try await api.deleteFiles([file.id])
        #expect(try await api.files().isEmpty)
        let left = try await api.messages("c", around: 1).flatMap(\.files)
        #expect(left.map(\.id) == [file.id] && left[0].isDeleted && left[0].name == "a.txt")
        await #expect(throws: APIError.self) { try await api.file(file.id) }
    }

    @Test func whatIsForgottenIsNotListed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files()
        try await adopt("a", 1, files)
        await files.remember(FilePage(files: [file("a", "a.txt", 1), file("b", "b.txt", 1)]))
        await files.forget(["a"])
        #expect(!isHere("a"))
        #expect(await files.remembered().files.map(\.id) == ["b"])
    }

    @Test func theNameOfAFolder() {
        #expect(FilePage.Folder.name(" \n ") == nil)
        #expect(FilePage.Folder.name(" Notes  de\tfrais ") == "Notes de frais")
        #expect(FilePage.Folder.name(String(repeating: "a", count: 59) + " bc") == String(repeating: "a", count: 59))
    }

    @Test func whatIsPicked() {
        var a = file("a", "Note 10.txt", 3), b = file("b", "note 2.txt", 9), c = file("c", "Carte.png", 5, .image)
        (a.conversation, b.conversation, c.conversation, b.folder) = ("x", "y", "x", "Frais")
        func ids(_ query: FileQuery) -> String { query.pick(from: [a, b, c]) { $0.conversation == "x" ? "coach" : "cook" }.map(\.id).joined() }
        #expect(ids(FileQuery()) == "ac" && ids(FileQuery(folder: "Frais")) == "b")
        #expect(ids(FileQuery(text: "note")) == "ab" && ids(FileQuery(text: "note", folder: "Frais")) == "b", "a search goes through the folders")
        #expect(ids(FileQuery(text: "note", order: .name)) == "ba" && ids(FileQuery(kind: .image)) == "c" && ids(FileQuery(order: .size)) == "ca")
        #expect(ids(FileQuery(agent: "cook")) == "b" && ids(FileQuery(conversation: "x")) == "ac")
        #expect(!FileQuery(text: "note", kind: .image).needsAll && FileQuery(order: .size).needsAll && FileQuery(agent: "cook").needsAll)
    }

    @Test func theLatestOnesStay() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files()
        #expect(await files.remembered() == FilePage())
        var kept = file("a", "a.txt", 1)
        (kept.folder, kept.createdAt) = ("Frais", Date(timeIntervalSince1970: 300))
        let page = FilePage(files: [kept], folders: [.init(name: "Frais", files: 1)])
        await files.remember(page)
        #expect(await files.remembered() == page)
    }
}
