import SubaCore
import XCTest

/// The widget « Quotas », on the home screen.
final class QuotaTests: OutsideCase {
    private func widget(_ words: String) -> XCUIElement {
        springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// From the gallery of iOS: `place` is that of the widget among those of the app.
    private func add(_ place: Int) throws {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: 1.5)
        try need(springboard.buttons["Modifier"], "the editing of the home screen").tap()
        try need(springboard.buttons["Ajouter un widget"], "the gallery").tap()
        try need(springboard.searchFields.firstMatch, "the field of the gallery").tap()
        springboard.searchFields.firstMatch.typeText("Suba")
        try need(springboard.cells.matching(NSPredicate(format: "label CONTAINS 'Suba'")).firstMatch, "the app in the gallery").tap()
        let add = try need(springboard.buttons.matching(NSPredicate(format: "label ENDSWITH 'Ajouter le widget'")).firstMatch, "the widgets of the app")
        for _ in 0..<place { springboard.swipeLeft(); Thread.sleep(forTimeInterval: 1) }
        add.tap()
        XCTAssert(add.waitForNonExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
    }

    /// It reads the server by itself, leads to « Quotas », and keeps nothing once the iPhone is unpaired.
    func testTheWidget() async throws {
        // Claude only tells its quota during an answer.
        let other = try await otherDevice(), conversation = newID()
        _ = try await other.sendIncognito(OutgoingMessage(text: "SAY bonjour"), to: conversation)
        try await eventually("the answer") { try await other.messages(conversation, around: 1).last { $0.role == .agent }?.status == .done }
        try launchPaired()
        XCUIDevice.shared.press(.home)
        app.terminate()
        try add(1)
        try need(widget("Claude, 5 heures, 58 %, restants"), "what is left", 30)
        try shoot("quotas-widget")
        widget("Claude, 5 heures").tap()
        XCTAssert(app.navigationBars["Quotas"].waitForExistence(timeout: 15), "the page of the quotas")
        waitFor("Historique")

        relaunch(page: "suba://settings/server")
        let leave = app.buttons["Délier cet iPhone"]
        for _ in 0..<5 where !leave.isHittable { app.swipeUp() }
        leave.tap()
        try need(app.buttons["Délier"].firstMatch, "the confirmation").tap()
        XCTAssert(app.tabBars.firstMatch.waitForNonExistence(timeout: 10), "the iPhone is still paired")
        XCUIDevice.shared.press(.home)
        let empty = try need(widget("relié à aucun serveur"), "a widget without a server", 30)
        try shoot("quotas-widget-unpaired")

        empty.press(forDuration: 1.2)
        try need(springboard.buttons["Supprimer le widget"], "the menu of the widget").tap()
        try need(springboard.alerts.buttons["Supprimer"], "the confirmation").tap()
    }
}
