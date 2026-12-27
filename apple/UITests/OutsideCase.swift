import SubaCore
import SubaTesting
import XCTest

/// What happens out of the app: SpringBoard shows it.
class OutsideCase: TrialCase {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    struct Missing: Error, CustomStringConvertible {
        let description: String
    }

    /// Once it is installed again, iOS starts an app that has a Live Activity by itself: the first `launch` may then get this one,
    /// without its arguments.
    private static var isStarted = false

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = true
        guard !Self.isStarted else { return }
        app.launch()
        app.terminate()
        Self.isStarted = true
    }

    /// Opens it again as it was left, with other arguments.
    func reopen(_ arguments: [String] = []) {
        app.terminate()
        app.launchArguments = Self.onTheList + arguments
        app.launch()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 15))
    }

    /// Throws when it does not come. A tap on what is not there would never end, in a test that is `async`.
    @discardableResult
    func need(_ element: XCUIElement, _ what: String, _ timeout: TimeInterval = 10) throws -> XCUIElement {
        guard element.waitForExistence(timeout: timeout) else {
            try? shoot("missing")
            throw Missing(description: "missing: \(what)")
        }
        return element
    }

    /// Where Fichiers keeps what is « Sur mon iPhone ».
    func onThisPhone() throws -> URL {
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
}

/// What is done with a notification. The trial server needs an Apple that pushes to this simulator: see `apple.py`.
class NoticeCase: OutsideCase {
    private(set) var other: API!
    /// The network of the app.
    private(set) var proxy: Proxy!
    /// A question that nobody answered keeps one of the four places of the agents.
    private var started: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(FileManager.default.fileExists(atPath: server.folder.appending(path: "apple.jsonl").path), "no Apple: see apple.py")
        other = try await otherDevice()
        // The iPhones of the other tests, which are this one: each notification would come once for each.
        for device in try await other.devices() where device.id != other.pairing.device { try await other.removeDevice(device.id) }
        proxy = try await Proxy(to: server.port)
        try launchPaired(port: proxy.port)
        startConversation()
        write("SAY premier")
        waitFor("premier")
        // The server has the token of this iPhone.
        for _ in 0..<50 {
            if try await other.devices().contains(where: \.push) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("the token was not sent")
    }

    override func tearDown() async throws {
        for conversation in started { try? await other.stop(conversation) }
        try server?.set(mode: "ok")
        try await super.tearDown()
    }

    // MARK: What the server says

    /// From another device, in a conversation with this title. Returns its id.
    func say(_ text: String, in title: String) async throws -> String {
        let conversation = newID(), silence = server.folder.appending(path: "apple.off")
        started.append(conversation)
        let mode = (try? String(contentsOf: server.folder.appending(path: "fakes/claude.mode"), encoding: .utf8)) ?? "ok"
        try server.set(mode: "ok")
        try Data().write(to: silence)
        _ = try await other.sendIncognito(OutgoingMessage(text: "SAY d’accord"), to: conversation)
        _ = try await message(conversation) { $0.status == .done && $0.role == .agent }
        try FileManager.default.removeItem(at: silence)
        try server.set(mode: mode)
        try await other.changeConversations([conversation], ConversationChanges(title: title))
        _ = try await other.sendIncognito(OutgoingMessage(text: text), to: conversation)
        return conversation
    }

    func messages(_ conversation: String) async throws -> [Message] {
        try await other.messages(conversation, around: 100)
    }

    @discardableResult
    func message(_ conversation: String, _ what: String = "a message", _ isIt: (Message) -> Bool) async throws -> Message {
        for _ in 0..<200 {
            if let found = try await messages(conversation).last(where: isIt) { return found }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("\(what) never came in \(conversation): \(try await messages(conversation).map { "\($0.role) \($0.status) \($0.text)" })")
        throw CancellationError()
    }

    // MARK: What iOS shows

    func banner(_ words: String) -> XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'NotificationShortLookView' AND label CONTAINS %@", words)).firstMatch
    }

    func unfold(_ words: String) throws {
        try need(banner(words), "a notification with « \(words) »", 15).press(forDuration: 0.8)
    }

    func press(_ button: String) throws {
        try need(springboard.buttons[button].firstMatch, "the button « \(button) »").tap()
    }

    /// The keyboard of a notification that is unfolded.
    func reply(_ text: String) throws {
        let field = springboard.textViews.matching(NSPredicate(format: "placeholderValue == 'Message'")).firstMatch
        // Our own view opens the keyboard at once, iOS's does not.
        if !field.waitForExistence(timeout: 2) { try press("Répondre") }
        try need(field, "the field").typeText(text)
        try press("Envoyer")
    }

    func leave(closed: Bool = false) {
        XCUIDevice.shared.press(.home)
        if closed { app.terminate() }
    }

    var isOpen: Bool { app.state == .runningForeground }

    func allowPhone() async throws {
        var changes = AgentChanges()
        changes.phone = true
        try await other.changeAgent("assistant", changes)
    }
}
