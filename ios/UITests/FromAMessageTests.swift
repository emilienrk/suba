import SubaCore
import SubaTesting
import XCTest

/// To read a message again, quote it, find it, and start again from it.
final class FromAMessageTests: TrialCase {
    private var other: API!
    private let number = Int.random(in: 0..<1_000_000)

    override func setUp() async throws {
        try await super.setUp()
        try server.set(mode: "ok")
        other = try await otherDevice()
    }

    func testQuote() async throws {
        let conversation = try await conversation(["SAY **Le disque** est plein.\\n\\nVide la corbeille."])
        try open(conversation)
        press(text("Vide la corbeille."), "Sélectionner le texte")
        let words = app.textViews["selectable"]
        XCTAssert(words.waitForExistence(timeout: 5))
        XCTAssertEqual(words.value as? String, "Le disque est plein.\n\nVide la corbeille.")
        XCTAssertFalse(app.navigationBars.buttons["Citer"].isEnabled)
        words.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: 24)).doubleTap()
        let quote = app.navigationBars.buttons["Citer"]
        await fulfillment(of: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: quote)], timeout: 5)
        try shoot("select")
        quote.tap()
        XCTAssert(words.waitForNonExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "> disque\n\n")
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("pourquoi ?")
        try shoot("quoted")
        app.buttons["send"].tap()
        XCTAssert(bubble("> disque\n\npourquoi ?").waitForExistence(timeout: 10))
    }

    /// Its first message is not among the last forty, which are all that the iPhone has.
    func testSearchInside() async throws {
        let conversation = try await conversation(["SAY aiguille-\(number)"] + (1...24).map { "SAY foin \($0)" })
        _ = try await self.conversation(["SAY aiguille-\(number) ailleurs"])
        try open(conversation)
        waitFor("foin 24")
        app.navigationBars.buttons.matching(NSPredicate(format: "label ENDSWITH 'Menu d’actions'")).firstMatch.tap()
        let entry = app.buttons["Rechercher dans la discussion"]
        XCTAssert(entry.waitForExistence(timeout: 5))
        try shoot("title-menu")
        entry.tap()
        let search = app.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 5))
        search.typeText("aiguille \(number)")
        let results = app.buttons.matching(identifier: "result")
        XCTAssert(results.element(boundBy: 1).waitForExistence(timeout: 10), "the question and its answer")
        XCTAssertEqual(results.count, 2)
        try shoot("search-inside")
        results.element(boundBy: 0).tap()
        XCTAssert(search.waitForNonExistence(timeout: 5))
        XCTAssert(bubble("SAY aiguille-\(number)").waitForExistence(timeout: 10))
        XCTAssert(bubble("SAY aiguille-\(number)").isHittable)
    }

    func testRenameAndHandOver() async throws {
        var changes = AgentChanges()
        (changes.name, changes.description, changes.backend) = ("Coach \(number)", "", "claude")
        let coach = try await other.addAgent(changes)
        let conversation = try await conversation(["SAY titre \(number)"])
        try open(conversation)
        waitFor("titre \(number)")
        let title = app.navigationBars.buttons.matching(NSPredicate(format: "label ENDSWITH 'Menu d’actions'")).firstMatch
        title.tap()
        XCTAssert(app.buttons["Renommer"].waitForExistence(timeout: 5))
        try shoot("title-menu")
        app.buttons["Renommer"].tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 5))
        name.typeText(" bis")
        app.alerts.buttons["Renommer"].tap()
        XCTAssert(app.navigationBars.buttons.matching(NSPredicate(format: "label CONTAINS ' bis'")).firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.matching(NSPredicate(format: "label CONTAINS ' bis'")).firstMatch.tap()
        app.buttons["Confier à un autre agent"].tap()
        XCTAssert(app.buttons[coach.name].waitForExistence(timeout: 5))
        try shoot("title-menu-agents")
        app.buttons[coach.name].tap()
        write("SAY après \(number)")
        waitFor("après \(number)")
        XCTAssert(app.staticTexts["\(coach.name) · claude-test"].exists, "who answers")
        try shoot("handed-over")
        let found = try await other.search("titre \(number) bis")
        XCTAssertEqual(found.first?.conversation, conversation, "the server has the title")
        try await other.deleteAgent(coach.id)
    }

    func testGoBack() async throws {
        let conversation = try await conversation(["alpha", "bravo", "charlie"].map { "SAY \($0)-\(number)" })
        try open(conversation)
        press(bubble("SAY bravo-\(number)"), "Revenir à ce message")
        let erase = app.alerts.buttons["Supprimer"]
        XCTAssert(erase.waitForExistence(timeout: 5))
        XCTAssert(app.alerts.staticTexts.containing(NSPredicate(format: "label BEGINSWITH '4 messages'")).firstMatch.exists)
        try shoot("go-back")
        erase.tap()
        XCTAssert(bubble("charlie-\(number)").waitForNonExistence(timeout: 10))
        XCTAssertFalse(bubble("SAY bravo-\(number)").exists)
        XCTAssert(bubble("alpha-\(number)").exists)
        XCTAssertEqual(field.value as? String, "SAY bravo-\(number)")
        try shoot("gone-back")
        for word in ["bravo", "charlie"] {
            let found = try await other.search("\(word) \(number)")
            XCTAssert(found.isEmpty, word)
        }
        let kept = try await other.messages(conversation, around: 1).map(\.text)
        XCTAssertEqual(kept, ["SAY alpha-\(number)", "alpha-\(number)"])

        app.navigationBars.buttons.firstMatch.tap()
        let search = app.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("charlie \(number)")
        XCTAssert(app.staticTexts["Aucune discussion ne contient « charlie \(number) »."].waitForExistence(timeout: 10))
    }

    /// Something comes from another device while the question is on the screen.
    func testTooLateToGoBack() async throws {
        let conversation = try await conversation(["alpha", "bravo"].map { "SAY \($0)-\(number)" })
        try open(conversation)
        press(bubble("alpha-\(number)"), "Revenir à ce message")
        let erase = app.alerts.buttons["Supprimer"]
        XCTAssert(erase.waitForExistence(timeout: 5))
        XCTAssert(app.alerts.staticTexts.containing(NSPredicate(format: "label BEGINSWITH '2 messages'")).firstMatch.exists)
        try await say("SAY delta-\(number)", in: conversation, answers: 3)
        erase.tap()
        let problem = app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS 'rien n’a été supprimé'")).firstMatch
        XCTAssert(problem.waitForExistence(timeout: 10))
        try shoot("too-late")
        app.alerts.buttons.firstMatch.tap()
        XCTAssert(bubble("delta-\(number)").waitForExistence(timeout: 10))
        XCTAssert(bubble("bravo-\(number)").exists)
        let kept = try await other.messages(conversation, around: 1).count
        XCTAssertEqual(kept, 6)
    }

    func testGoBackWithoutANetwork() async throws {
        let conversation = try await conversation(["alpha", "bravo"].map { "SAY \($0)-\(number)" })
        let proxy = try await Proxy(to: server.port)
        try open(conversation, port: proxy.port)
        waitFor("bravo-\(number)")
        proxy.close()
        XCTAssert(app.descendants(matching: .any)["offline"].firstMatch.waitForExistence(timeout: 10))
        press(bubble("SAY bravo-\(number)"), "Revenir à ce message")
        let erase = app.alerts.buttons["Supprimer"]
        XCTAssert(erase.waitForExistence(timeout: 5))
        erase.tap()
        XCTAssert(app.alerts.staticTexts["Le serveur est injoignable. Réessaie quand la connexion sera revenue."].waitForExistence(timeout: 10))
        app.alerts.buttons.firstMatch.tap()
        XCTAssert(bubble("bravo-\(number)").exists)
        XCTAssertNotEqual(field.value as? String, "SAY bravo-\(number)")
    }

    func testGoOnElsewhere() async throws {
        let conversation = try await conversation(["alpha", "bravo"].map { "SAY \($0)-\(number)" })
        try open(conversation)
        press(bubble("SAY bravo-\(number)"), "Continuer dans une nouvelle discussion")
        XCTAssert(bubble("SAY alpha-\(number)").waitForNonExistence(timeout: 10))
        XCTAssert(bubble("alpha-\(number)").waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "SAY bravo-\(number)")
        try shoot("elsewhere")
        app.buttons["send"].tap()
        XCTAssert(bubble("bravo-\(number)").waitForExistence(timeout: 15))
        let count = try await other.messages(conversation, around: 1).count
        XCTAssertEqual(count, 4)

        // There is no answer before the first question.
        relaunch(page: "suba://conversation/\(conversation)")
        press(bubble("SAY alpha-\(number)"), "Continuer dans une nouvelle discussion")
        XCTAssert(bubble("SAY alpha-\(number)").waitForNonExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "SAY alpha-\(number)")
        XCTAssertFalse(bubble("alpha-\(number)").exists)
    }

    // MARK: The screen

    private func open(_ conversation: String, port: UInt16? = nil) throws {
        try launchPaired(port: port)
        relaunch(page: "suba://conversation/\(conversation)")
        XCTAssert(field.waitForExistence(timeout: 10))
    }

    private func bubble(_ text: String) -> XCUIElement { app.scrollViews["messages"].staticTexts[text].firstMatch }

    private func press(_ element: XCUIElement, _ action: String) {
        XCTAssert(element.waitForExistence(timeout: 10))
        element.press(forDuration: 1)
        XCTAssert(app.buttons[action].waitForExistence(timeout: 5), action)
        try? shoot("menu")
        app.buttons[action].tap()
    }

    // MARK: The server

    private func conversation(_ texts: [String]) async throws -> String {
        let id = newID()
        for (index, text) in texts.enumerated() { try await say(text, in: id, answers: index + 1) }
        return id
    }

    /// Until it has this many answers.
    private func say(_ text: String, in conversation: String, answers: Int) async throws {
        _ = try await other.sendIncognito(OutgoingMessage(text: text), to: conversation)
        for _ in 0..<200 {
            let last = try await other.messages(conversation, around: answers * 2).last { $0.role == .agent }
            if last?.status == .done, last?.position == answers * 2 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no answer to « \(text) »")
    }
}
