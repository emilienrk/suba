import SubaCore
import SubaTesting
import XCTest

/// An agent that only gets its prompt: made on its page, then chosen for a conversation, which begins by itself.
final class NeutralTests: TrialCase {
    private func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }

    private func reach(_ element: XCUIElement) {
        for _ in 0..<8 where !element.exists || !element.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssert(element.waitForExistence(timeout: 5) && element.isHittable, "\(element) is not on the screen")
    }

    func testANeutralAgent() async throws {
        try launchPaired()
        let name = "Rimes \(unique)", other = try await otherDevice()
        relaunch(page: "suba://settings/")
        let new = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Nouvel agent'")).firstMatch
        XCTAssert(new.waitForExistence(timeout: 10))
        reach(new)
        new.tap()
        XCTAssert(element("name").waitForExistence(timeout: 5))
        element("name").tap()
        element("name").typeText(name)
        XCTAssertFalse(app.staticTexts["Premier message"].exists)
        app.switches["neutral"].firstMatch.switches.firstMatch.tap()
        XCTAssert(app.staticTexts["Premier message"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Créer"].isEnabled, "made without a prompt")
        element("instructions").tap()
        element("instructions").typeText("SAY ok")
        try shoot("neutral-new")
        app.swipeUp()
        XCTAssertEqual(app.switches["terminal"].firstMatch.value as? String, "1")
        XCTAssertEqual(app.switches["web"].firstMatch.value as? String, "1")
        XCTAssertFalse(app.switches["memory"].exists || app.switches["autonomous"].exists)
        try shoot("neutral-new-below")
        app.buttons["Créer"].tap()
        XCTAssert(app.staticTexts["Agents neutres"].waitForExistence(timeout: 10))
        try shoot("neutral-settings")

        let made = try await other.agent(name.lowercased().replacing(" ", with: "-"))
        XCTAssert(made.isNeutral && made.terminal && made.web && made.subaTools == false)
        var changes = AgentChanges()
        changes.instructions = (1...700).map { "Règle \($0) : réponds en vers." }.joined(separator: "\n") + "\nSAY Bonjour à toi"
        _ = try await other.changeAgent(made.id, changes)

        relaunch()
        app.buttons["Nouvelle discussion"].tap()
        XCTAssert(app.staticTexts["Agents neutres"].waitForExistence(timeout: 10))
        try shoot("neutral-choice")
        let line = app.buttons.containing(.staticText, identifier: name).element(boundBy: 0)
        reach(line)
        line.tap()
        allowNotifications()
        waitFor("Bonjour à toi")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'réponds en vers'")).firstMatch.exists, "the prompt shows")
        XCTAssertFalse(element("incognito").exists)
        try shoot("neutral-conversation")
        write("SAY encore")
        waitFor("encore")
        try shoot("neutral-goes-on")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssert(discussion(name).waitForExistence(timeout: 5))
        try shoot("neutral-list")

        // It begins by itself there too, and is kept with its prompt.
        app.buttons["Nouvelle discussion"].tap()
        let ghost = app.buttons["Discussion privée avec \(name)"]
        XCTAssert(ghost.waitForExistence(timeout: 10))
        try shoot("neutral-choice-private")
        ghost.tap()
        waitFor("Bonjour à toi")
        XCTAssert(app.staticTexts["Effacée quand tu quittes"].exists)
        write("SAY secret")
        waitFor("secret")
        try shoot("neutral-private")

        relaunch(page: "suba://settings/")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        reach(row)
        row.tap()
        XCTAssert(app.staticTexts["Premier message"].waitForExistence(timeout: 10))
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Agent neutre'")).firstMatch.exists)
        XCTAssertFalse(app.switches["neutral"].exists, "it can still change")
        try shoot("neutral-long")
        try await other.deleteAgent(made.id)
    }
}
