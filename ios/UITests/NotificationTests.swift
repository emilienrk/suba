import SQLite3
import SubaCore
import SubaTesting
import XCTest

/// What is done without opening the app. The trial server needs an Apple that pushes to this simulator: see `apple.py`.
final class NotificationTests: OutsideCase {
    private var other: API!
    /// The network of the app.
    private var proxy: Proxy!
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
    private func say(_ text: String, in title: String) async throws -> String {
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

    private func messages(_ conversation: String) async throws -> [Message] {
        try await other.messages(conversation, around: 100)
    }

    @discardableResult
    private func message(_ conversation: String, _ what: String = "a message", _ isIt: (Message) -> Bool) async throws -> Message {
        for _ in 0..<200 {
            if let found = try await messages(conversation).last(where: isIt) { return found }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("\(what) never came in \(conversation): \(try await messages(conversation).map { "\($0.role) \($0.status) \($0.text)" })")
        throw CancellationError()
    }

    private static let question = #"TOOL ask_user {"question": "La place est libérée. Je relance la sauvegarde quand ?", "options": ["Maintenant", "Cette nuit", "Jamais"]}"#

    // MARK: What iOS shows

    private func banner(_ words: String) -> XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'NotificationShortLookView' AND label CONTAINS %@", words)).firstMatch
    }

    private func unfold(_ words: String) throws {
        try need(banner(words), "a notification with « \(words) »", 15).press(forDuration: 0.8)
    }

    private func press(_ button: String) throws {
        try need(springboard.buttons[button].firstMatch, "the button « \(button) »").tap()
    }

    /// The keyboard of a notification that is unfolded.
    private func reply(_ text: String) throws {
        let field = springboard.textViews.matching(NSPredicate(format: "placeholderValue == 'Message'")).firstMatch
        // Our own view opens the keyboard at once, iOS's does not.
        if !field.waitForExistence(timeout: 2) { try press("Répondre") }
        try need(field, "the field").typeText(text)
        try press("Envoyer")
    }

    private func leave(closed: Bool = false) {
        XCUIDevice.shared.press(.home)
        if closed { app.terminate() }
    }

    private var isOpen: Bool { app.state == .runningForeground }

    // MARK: The buttons

    func testAnOptionWithTheAppClosed() async throws {
        leave(closed: true)
        let conversation = try await say(Self.question, in: "Sauvegarde du homelab")
        try unfold("La place est libérée")
        try await Task.sleep(for: .seconds(1))
        try shoot("question")
        try press("Cette nuit")
        try await message(conversation, "the answer") { $0.text == "Cette nuit" }
        XCTAssertFalse(isOpen)
    }

    func testAnOptionWithTheAppOpen() async throws {
        app.navigationBars.buttons.firstMatch.tap()
        let conversation = try await say(Self.question, in: "Sauvegarde du homelab")
        try unfold("La place est libérée")
        try press("Jamais")
        try await message(conversation, "the answer") { $0.text == "Jamais" }
        XCTAssert(isOpen)
    }

    func testWordsForAQuestionWithTheAppInTheBackground() async throws {
        leave()
        let conversation = try await say(Self.question, in: "Sauvegarde du homelab")
        try unfold("La place est libérée")
        try reply("Demain matin")
        let answer = try await message(conversation, "the answer") { $0.text == "Demain matin" }
        XCTAssertEqual(answer.blocks.first?.answer, .text("Demain matin"))
        XCTAssertFalse(isOpen)
    }

    func testReplyToAnAnswer() async throws {
        for closed in [false, true] {
            leave(closed: closed)
            let word = "mandarine\(Int.random(in: 0..<1_000_000))", conversation = try await say("SAY \(word)", in: "Dîner de samedi")
            try unfold(word)
            XCTAssert(springboard.buttons["Marquer comme lu"].waitForExistence(timeout: 5))
            try shoot("answer")
            try reply("SAY bien reçu")
            try await message(conversation, "the second answer") { $0.role == .agent && $0.status == .done && $0.text == "bien reçu" }
            let sent = try await messages(conversation).filter { $0.text == "SAY bien reçu" }
            XCTAssertEqual(sent.count, 1)
            XCTAssertFalse(isOpen)
        }
    }

    func testMarkAsRead() async throws {
        leave(closed: true)
        let word = "mandarine\(Int.random(in: 0..<1_000_000))", conversation = try await say("SAY \(word)", in: "Dîner de samedi")
        try unfold(word)
        try press("Marquer comme lu")
        try await isRead(conversation)
        XCTAssertFalse(isOpen)
    }

    private func isRead(_ conversation: String) async throws {
        for _ in 0..<100 {
            if try ask("SELECT read_through >= (SELECT max(position) FROM messages WHERE conversation_id = c.id) FROM conversations c WHERE id = ?",
                       conversation) == 1 { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("\(conversation) is not read")
    }

    /// The API does not give a conversation alone, but a simulator reads the files of the Mac.
    private func ask(_ sql: String, _ value: String) throws -> Int32 {
        var database: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(database) }
        sqlite3_open_v2(server.database.path(percentEncoded: false), &database, SQLITE_OPEN_READONLY, nil)
        sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        let bytes = Array(value.utf8CString)
        return bytes.withUnsafeBufferPointer { text in
            sqlite3_bind_text(statement, 1, text.baseAddress, -1, nil)
            return sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int(statement, 0) : 0
        }
    }

    func testRunAgain() async throws {
        leave(closed: true)
        try server.set(mode: "crash")
        let conversation = try await say("SAY ça remarche", in: "Quota")
        try unfold("panic")
        try server.set(mode: "ok")
        try press("Relancer")
        try await message(conversation, "the answer") { $0.status == .done && $0.text == "ça remarche" }
        XCTAssertFalse(isOpen)
    }

    private static let reminder = #"TOOL iphone {"action": "add_reminder", "title": "Acheter du café", "start": "2026-12-24T18:00", "list": "Courses"}"#

    private func allowPhone() async throws {
        var changes = AgentChanges()
        changes.phone = true
        try await other.changeAgent("assistant", changes)
    }

    func testRefuseWhatAnAgentAsksOfTheIPhone() async throws {
        try await allowPhone()
        leave(closed: true)
        let conversation = try await say(Self.reminder, in: "Courses de Noël")
        try unfold("Courses de Noël")
        XCTAssert(springboard.buttons["Ajouter"].waitForExistence(timeout: 5))
        XCTAssert(springboard.staticTexts["Ajouter le rappel « Acheter du café » ?"].exists)
        try shoot("phone")
        try press("Non")
        let answer = try await message(conversation, "the refusal") { $0.text == "The user refused." }
        XCTAssertEqual(answer.blocks.first?.answer, .refused)
        XCTAssertFalse(isOpen)
    }

    /// Until the calendar and the reminders are there, « Ajouter » sends to the app, and nothing is done.
    func testAgreeToWhatAnAgentAsks() async throws {
        try await allowPhone()
        leave(closed: true)
        let conversation = try await say(Self.reminder, in: "Courses de Noël")
        try unfold("Courses de Noël")
        try press("Ajouter")
        try need(banner("Ouvre la discussion pour répondre à cette demande."), "the notification", 15)
        try shoot("problem")
        let asked = try await message(conversation, "the request") { !$0.blocks.isEmpty }
        XCTAssertEqual(asked.blocks.first?.open, true)
    }

    // MARK: What is hidden, and what is on the screen

    /// What Apple received, one line each.
    private func sent() throws -> [String] {
        try String(contentsOf: server.folder.appending(path: "apple.jsonl"), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func testALockedConversation() async throws {
        FaceID.enroll()
        let word = "zanzibar\(Int.random(in: 0..<1_000_000))", conversation = try await say("SAY avant", in: word)
        try await message(conversation) { $0.text == "avant" && $0.role == .agent }
        // The app is closed before it hears that the conversation is locked: what it knows of it is old.
        app.terminate()
        let before = try sent().count
        try await other.changeConversations([conversation], ConversationChanges(locked: true))
        _ = try await other.sendIncognito(OutgoingMessage(text: "SAY \(word)"), to: conversation)
        let banner = try need(banner("Une réponse est prête."), "the notification", 15)
        try shoot("hidden")
        // Neither its words nor its title were given to Apple.
        let sent = try sent().dropFirst(before)
        XCTAssert(!sent.isEmpty && sent.allSatisfy { !$0.contains(word) && $0.contains("HIDDEN_ANSWER") }, "\(sent)")
        XCTAssertFalse(banner.label.contains(word))
        banner.tap()
        try need(app.buttons["unlock"], "the lock")
        XCTAssertFalse(text(word).exists)
        FaceID.match()
        waitFor(word)
    }

    func testTheConversationOnTheScreenSaysNothing() async throws {
        let shown = try await say("SAY un", in: "À l’écran")
        try await message(shown) { $0.text == "un" && $0.role == .agent }
        relaunch(page: "suba://conversation/\(shown)")
        waitFor("un")
        _ = try await other.sendIncognito(OutgoingMessage(text: "SAY deux"), to: shown)
        waitFor("deux")
        XCTAssertFalse(banner("À l’écran").waitForExistence(timeout: 3))
        // Another one shows, and opens.
        let word = "mandarine\(Int.random(in: 0..<1_000_000))"
        _ = try await say("SAY \(word)", in: "Ailleurs")
        try need(banner(word), "the notification", 10)
        try shoot("foreground")
        banner(word).tap()
        waitFor(word)
        XCTAssert(app.staticTexts["Ailleurs"].firstMatch.exists)
    }

    /// Reading a conversation takes its notifications away, and them only.
    func testReadingTakesAway() async throws {
        leave(closed: true)
        let words = (0..<2).map { _ in "mandarine\(Int.random(in: 0..<1_000_000))" }
        let first = try await say("SAY \(words[0])", in: "La première")
        try need(banner(words[0]), "the notification", 15)
        _ = try await say("SAY \(words[1])", in: "La seconde")
        try need(banner(words[1]), "the notification", 15)
        relaunch(page: "suba://conversation/\(first)")
        waitFor(words[0])
        try await isRead(first)
        leave()
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.01))
        top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)))
        try need(banner(words[1]), "the notification", 5)
        XCTAssertFalse(banner(words[0]).exists)
        XCUIDevice.shared.press(.home)
    }

    // MARK: Without a network

    func testAReplyWithoutANetwork() async throws {
        leave()
        let word = "mandarine\(Int.random(in: 0..<1_000_000))", conversation = try await say("SAY \(word)", in: "Dîner de samedi")
        try need(banner(word), "the notification", 15)
        proxy.close()
        try unfold(word)
        try reply("SAY hors ligne")
        try need(banner("Ta réponse n’est pas encore partie"), "the notification", 25)
        try shoot("waiting")
        try await proxy.open()
        // iOS sends it, and nobody opens the app.
        try await message(conversation, "the answer") { $0.role == .agent && $0.status == .done && $0.text == "hors ligne" }
        try await Task.sleep(for: .seconds(2))
        let sent = try await messages(conversation).filter { $0.text == "SAY hors ligne" }
        XCTAssertEqual(sent.count, 1)
        XCTAssertFalse(isOpen)
    }
}
