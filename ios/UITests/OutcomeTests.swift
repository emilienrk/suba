import SubaCore
import SubaTesting
import XCTest

/// A turn that ends badly, what can be done about it, and who answers the next one.
final class OutcomeTests: TrialCase {
    private var other: API!
    private let number = Int.random(in: 0..<1_000_000)

    override func setUp() async throws {
        try await super.setUp()
        try server.set(mode: "ok")
        other = try await otherDevice()
    }

    func testChooseTheEngine() async throws {
        try launchPaired()
        startConversation()
        XCTAssertEqual(engine.value as? String, "Claude")
        choose("Opus 5.5")
        choose("Moyen", in: "Effort")
        XCTAssertEqual(engine.value as? String, "Opus 5.5")
        write("SAY premier \(number)")
        waitFor("premier \(number)")
        let conversation = try await conversation(of: "premier \(number)")
        let arguments = try arguments(ofTurn: "SAY premier \(number)")
        XCTAssertEqual(value(of: "--model", arguments), "opus")
        XCTAssertEqual(value(of: "--effort", arguments), "medium")

        choose("Codex", in: "Moteur")
        XCTAssertEqual(engine.value as? String, "Codex")
        write("SAY deuxième \(number)")
        waitFor("deuxième \(number)")
        choose("Comme l’agent")
        XCTAssertEqual(engine.value as? String, "Claude")
        write("SAY troisième \(number)")
        waitFor("troisième \(number)")
        try shoot("engine")
        let answers = try await other.messages(conversation, around: 1).filter { $0.role == .agent }
        XCTAssertEqual(answers.map(\.backend), ["claude", "codex", "claude"])
        XCTAssertNil(value(of: "--model", try self.arguments(ofTurn: "SAY troisième \(number)")))
        XCTAssertEqual(engine.value as? String, "claude-test", "the answer said which model it was")
    }

    /// Three at once: to stop one leaves the others at work, and it goes on where it was.
    func testStopOneOfThree() async throws {
        let others = [try await start("HOLD un\(number)"), try await start("HOLD deux\(number)")]
        try launchPaired()
        startConversation()
        write("HOLD trois\(number)")
        XCTAssert(app.buttons["stop"].waitForExistence(timeout: 10))
        try shoot("stop")
        // Something can still be said to it.
        let field = app.descendants(matching: .any)["field"].firstMatch
        field.tap()
        field.typeText("a")
        XCTAssert(app.buttons["send"].waitForExistence(timeout: 5) && !app.buttons["stop"].exists)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssert(app.buttons["stop"].waitForExistence(timeout: 5))
        app.buttons["stop"].tap()
        XCTAssert(button("Reprendre").waitForExistence(timeout: 10))
        try shoot("stopped")
        for conversation in others { try await expect(.running, in: conversation) }
        for name in ["un", "deux", "trois"] { try server.release("\(name)\(number)") }
        for conversation in others { try await expect(.done, in: conversation) }

        button("Reprendre").tap()
        XCTAssert(button("Reprendre").waitForNonExistence(timeout: 10))
        try await expect(.done, in: conversation(of: "HOLD trois\(number)"))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testQuota() async throws {
        try failClaude(["s/\"status\": \"allowed\"/\"status\": \"rejected\", \"resetsAt\": \(Int(Date.now.timeIntervalSince1970) + 7_200)/"])
        try launchPaired()
        startConversation()
        write("SAY quota \(number)")
        let time = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reprend à'")).firstMatch
        XCTAssert(time.waitForExistence(timeout: 15))
        XCTAssert(button("Continuer avec Codex").waitForExistence(timeout: 15))
        try shoot("quota")
        button("Annuler").tap()
        XCTAssert(time.waitForNonExistence(timeout: 10))
        XCTAssert(button("Relancer").exists)
        button("Continuer avec Codex").tap()
        waitFor("quota \(number)")
        XCTAssertEqual(engine.value as? String, "Codex")
    }

    func testSignedOut() async throws {
        try failClaude(["s/You.ve hit your session limit/Not logged in. Please run \\/login/"])
        try launchPaired()
        startConversation()
        write("SAY connexion \(number)")
        XCTAssert(button("Reconnecter").waitForExistence(timeout: 15))
        try shoot("signed-out")
        button("Reconnecter").tap()
        XCTAssert(app.navigationBars["Connecter Claude"].waitForExistence(timeout: 10))
        app.buttons["Fermer"].firstMatch.tap()
        XCTAssert(app.navigationBars["Connecter Claude"].waitForNonExistence(timeout: 5))
        try shoot("after-login")
        try server.set(mode: "ok")
        button("Relancer").tap()
        waitFor("connexion \(number)")
    }

    /// The four places are taken: the message waits, and can be taken back.
    func testTakeBack() async throws {
        let names = (1...4).map { "place\($0)-\(number)" }
        var works: [String] = []
        for name in names { works.append(try await start("HOLD \(name)")) }
        for work in works { try await expect(.running, in: work) }
        try launchPaired()
        startConversation()
        write("SAY repris \(number)")
        let bubble = app.scrollViews["messages"].staticTexts["SAY repris \(number)"].firstMatch  // the title says it too
        await fulfillment(of: [expectation(for: NSPredicate(format: "value == 'En attente'"), evaluatedWith: bubble)], timeout: 10)
        bubble.press(forDuration: 1)
        XCTAssert(app.buttons["Supprimer"].waitForExistence(timeout: 5))
        try shoot("take-back")
        app.buttons["Supprimer"].tap()
        XCTAssert(bubble.waitForNonExistence(timeout: 10))
        for name in names { try server.release(name) }
        for work in works { try await expect(.done, in: work) }
        XCTAssertFalse(text("repris \(number)").exists)
    }

    // MARK: The screen

    private var engine: XCUIElement { app.buttons["engine"] }

    private func button(_ label: String) -> XCUIElement { app.buttons[label].firstMatch }

    /// In the menu above the field, or in one of its own menus.
    private func choose(_ choice: String, in menu: String? = nil) {
        engine.tap()
        if let menu {
            let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", menu)).firstMatch
            XCTAssert(entry.waitForExistence(timeout: 15), "\(menu) is not in the menu")
            entry.tap()
        }
        XCTAssert(button(choice).waitForExistence(timeout: 15), "\(choice) is not in the menu")
        try? shoot("engine-menu-\(menu ?? "")")
        button(choice).tap()
        XCTAssert(button(choice).waitForNonExistence(timeout: 5))
    }

    // MARK: The server

    private func start(_ text: String) async throws -> String {
        let id = newID()
        _ = try await other.sendIncognito(OutgoingMessage(text: text), to: id)
        return id
    }

    private func conversation(of words: String) async throws -> String {
        let found = try await other.search(words)
        return try XCTUnwrap(found.first).conversation
    }

    /// The last answer comes to this.
    private func expect(_ status: Message.Status, in conversation: String) async throws {
        var last: Message.Status?
        for _ in 0..<100 where last != status {
            last = try await other.messages(conversation, around: 1).last { $0.role == .agent }?.status
            if last != status { try await Task.sleep(for: .milliseconds(100)) }
        }
        XCTAssertEqual(last, status)
    }

    /// Claude fails, and `sed` changes what the fake one says of it.
    private func failClaude(_ edits: [String]) throws {
        let script = server.folder.appending(path: "fakes/claude")
        let lines = try String(contentsOf: script, encoding: .utf8).split(separator: "\n")
        let run = try XCTUnwrap(lines.first { $0.hasPrefix("exec ") }).dropFirst("exec ".count)
        let sed = edits.map { "-e '\($0)'" }.joined(separator: " ")
        try """
        #!/bin/sh
        if [ "$(cat "$FAKE_DIR/claude.mode")" = quota ]; then \(run) | sed -l \(sed); exit; fi
        exec \(run)
        """.write(to: script, atomically: false, encoding: .utf8)
        try server.set(mode: "quota")
    }

    /// How Claude was called for this message.
    private func arguments(ofTurn prompt: String) throws -> [String] {
        let calls = try String(contentsOf: server.folder.appending(path: "fakes/calls.jsonl"), encoding: .utf8)
        let call = try calls.split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .last { $0["agent"] as? String == "claude" && ($0["prompt"] as? String)?.hasSuffix(prompt) == true }
        return try XCTUnwrap(call?["args"] as? [String], "no call of Claude for « \(prompt) »")
    }

    private func value(of option: String, _ arguments: [String]) -> String? {
        guard let place = arguments.firstIndex(of: option), place + 1 < arguments.count else { return nil }
        return arguments[place + 1]
    }
}
