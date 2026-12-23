import SubaCore
import SubaTesting
import XCTest

/// What happens out of the app: SpringBoard shows it.
class OutsideCase: TrialCase {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    struct Missing: Error, CustomStringConvertible {
        let description: String
    }

    /// Once it is installed again, iOS starts an app that has a Live Activity by itself: the first `launch` may then get this one,
    /// without its arguments.
    private static var isStarted = false

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = true
        guard !Self.isStarted else { return }
        app.launch()
        app.terminate()
        Self.isStarted = true
    }

    /// Throws when it does not come. A tap on what is not there would never end, in a test that is `async`.
    @discardableResult
    func need(_ element: XCUIElement, _ what: String, _ timeout: TimeInterval = 10) throws -> XCUIElement {
        guard element.waitForExistence(timeout: timeout) else {
            try? shoot("missing")
            throw Missing(description: "missing: \(what)")
        }
        return element
    }

    /// The first message is what iOS asks for.
    func allowNotifications() {
        let allow = springboard.alerts.buttons["Autoriser"]
        if allow.waitForExistence(timeout: 2) { allow.tap() }
    }
}
