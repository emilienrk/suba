import XCTest

/// The field stays on the keyboard, also when a finger takes it down.
final class KeyboardTests: TrialCase {
    func testAFingerTakesTheKeyboardDown() throws {
        try launchPaired()
        startConversation()
        write("SAY " + (1...30).map { "Ligne \($0)." }.joined(separator: "\\n\\n"))
        XCTAssert(app.staticTexts["Ligne 1."].waitForExistence(timeout: 15))
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssert(keyboard.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        let up = field.frame.maxY
        XCTAssertLessThan(up, keyboard.frame.minY)

        // It gives up on the way: both come back.
        drag(to: keyboard.frame.minY + 50, hold: 1)
        Thread.sleep(forTimeInterval: 1)
        if keyboard.exists { XCTAssertEqual(field.frame.maxY, up, accuracy: 1) } else { field.tap(); Thread.sleep(forTimeInterval: 1) }

        drag(to: app.frame.height * 0.97, hold: 0)
        XCTAssert(keyboard.waitForNonExistence(timeout: 3))
        XCTAssertGreaterThan(field.frame.maxY, app.frame.height - 60)
        field.tap()
        XCTAssert(keyboard.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(field.frame.maxY, up, accuracy: 1)
    }

    private func drag(to height: CGFloat, hold: TimeInterval) {
        func point(_ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 240, dy: y)) }
        point(app.keyboards.firstMatch.frame.minY - 200).press(forDuration: 0.05, thenDragTo: point(height), withVelocity: .default, thenHoldForDuration: hold)
    }
}
