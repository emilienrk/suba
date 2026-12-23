import CryptoKit
import Network
import SubaCore
import SubaTesting
import XCTest

/// « Envoyer à un agent », from the share sheet of another app, while ours is closed.
final class ShareTests: OutsideCase {
    private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")

    func testAnArticle() async throws {
        let word = String(newID().prefix(6)), other = try await otherDevice()
        try launchPaired()
        app.terminate()
        let shared = try shareAnArticle(word)
        // The agent answers, and our app is still closed.
        let conversation = try await conversation(of: other, "lu \(word)")
        try await answered(other, conversation, "lu \(word)")
        XCTAssertEqual(app.state, .notRunning)
        try await isThereOnce(other, conversation) { $0.shared == shared && $0.text == "SAY lu \(word)" }
        // The app finds nothing left to send.
        relaunch(page: "suba://conversation/\(conversation)")
        waitFor("lu \(word)")
        try await isThereOnce(other, conversation) { $0.shared == shared }
    }

    func testWithoutANetwork() async throws {
        let word = String(newID().prefix(6)), other = try await otherDevice(), proxy = try await Proxy(to: server.port)
        try launchPaired(port: proxy.port)
        app.terminate()
        proxy.close()
        let shared = try shareAnArticle(word)
        try need(safari.staticTexts["Pas de connexion"], "what happens to the message", 15)
        try shoot("share-waiting")
        safari.buttons["OK"].tap()
        try await proxy.open()
        // iOS has it, and the app too.
        relaunch()
        let conversation = try await conversation(of: other, "lu \(word)")
        try await answered(other, conversation, "lu \(word)")
        relaunch(page: "suba://conversation/\(conversation)")
        waitFor("lu \(word)")
        try await isThereOnce(other, conversation) { $0.shared == shared }
    }

    /// From Safari, with a word for the agent. Returns what goes with it.
    private func shareAnArticle(_ word: String) throws -> String {
        let listener = try serve("<!doctype html><meta charset=utf-8><title>Article \(word)</title><p>Bonjour \(word)")
        defer { listener.cancel() }
        let address = "http://127.0.0.1:\(try XCTUnwrap(listener.port).rawValue)/article"
        safari.launch()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: address)))
        try need(safari.staticTexts["Bonjour \(word)"], "the page", 15)
        try need(safari.buttons["MoreMenuButton"], "the menu of the page").tap()
        try need(safari.buttons["Partager"].firstMatch, "« Partager »").tap()
        try openSuba(from: safari)
        let shared = "Article \(word)\n\(address)", words = safari.descendants(matching: .any)["words"].firstMatch
        XCTAssert(safari.staticTexts[shared].exists)
        words.tap()
        words.typeText("SAY lu \(word)")
        try shoot("share-article")
        safari.buttons["Envoyer"].tap()
        XCTAssert(words.waitForNonExistence(timeout: 15))
        return shared
    }

    /// A picture of the library leaves lighter than it is there.
    func testAPhoto() async throws {
        let word = String(newID().prefix(6)), other = try await otherDevice(), photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        try launchPaired()
        app.terminate()
        photos.launch()
        // Its first opening ever.
        let welcome = photos.buttons["Continuer"].firstMatch, refuse = springboard.alerts.buttons["Refuser"]
        if welcome.waitForExistence(timeout: 3) { welcome.tap() }
        if refuse.waitForExistence(timeout: 3) { refuse.tap() }
        // It opens again on the photo of the last time.
        let share = photos.buttons["Partager"].firstMatch
        if !share.waitForExistence(timeout: 3) { try need(photos.images["PXGGridLayout-Info"].firstMatch, "a photo").tap() }
        try need(share, "« Partager »").tap()
        try openSuba(from: photos)
        let words = photos.descendants(matching: .any)["words"].firstMatch
        words.tap()
        words.typeText("SAY vu \(word)")
        try shoot("share-photo")
        photos.buttons["Envoyer"].tap()
        let conversation = try await conversation(of: other, "vu \(word)")
        try await answered(other, conversation, "/IMG_")  // its path, which the trial agent repeats
        let sent = try await other.messages(conversation, around: 1).first, file = try XCTUnwrap(sent?.files.first)
        XCTAssertEqual(file.mime, "image/jpeg")
        XCTAssertEqual(max(file.info.width ?? 0, file.info.height ?? 0), 2048)
        XCTAssertEqual(app.state, .notRunning)
    }

    /// 200 MB from Fichiers. The network goes away twice, and the app is killed while it sends the rest.
    func testABigFile() async throws {
        let word = String(newID().prefix(6)), name = "Film \(word).bin", other = try await otherDevice()
        let proxy = try await Proxy(to: server.port), files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        try launchPaired(port: proxy.port)
        startConversation()
        write("SAY prêt \(word)")
        waitFor("prêt \(word)")
        let conversation = try await conversation(of: other, "prêt \(word)")
        app.terminate()

        files.launch()
        let original = try onThisPhone().appending(path: name)
        defer { try? FileManager.default.removeItem(at: original) }
        let digest = try Self.fill(original, megabytes: 200)
        try need(files.tabBars.buttons["Explorer"], "« Explorer »").tap()
        let place = files.cells["DOC.sidebar.item.Sur mon iPhone"].firstMatch
        if place.waitForExistence(timeout: 5) { place.tap() }
        let icon = files.cells.matching(NSPredicate(format: "label CONTAINS %@ OR identifier CONTAINS %@", word, word)).firstMatch
        try need(icon, "the file, in Fichiers").press(forDuration: 1.2)
        try need(files.buttons["Partager"].firstMatch, "« Partager »").tap()
        try openSuba(from: files)
        try need(files.buttons.matching(NSPredicate(format: "label CONTAINS %@", word)).element(boundBy: 0), "the conversation").tap()
        let send = files.buttons["Envoyer"]
        let isReady = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: send)
        await fulfillment(of: [isReady], timeout: 60)
        try shoot("share-file")
        send.tap()

        // The extension is gone, the app is closed, and iOS sends the parts. The network goes away in the middle of it.
        let store = server.folder.appending(path: "suba/files")
        func parts() -> URL? {
            let folders = (try? FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)) ?? []
            return folders.map { $0.appending(path: ".partial") }.first { FileManager.default.fileExists(atPath: $0.path) }
        }
        try await until("the first part") { parts() != nil }
        proxy.stall(true)
        XCTAssertEqual(app.state, .notRunning)
        let partial = try XCTUnwrap(parts(), "it was over already"), received = partial.deletingLastPathComponent().appending(path: name)
        func size() -> Int { (try? partial.resourceValues(forKeys: [.fileAllocatedSizeKey]).fileAllocatedSize) ?? 0 }
        // The app takes the rest over, and is killed on its way.
        relaunch()
        let before = size()
        proxy.stall(false)
        proxy.cut()
        try await until("a part from the app") { size() > before || !FileManager.default.fileExists(atPath: partial.path) }
        proxy.stall(true)
        XCTAssert(FileManager.default.fileExists(atPath: partial.path), "it was over before the app was killed")
        app.terminate()
        proxy.stall(false)
        proxy.cut()
        relaunch(page: "suba://conversation/\(conversation)")
        try await until("the whole file", seconds: 90) { FileManager.default.fileExists(atPath: received.path) }
        XCTAssertEqual(try Self.digest(received), digest)
        try await isThereOnce(other, conversation) { $0.files.map(\.name) == [name] }
    }

    /// Where Fichiers keeps what is « Sur mon iPhone ».
    private func onThisPhone() throws -> URL {
        let device = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"])
        let groups = URL(filePath: device).appending(path: "Containers/Shared/AppGroup")
        for group in try FileManager.default.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil) {
            let about = group.appending(path: ".com.apple.mobile_container_manager.metadata.plist")
            if NSDictionary(contentsOf: about)?["MCMMetadataIdentifier"] as? String == "group.com.apple.FileProvider.LocalStorage" {
                return group.appending(path: "File Provider Storage")
            }
        }
        throw Missing(description: "the folder of Fichiers")
    }

    /// No two parts of it are the same.
    private static func fill(_ url: URL, megabytes: Int) throws -> SHA256Digest {
        try Data().write(to: url)
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        var hash = SHA256()
        for _ in 0..<megabytes {
            let bytes = Data((0..<1 << 17).flatMap { _ in withUnsafeBytes(of: UInt64.random(in: .min ... .max), Array.init) })
            hash.update(data: bytes)
            try output.write(contentsOf: bytes)
        }
        return hash.finalize()
    }

    private static func digest(_ url: URL) throws -> SHA256Digest {
        SHA256.hash(data: try Data(contentsOf: url, options: .alwaysMapped))
    }

    // MARK: What the server has

    private func until(_ what: String, seconds: Int = 20, _ isTrue: () async throws -> Bool) async throws {
        for _ in 0..<seconds * 50 {
            if try await isTrue() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Missing(description: what)
    }

    private func conversation(of api: API, _ words: String) async throws -> String {
        var found: String?
        try await until("« \(words) », on the server") {
            found = try await api.search(words).first?.conversation
            return found != nil
        }
        return found!
    }

    private func answered(_ api: API, _ conversation: String, _ words: String) async throws {
        try await until("an answer") {
            try await api.messages(conversation, around: 1).contains { $0.role == .agent && $0.status == .done && $0.text.contains(words) }
        }
    }

    private func isThereOnce(_ api: API, _ conversation: String, _ isIt: (Message) -> Bool) async throws {
        let count = try await api.messages(conversation, around: 1).filter { $0.role == .user && isIt($0) }.count
        XCTAssertEqual(count, 1)
    }

    private func openSuba(from source: XCUIApplication) throws {
        try need(source.cells["Suba"].firstMatch, "Suba, in the share sheet").tap()
        try need(source.buttons["Envoyer"], "our own sheet")
    }

    /// The same page for whoever asks.
    private func serve(_ page: String) throws -> NWListener {
        let listener = try NWListener(using: .tcp), answer = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8)
        let ready = expectation(description: "a page to share")
        listener.stateUpdateHandler = { if $0 == .ready { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { _, _, _, _ in
                connection.send(content: answer, isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: .global())
        wait(for: [ready], timeout: 5)
        return listener
    }
}
