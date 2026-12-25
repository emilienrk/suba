import AppIntentsTesting
import SubaCore
import SubaTesting
import XCTest

/// « Nouvelle discussion », « Dicter » and « Envoyer une photo », from out of the app.
final class QuickTests: OutsideCase {
    override func setUp() async throws {
        try await super.setUp()
        try launchPaired()
    }

    private var intents: IntentDefinitions {
        IntentDefinitions(bundleIdentifier: String(Bundle(for: Self.self).bundleIdentifier!.dropLast(".uitests".count)))
    }

    private var picker: XCUIElement { app.scrollViews.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).firstMatch }

    private func openMenuOfTheIcon() throws {
        if app.state == .runningForeground { XCUIDevice.shared.press(.home) }  // twice, it goes to the first page
        let icon = springboard.icons["Suba"].firstMatch
        try need(icon, "the icon of the app")
        icon.press(forDuration: 1.2)
    }

    private func choosePhoto() throws {
        try need(picker, "a photo to choose").tap()
        app.buttons.matching(NSPredicate(format: "identifier == 'Add' OR label IN {'Ajouter', 'Terminé'}")).firstMatch.tap()
        XCTAssert(field.waitForExistence(timeout: 10), "a new conversation")
    }

    /// The sheet leaves with what it covered, and it can come back.
    func testANewConversationOverASheet() async throws {
        var changes = AgentChanges()
        (changes.name, changes.description, changes.backend) = ("Coach \(Int.random(in: 0..<1_000))", "", "claude")
        let other = try await otherDevice()
        let coach = try await other.addAgent(changes)
        let line = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", coach.name)).firstMatch
        let start = app.buttons["Nouvelle discussion"].firstMatch
        for _ in 0..<2 {
            start.tap()
            try need(line, "the choice of an agent")
            _ = try await intents.intents["NewConversationIntent"].makeIntent().run()
            XCTAssert(field.waitForExistence(timeout: 10), "a new conversation")
            XCTAssertFalse(line.exists, "the sheet is still there")
            app.buttons["BackButton"].firstMatch.tap()
            try need(start, "the list")
        }
        try await other.deleteAgent(coach.id)
    }

    func testAPhotoFromTheIcon() throws {
        try openMenuOfTheIcon()
        try need(springboard.buttons["Nouvelle discussion"], "« Nouvelle discussion »")
        try need(springboard.buttons["Dicter"], "« Dicter »")
        try shoot("quick-icon")
        try need(springboard.buttons["Envoyer une photo"], "« Envoyer une photo »").tap()
        try choosePhoto()
    }

    /// Nothing runs yet: the choice comes with the scene.
    func testAPhotoFromTheIconOfAClosedApp() throws {
        XCUIDevice.shared.press(.home)  // on the page of the icon
        app.terminate()
        try openMenuOfTheIcon()
        try need(springboard.buttons["Envoyer une photo"], "« Envoyer une photo »").tap()
        XCTAssert(app.wait(for: .runningForeground, timeout: 10))
        try choosePhoto()
    }

    /// Siri and Raccourcis read the same list.
    func testAPhotoFromSpotlight() throws {
        XCUIDevice.shared.press(.home)
        XCUIDevice.shared.press(.home)
        springboard.swipeDown()
        let spotlight = XCUIApplication(bundleIdentifier: "com.apple.Spotlight")
        try need(spotlight.textFields.firstMatch, "Spotlight").typeText("Envoyer une photo")
        let ours = NSPredicate(format: "identifier CONTAINS 'AppView' AND label ENDSWITH 'Envoyer une photo'")
        try need(spotlight.cells.matching(ours).firstMatch, "« Envoyer une photo »").tap()
        try choosePhoto()
    }

    func testTheWidget() throws {
        try openMenuOfTheIcon()
        try need(springboard.buttons["Widget de petite taille"], "the size of a widget").tap()
        let photo = springboard.buttons["Envoyer une photo"].firstMatch
        try need(photo, "the button of the widget")
        try need(springboard.buttons["Dicter à un agent"].firstMatch, "the other one")
        XCTAssert(photo.wait(for: \.isHittable, toEqual: true, timeout: 5))
        try shoot("quick-widget")
        photo.tap()
        try choosePhoto()
        XCUIDevice.shared.press(.home)
        springboard.icons["Suba"].firstMatch.press(forDuration: 1.2)
        try need(springboard.buttons["Icône de l’app"], "the way back to an icon").tap()
    }
}
