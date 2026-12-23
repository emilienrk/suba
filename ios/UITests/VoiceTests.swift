import SubaCore
import SubaTesting
import XCTest

/// The voice in a conversation. The simulator has no model of speech: a dictation hears what `-hear` says, and a voice note leaves
/// without its words.
final class VoiceTests: OutsideCase {
    private var microphone: XCUIElement { app.descendants(matching: .any)["microphone"].firstMatch }
    private var notes: XCUIElementQuery { app.buttons.matching(identifier: "voice-play") }
    private var time: XCUIElement { app.staticTexts["voice-time"] }

    private func reopen(_ arguments: [String] = []) {
        app.terminate()
        app.launchArguments = arguments
        app.launch()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 15))
    }

    /// Slides far enough to lock the recording.
    private func lock() {
        microphone.center.press(forDuration: 1, thenDragTo: microphone.withOffset(dx: 0, dy: -140))
    }

    private func count(_ expected: Int) {
        let isThere = expectation(for: NSPredicate(format: "count == \(expected)"), evaluatedWith: notes)
        wait(for: [isThere], timeout: 10)
    }

    func testDictateInTheField() throws {
        try launchPaired()
        reopen(["-hear", "SAY bonjour à toi"])
        startConversation()
        XCTAssertFalse(app.buttons["send"].exists, "the arrow is there with an empty field")
        microphone.tap()
        let heard = expectation(for: NSPredicate(format: "value CONTAINS 'bonjour à toi'"), evaluatedWith: field)
        wait(for: [heard], timeout: 10)
        try shoot("voice-dictating")
        microphone.tap()
        try need(app.buttons["send"], "the arrow, once the dictation is over").tap()
        waitFor("bonjour à toi")
        XCTAssert(microphone.waitForExistence(timeout: 5), "the microphone does not come back")
    }

    /// The first one of an iPhone asks for the microphone, and is not recorded.
    private func sendFirstNote() throws {
        microphone.press(forDuration: 2)
        let allow = springboard.alerts.buttons.element(boundBy: 1)
        if allow.waitForExistence(timeout: 3) {
            allow.tap()
            try need(app.descendants(matching: .any)["voice-notice"].firstMatch, "how to record")
            microphone.press(forDuration: 2)
        }
        count(1)
    }

    func testVoiceNotes() throws {
        try launchPaired()
        startConversation()
        try sendFirstNote()
        microphone.center.press(forDuration: 1, thenDragTo: microphone.withOffset(dx: -220, dy: 0))
        XCTAssertFalse(time.exists, "the recording goes on after it was cancelled")

        lock()
        try need(app.buttons["voice-pause"], "the pause").tap()
        try shoot("voice-locked")
        app.buttons["voice-cancel"].tap()
        XCTAssert(time.waitForNonExistence(timeout: 3))
        count(1)

        lock()
        XCTAssert(time.waitForExistence(timeout: 3))
        microphone.tap()
        count(2)

        // Left in the middle: nothing that was said is lost.
        lock()
        XCTAssert(time.waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        try need(app.buttons["discussion"].firstMatch, "the conversation").tap()
        count(3)
        notes.element(boundBy: 0).tap()
        XCTAssert(app.buttons["voice-speed"].waitForExistence(timeout: 5), "it is not played")
        try shoot("voice-notes")
    }

    /// In a conversation that did not exist yet: the note makes it, at the next launch.
    func testKilledWhileRecording() throws {
        try launchPaired()
        startConversation()
        try sendFirstNote()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let others = app.buttons.matching(identifier: "discussion")
        try need(others.firstMatch, "the first conversation")
        let before = others.count
        startConversation()
        lock()
        XCTAssert(time.waitForExistence(timeout: 3))
        reopen()
        let isThere = expectation(for: NSPredicate(format: "count == \(before + 1)"), evaluatedWith: others)
        wait(for: [isThere], timeout: 10)
        others.element(boundBy: 0).tap()
        count(1)
        try need(app.buttons["listen"], "an answer")
    }

    func testListenToAnAnswer() throws {
        try launchPaired()
        startConversation()
        write("SAY Une réponse assez longue pour avoir le temps de la mettre en pause, puis de changer sa vitesse.")
        try need(app.buttons["listen"], "the button that reads").tap()
        let isPlaying = expectation(for: NSPredicate(format: "label == 'Mettre en pause'"), evaluatedWith: app.buttons["listen"])
        wait(for: [isPlaying], timeout: 20)
        app.buttons["answer-speed"].tap()
        XCTAssertEqual(app.buttons["answer-speed"].value as? String, "1,25×")
        try shoot("voice-listening")
        app.buttons["listen"].tap()
        XCTAssertEqual(app.buttons["listen"].label, "Écouter")
    }
}

extension XCUIElement {
    fileprivate var center: XCUICoordinate { coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }

    fileprivate func withOffset(dx: CGFloat, dy: CGFloat) -> XCUICoordinate {
        center.withOffset(CGVector(dx: dx, dy: dy))
    }
}
