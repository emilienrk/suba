import SQLite3
import SubaCore
import SubaTesting
import XCTest

/// What is done without opening the app.
final class NotificationTests: NoticeCase {
    private static let question = #"TOOL ask_user {"question": "La place est libérée. Je relance la sauvegarde quand ?", "options": ["Maintenant", "Cette nuit", "Jamais"]}"#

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

    /// It says that the agent asks, never what: only the app shows all of it, and only there can it be approved.
    func testRefuseWhatAnAgentWouldDoToSuba() async throws {
        func right(_ isOn: Bool) -> AgentChanges {
            var changes = AgentChanges()
            changes.suba = isOn
            return changes
        }
        try await other.changeAgent("assistant", right(true))
        leave(closed: true)
        let conversation = try await say(#"TOOL agents {"action": "create", "name": "Zanzibar"}"#, in: "Un agent de plus")
        try unfold("L’agent demande ton accord.")
        XCTAssertFalse(springboard.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Zanzibar'")).firstMatch.exists)
        try shoot("approval-notification")
        try press("Non")
        let answer = try await message(conversation, "the refusal") { $0.role == .agent && $0.text.hasPrefix("The user refused") }
        XCTAssertEqual(answer.blocks.first?.answer, .refused)
        XCTAssertFalse(isOpen)
        try await other.changeAgent("assistant", right(false))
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
        // Neither its words nor its title were given to Apple. The widget is only told to ask the server.
        let sent = try sent().dropFirst(before).filter { !$0.contains(#"{"aps": {"content-changed": true}}"#) }
        XCTAssert(!sent.isEmpty && sent.allSatisfy { !$0.contains(word) && $0.contains("HIDDEN_ANSWER") }, "\(sent)")
        XCTAssertFalse(banner.label.contains(word))
        banner.tap()
        try need(app.buttons["unlock"], "the lock")
        XCTAssertFalse(text(word).exists)
        showFace(toRead: word)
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
        XCTAssert(app.navigationBars.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Ailleurs'")).firstMatch.exists)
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
        openNotifications()
        try need(banner(words[1]), "the notification", 5)
        XCTAssertFalse(banner(words[0]).exists)
        XCUIDevice.shared.press(.home)
    }

    private func openNotifications() {
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.01))
        top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)))
    }

    /// What another device puts away or deletes leaves this one as soon as the app works for a moment, without anybody opening it.
    /// The server wakes it for that, but `simctl` cannot: here, the button of another notification does.
    func testWhatIsDoneElsewhereTakesAway() async throws {
        leave()
        let words = (0..<3).map { _ in "mandarine\(Int.random(in: 0..<1_000_000))" }
        var conversations: [String] = []
        for (word, title) in zip(words, ["La première", "La deuxième", "La troisième"]) {
            conversations.append(try await say("SAY \(word)", in: title))
            try need(banner(word), "the notification", 15)
            guard conversations.count == 2 else { continue }
            try await other.changeConversations([conversations[0]], ConversationChanges(archived: true))
            try await other.deleteConversations([conversations[1]])
        }
        try unfold(words[2])
        try press("Marquer comme lu")
        try await isRead(conversations[2])
        XCTAssertFalse(isOpen)
        openNotifications()
        try await Task.sleep(for: .seconds(1))
        try shoot("done-elsewhere")
        XCTAssertFalse(words.contains { banner($0).exists })
        XCUIDevice.shared.press(.home)
        // Apple was asked to wake it, and never with something to show.
        let silent = try sent().filter { $0.contains("content-available") }
        XCTAssert(!silent.isEmpty && silent.allSatisfy { !$0.contains("alert\": {") && !$0.contains("sound") }, "\(silent)")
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

    /// Over the runs of its task, which are there again when going back.
    func testTheAnswerOfATask() async throws {
        app.navigationBars.buttons.firstMatch.tap()
        let word = "mandarine\(unique)", name = "Résumé \(unique)"
        _ = try await other.sendIncognito(OutgoingMessage(
            text: #"TOOL task {"action": "create", "name": "\#(name)", "schedule": "0 8 * * 1-5", "prompt": "SAY \#(word)", "ring": true}"#), to: newID())
        app.tabBars.buttons["Tâches"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier == 'task' AND label CONTAINS %@", name)).firstMatch
        try need(card, "the task").press(forDuration: 0.8)
        try need(app.buttons["Lancer maintenant"].firstMatch, "the menu").tap()
        try need(banner(word), "the notification", 15)
        card.tap()
        let run = app.buttons["run"].firstMatch
        try need(run, "the runs")
        banner(word).tap()
        try need(field, "the conversation")
        waitFor(word)
        app.navigationBars.buttons.firstMatch.tap()
        try need(run, "the runs, again")
        app.navigationBars.buttons.firstMatch.tap()
        try need(card, "the tasks").press(forDuration: 0.8)
        try need(app.buttons["Supprimer"].firstMatch, "the menu").tap()
        try need(app.staticTexts["Ses discussions restent."], "the question")
        app.buttons["Supprimer"].firstMatch.tap()
        XCTAssert(card.waitForNonExistence(timeout: 10))
    }

    /// The app is not there any more: it opens on its first tab, with the run over the list.
    func testTheAnswerOfATaskWithTheAppClosed() async throws {
        let word = "mirabelle\(unique)", name = "Veille \(unique)"
        app.navigationBars.buttons.firstMatch.tap()
        _ = try await other.sendIncognito(OutgoingMessage(
            text: #"TOOL task {"action": "create", "name": "\#(name)", "schedule": "0 8 * * 1-5", "prompt": "HOLD \#(word)", "ring": true}"#), to: newID())
        app.tabBars.buttons["Tâches"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier == 'task' AND label CONTAINS %@", name)).firstMatch
        try need(card, "the task").press(forDuration: 0.8)
        try need(app.buttons["Lancer maintenant"].firstMatch, "the menu").tap()
        leave(closed: true)
        try server.release(word)
        try need(banner(name), "the notification", 20)
        try shoot("notice-run")
        banner(name).tap()
        XCTAssert(app.wait(for: .runningForeground, timeout: 10))
        try need(field, "the conversation", 15)
        waitFor("HELD \(word)")
        try shoot("notice-run-open")
        app.navigationBars.buttons.firstMatch.tap()
        try need(app.buttons["Nouvelle discussion"], "the list")
        app.tabBars.buttons["Tâches"].tap()
        try need(card, "the tasks").press(forDuration: 0.8)
        try need(app.buttons["Supprimer"].firstMatch, "the menu").tap()
        try need(app.staticTexts["Ses discussions restent."], "the question")
        app.buttons["Supprimer"].firstMatch.tap()
        XCTAssert(card.waitForNonExistence(timeout: 10))
    }
}
