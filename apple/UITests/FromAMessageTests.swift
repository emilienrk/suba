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
        choose("Sélectionner le texte", under: bubble("Vide la corbeille."))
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

    /// What is written while the agent works: it waits, comes back to the field to be changed, and joins the work.
    func testWhatWaits() async throws {
        let conversation = try await conversation(["SAY bonjour"]), hold = "queue\(number)"
        try open(conversation)
        write("HOLD \(hold)")
        XCTAssert(app.buttons["stop"].waitForExistence(timeout: 10))
        write("SAY premier")
        write("SAY second")
        let join = app.buttons.matching(identifier: "join")
        await fulfillment(of: [expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: join)], timeout: 10)
        XCTAssertGreaterThanOrEqual(join.firstMatch.frame.height, 44)
        sleep(1)
        try shoot("queue")
        press(bubble("SAY second"), "Modifier")
        XCTAssert(bubble("SAY second").waitForNonExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "SAY second")
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        try shoot("queue-edited")
        field.typeText(" corrigé")
        app.buttons["send"].tap()
        XCTAssert(bubble("SAY second corrigé").waitForExistence(timeout: 10))
        join.firstMatch.tap()
        await fulfillment(of: [expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: join)], timeout: 10)
        try shoot("queue-joined")
        press(bubble("SAY second corrigé"), "Supprimer")
        XCTAssert(join.firstMatch.waitForNonExistence(timeout: 10))
        try server.release(hold)
        XCTAssert(app.buttons["stop"].waitForNonExistence(timeout: 15))
        XCTAssertFalse(bubble("SAY second corrigé").exists)
    }

    /// A long press on an answer selects its text where it is, and opens no menu of the message.
    func testSelectInPlace() async throws {
        let conversation = try await conversation(["SAY Le disque est plein depuis [mardi](https://example.com).\\n\\n- Vide la corbeille\\n- Recommence\\n\\n```\\nrestic prune\\n```"])
        try open(conversation)
        func select(_ words: String) {
            let answer = bubble(words)
            XCTAssert(answer.waitForExistence(timeout: 10))
            answer.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 1)
        }
        let quote = app.menuItems["Citer"].firstMatch
        for (words, word) in [("Le disque est plein depuis mardi.", "disque"), ("Vide la corbeille", "la"), ("restic prune", "restic")] {
            select(words)
            XCTAssert(quote.waitForExistence(timeout: 5), words)
            XCTAssert(app.menuItems["Copier"].firstMatch.exists)
            XCTAssertFalse(app.buttons["Sélectionner le texte"].exists)
            try shoot("in-place-\(word)")
            quote.tap()
            await fulfillment(of: [expectation(for: NSPredicate(format: "value ENDSWITH %@", "> \(word)\n\n"), evaluatedWith: field)], timeout: 5)
            // The keyboard is there: this press only closes it, and the field goes down with it.
            XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            let height = field.frame.maxY
            select("Vide la corbeille")
            XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            try await eventually("the field stays where the keyboard was") { field.frame.maxY > height + 100 }
            try await Task.sleep(for: .seconds(1))
        }
        app.links["mardi"].firstMatch.tap()
        XCTAssert(app.webViews.firstMatch.waitForExistence(timeout: 10), "a link still opens")
    }

    /// An answer that failed has its menu too. That of the user stays under the finger.
    func testMoreUnderAFailure() async throws {
        let conversation = try await conversation(["SAY avant-\(number)"])
        try server.set(mode: "quota")
        _ = try await other.sendIncognito(OutgoingMessage(text: "Continue \(number)"), to: conversation)
        try await eventually("it did not fail") { try await other.messages(conversation, around: 10).last?.status == .failed }
        try server.set(mode: "ok")
        try open(conversation)
        let question = bubble("Continue \(number)"), outcome = app.descendants(matching: .any)["outcome"].firstMatch
        XCTAssert(question.waitForExistence(timeout: 10))
        question.press(forDuration: 1)
        XCTAssert(app.buttons["Revenir à ce message"].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssert(app.buttons["Revenir à ce message"].waitForNonExistence(timeout: 5))
        choose("Continuer dans une nouvelle discussion", under: outcome)
        XCTAssert(outcome.waitForNonExistence(timeout: 10) || bubble("avant-\(number)").exists)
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
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", coach.name)).firstMatch.exists, "who answers")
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
        choose("Revenir à ce message", under: bubble("alpha-\(number)"))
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
        XCTAssert(bubble("SAY bravo-\(number)").waitForNonExistence(timeout: 10))
        XCTAssert(bubble("alpha-\(number)").waitForExistence(timeout: 10))
        XCTAssert(bubble("SAY alpha-\(number)").exists, "what was said before is there too")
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

    /// The whole of it is there, up to its first message, and a form that waits is filled in for the new one only.
    func testGoOnElsewhereWithEverything() async throws {
        let photo = server.folder.appending(path: "Jardin \(number).png")
        try UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400)).pngData { context in
            for (index, color) in [UIColor.systemTeal, .systemGreen, .systemOrange].enumerated() {
                color.setFill()
                context.fill(CGRect(x: 0, y: index * 140, width: 600, height: 140))
            }
        }.write(to: photo)
        let form = #"{"type": "form", "title": "Réserver", "submit": "Réserver", "fields": [{"id": "name", "label": "Nom", "required": true}]}"#
        let conversation = try await conversation(
            ["SAY Voici le jardin.\\nMEDIA:\(photo.path(percentEncoded: false))"] + (1...22).map { "SAY Étape \($0) du jardin" }
                + ["TOOL show \(form)\nSAY Il me manque un nom."])
        try open(conversation)
        let list = app.scrollViews["messages"].firstMatch
        field.tap()
        field.typeText("ailleurs")  // to tell it from the new one
        list.swipeDown(velocity: .slow)
        choose("Continuer dans une nouvelle discussion", under: bubble("Il me manque un nom."))
        await fulfillment(of: [expectation(for: NSPredicate(format: "value != 'ailleurs'"), evaluatedWith: field)], timeout: 10)
        let name = app.textFields["Nom, obligatoire"].firstMatch
        XCTAssert(name.waitForExistence(timeout: 10) && name.isHittable, "it opens at its end")
        try shoot("copy-end")

        let first = bubble("Voici le jardin.")
        for _ in 0..<40 where !(first.exists && first.isHittable) { list.swipeDown(velocity: .fast) }
        XCTAssert(first.isHittable, "its beginning")
        try shoot("copy-beginning")

        for _ in 0..<40 where !(name.exists && name.isHittable) { list.swipeUp(velocity: .fast) }
        name.tap()
        name.typeText("Camille \(number)")
        list.swipeDown()  // the keyboard hides the button
        let submit = app.buttons["Réserver"].firstMatch
        for _ in 0..<4 where !(submit.exists && submit.isHittable) { list.swipeUp(velocity: .slow) }
        submit.tap()
        XCTAssert(name.waitForNonExistence(timeout: 10))
        try await eventually("the agent of the new one answers") {
            guard let copy = try await other.search("Camille \(number)").first?.conversation, copy != conversation else { return false }
            let messages = try await other.messages(copy, around: 50)
            return messages.count > 2 && messages.last?.status == .done && messages.last?.role == .agent
                && messages.first { $0.position == 48 }?.blocks.first?.open == false
        }
        let last = try await other.messages(conversation, around: 48).last
        XCTAssert(last?.position == 48 && last?.blocks.first?.open == true, "the first one still waits")
        try shoot("copy-form")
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

    /// In the menu of the « … » that comes first under this part of an answer.
    private func choose(_ action: String, under element: XCUIElement) {
        XCTAssert(element.waitForExistence(timeout: 10))
        let all = app.buttons.matching(NSPredicate(format: "identifier == 'more' AND label == 'Plus'"))
        func more() -> XCUIElement? { all.allElementsBoundByIndex.first { $0.frame.midY > element.frame.maxY } }
        for _ in 0..<4 where more()?.isHittable != true { app.scrollViews["messages"].swipeUp(velocity: .slow) }
        guard let button = more() else { return XCTFail("no « … » under \(element)") }
        XCTAssertGreaterThanOrEqual(min(button.frame.width, button.frame.height), 44)
        button.tap()
        XCTAssert(app.buttons[action].waitForExistence(timeout: 5), action)
        try? shoot("more")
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
