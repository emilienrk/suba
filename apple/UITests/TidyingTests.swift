import SubaCore
import SubaTesting
import XCTest

/// The list of conversations: its menu, its gestures and its selection.
final class TidyingTests: TrialCase {
    private var other: API!

    override func setUp() async throws {
        try await super.setUp()
        other = try await otherDevice()
    }

    /// A conversation made by another device, with a title of its own.
    private func conversation(_ title: String) async throws -> String {
        let id = newID()
        _ = try await other.sendIncognito(OutgoingMessage(text: "SAY réponse de \(title)"), to: id)
        try await other.changeConversations([id], ConversationChanges(title: title))
        return id
    }

    private func menu(_ title: String, _ action: String) {
        XCTAssert(discussion(title).waitForExistence(timeout: 10), title)
        discussion(title).press(forDuration: 1)
        XCTAssert(app.buttons[action].firstMatch.waitForExistence(timeout: 5), action)
        app.buttons[action].firstMatch.tap()
    }

    /// The answer comes while the user is elsewhere, and is read when the conversation opens.
    func testUnread() async throws {
        let title = "Non lue \(unique)", id = try await conversation(title)
        try launchPaired()
        let line = discussion(title), tab = app.tabBars.buttons["Discussions"]
        XCTAssert(line.waitForExistence(timeout: 10))
        func eventuallySays(_ isUnread: Bool) async {
            let says = NSPredicate(format: isUnread ? "label CONTAINS 'à lire'" : "NOT label CONTAINS 'à lire'")
            await fulfillment(of: [expectation(for: says, evaluatedWith: line)], timeout: 20)
        }
        func open() {
            line.tap()
            XCTAssert(field.waitForExistence(timeout: 5))
        }
        func leave() {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssert(tab.waitForExistence(timeout: 5))
        }
        open()
        leave()
        await eventuallySays(false)
        let before = tab.value as? String

        _ = try await other.sendIncognito(OutgoingMessage(text: "HOLD \(id)"), to: id)
        await fulfillment(of: [expectation(for: NSPredicate(format: "label CONTAINS 'Répond en ce moment'"), evaluatedWith: line)], timeout: 20)
        app.tabBars.buttons["Tâches"].tap()
        try server.release(id)
        await fulfillment(of: [expectation(for: NSPredicate(format: "value != %@", before ?? ""), evaluatedWith: tab)], timeout: 20)
        try shoot("unread-tab")
        tab.tap()
        await eventuallySays(true)
        try shoot("unread")

        open()
        leave()
        await eventuallySays(false)
        await fulfillment(of: [expectation(for: NSPredicate(format: "value == %@", before ?? ""), evaluatedWith: tab)], timeout: 10)
    }

    func testTheMenuOfAConversation() async throws {
        FaceID.enroll()
        choices = ["-lastMessages", "YES"]  // what a lock has to hide
        let title = "Menu \(Int.random(in: 0..<1_000_000))", new = "Autre \(Int.random(in: 0..<1_000_000))"
        _ = try await conversation(title)
        try launchPaired()
        XCTAssert(discussion(title).waitForExistence(timeout: 10))
        discussion(title).press(forDuration: 1)
        XCTAssert(app.buttons["Renommer"].firstMatch.waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(1))
        try shoot("discussion-menu")
        app.buttons["Renommer"].firstMatch.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, title)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()  // the end of the title
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: title.count) + new)
        app.alerts.buttons["Renommer"].tap()

        menu(new, "Épingler")
        XCTAssert(discussion(new).label.contains("Épinglée") || discussion("Épinglée").waitForExistence(timeout: 5))
        menu(new, "Désépingler")
        menu(new, "Verrouiller")
        XCTAssert(discussion("Verrouillée").waitForExistence(timeout: 5))
        XCTAssertFalse(discussion(new).label.contains("réponse de"))
        menu(new, "Retirer le verrou")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssert(discussion(new).label.contains("Verrouillée"), "nobody has shown their face yet")
        FaceID.match()
        XCTAssert(discussion("réponse de \(title)").waitForExistence(timeout: 5))

        menu(new, "Archiver")
        XCTAssert(discussion(new).waitForNonExistence(timeout: 5))
        filter("Archivées")
        menu(new, "Désarchiver")
        XCTAssert(discussion(new).waitForNonExistence(timeout: 5))
        filter("Automatiques")
        XCTAssertFalse(discussion(new).waitForExistence(timeout: 2))
        filter("Tous")
        menu(new, "Supprimer")
        XCTAssert(app.alerts.buttons["Supprimer"].waitForExistence(timeout: 5))
        try shoot("discussion-delete")
        app.alerts.buttons["Supprimer"].tap()
        XCTAssert(discussion(new).waitForNonExistence(timeout: 5))
        let found = try await other.search(new)
        XCTAssert(found.isEmpty)
    }

    private func filter(_ name: String) {
        let chip = app.buttons[name].firstMatch
        for _ in 0..<4 where !chip.isHittable { app.scrollViews.firstMatch.swipeLeft() }
        for _ in 0..<4 where !chip.isHittable { app.scrollViews.firstMatch.swipeRight() }
        chip.tap()
    }

    func testSwipesAndSelection() async throws {
        let number = Int.random(in: 0..<1_000_000), titles = ["un", "deux", "trois"].map { "\($0) \(number)" }
        for title in titles { _ = try await conversation(title) }
        try launchPaired()
        XCTAssert(discussion(titles[0]).waitForExistence(timeout: 10))
        discussion(titles[0]).swipeRight()
        app.buttons["Épingler"].firstMatch.tap()
        XCTAssert(discussion("Épinglée").waitForExistence(timeout: 5))
        discussion(titles[0]).swipeRight()
        app.buttons["Désépingler"].firstMatch.tap()
        discussion(titles[0]).swipeLeft()
        if app.buttons["Archiver"].firstMatch.waitForExistence(timeout: 2) { app.buttons["Archiver"].firstMatch.tap() }
        XCTAssert(discussion(titles[0]).waitForNonExistence(timeout: 5))
        filter("Archivées")
        XCTAssert(discussion(titles[0]).waitForExistence(timeout: 5))
        discussion(titles[0]).swipeLeft()
        if app.buttons["Désarchiver"].firstMatch.waitForExistence(timeout: 2) { app.buttons["Désarchiver"].firstMatch.tap() }
        XCTAssert(discussion(titles[0]).waitForNonExistence(timeout: 5))
        try shoot("discussions-unarchived")
        filter("Tous")
        XCTAssert(discussion(titles[0]).waitForExistence(timeout: 5))

        menu(titles[1], "Sélectionner")
        XCTAssert(app.buttons["Supprimer 1"].waitForExistence(timeout: 5))
        discussion(titles[2]).tap()
        XCTAssert(app.buttons["Supprimer 2"].waitForExistence(timeout: 5))
        try shoot("discussions-selection")
        app.buttons["Supprimer 2"].tap()
        XCTAssert(app.alerts.buttons["Supprimer"].waitForExistence(timeout: 5))
        app.alerts.buttons["Supprimer"].tap()
        XCTAssert(discussion(titles[1]).waitForNonExistence(timeout: 5))
        XCTAssertFalse(discussion(titles[2]).exists)
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 5))
        let left = try await other.search(String(number))
        XCTAssertEqual(Set(left.filter { $0.message == nil }.map(\.title)), [titles[0]])
    }
}
