import SubaCore
import XCTest

/// Behind the avatar of a conversation.
final class DetailsTests: TrialCase {
    private var details: XCUIElement { app.buttons["details"] }

    /// The first swipe only makes the sheet taller.
    private func reach(_ name: String) {
        for _ in 0..<4 where !(app.buttons[name].exists && app.buttons[name].isHittable) { app.swipeUp() }
    }

    /// The ring follows the turns, and the sheet does what the list does.
    func testDetails() async throws {
        try launchPaired()
        startConversation()
        XCTAssertEqual(details.value as? String, "")
        let word = "détails \(unique)"
        write("SAY \(word)")
        waitFor(word)
        await fulfillment(of: [expectation(for: NSPredicate(format: "value BEGINSWITH 'Contexte rempli à'"), evaluatedWith: details)], timeout: 20)

        details.tap()
        XCTAssert(app.buttons["details-agent"].waitForExistence(timeout: 5))
        XCTAssert(app.descendants(matching: .any)["context"].firstMatch.exists)
        try shoot("details")
        app.buttons["details-agent"].tap()
        let back = app.buttons["BackButton"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 5), "its page")
        try shoot("details-agent")
        back.tap()
        XCTAssert(app.buttons["details-agent"].waitForExistence(timeout: 5))

        reach("Archiver")
        try shoot("details-actions")
        app.buttons["Renommer"].tap()
        let title = app.alerts.textFields.firstMatch
        XCTAssert(title.waitForExistence(timeout: 5))
        let name = "Renommée \(unique)"
        title.tap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 60) + name)
        app.alerts.buttons["Renommer"].tap()
        app.buttons["Épingler"].tap()
        XCTAssert(app.buttons["Désépingler"].waitForExistence(timeout: 5))
        let api = try await otherDevice()
        try await eventually("renamed") { try await !api.search(name).isEmpty }
        app.buttons["Archiver"].tap()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 5), "back to the list")
        XCTAssert(discussion(name).waitForNonExistence(timeout: 5))
    }

    func testLock() throws {
        try launchPaired()
        startConversation()
        let word = "verrou \(unique)"
        write("SAY \(word)")
        waitFor(word)
        details.tap()
        reach("Verrouiller")
        app.buttons["Verrouiller"].tap()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 5), "back to the list")
        XCTAssert(app.buttons.matching(NSPredicate(format: "identifier == 'discussion' AND label CONTAINS %@ AND label CONTAINS 'Verrouillée'", word))
            .firstMatch.waitForExistence(timeout: 5))
    }

    func testDelete() throws {
        try launchPaired()
        startConversation()
        let word = "effacée \(unique)"
        write("SAY \(word)")
        waitFor(word)
        details.tap()
        reach("Supprimer")
        app.buttons["Supprimer"].tap()
        app.alerts.buttons["Supprimer"].tap()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 10), "back to the list")
        XCTAssertFalse(discussion(word).exists)
    }
}
