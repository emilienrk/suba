import XCTest

/// The audit of Xcode, on the screens of an app that is paired once for all the tests.
class AuditCase: TrialCase {
    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = true
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    }

    static let largest = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]

    func open(_ page: String, _ arguments: [String]) {
        app.terminate()
        app.launchArguments = ["-open", "suba://\(page)"] + arguments
        app.launch()
        XCTAssert(app.tabBars.firstMatch.waitForExistence(timeout: 10), "the app is not paired")
    }

    /// Without the sizes of the text, where it takes the rows of a `Form` for wrong: `testVeryLargeText` shows them.
    static let all = XCUIAccessibilityAuditType.all.subtracting([.dynamicType, .textClipped])
    /// Measured on pictures, at 5.1 to 1 or more: the audit does not see through the glass.
    private static let onGlass = ["OK", "Scanner le QR code", "claude-test"]

    /// Everything that the audit finds, at once.
    func audit(_ name: String, _ types: XCUIAccessibilityAuditType = all, ignoring: @escaping (XCUIAccessibilityAuditIssue, XCUIElement) -> Bool = { _, _ in false }) throws {
        var found: [String] = []
        let tabs = app.tabBars.firstMatch, engine = app.buttons["connect-engine"].firstMatch
        let bottom = engine.exists ? engine.frame.minY : tabs.exists ? tabs.frame.minY : app.frame.maxY
        try app.performAccessibilityAudit(for: types) { issue in
            // What is under the tabs has no contrast, and often no element either. iOS draws the search field.
            guard let element = issue.element else { return true }
            if !element.isEnabled || element.elementType == .searchField { return true }
            if issue.auditType == .contrast, Self.onGlass.contains(element.label) { return true }
            if element.frame.maxY > bottom, element.identifier != "connect-engine" { return true }
            if ignoring(issue, element) { return true }
            found.append("[\(name)] \(issue.compactDescription) — \(element.elementType.rawValue) « \(element.label) » \(element.identifier) \(element.frame)")
            return true
        }
        for one in found { XCTFail(one) }
    }

    /// Light, then dark for its colors only.
    func audit(page: String, ready: String, then go: () -> Void = {}) throws {
        try pairOnce()
        for theme in ["light", "dark"] {
            // The audit measures the title against the theme of the iPhone, not against that of the app.
            XCUIDevice.shared.appearance = theme == "dark" ? .dark : .light
            open(page, ["-theme", theme])
            go()
            XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", ready)).firstMatch.waitForExistence(timeout: 10), ready)
            try shoot("\(theme)-\(page.replacing("/", with: "-"))-\(ready)")
            try audit("\(page) \(theme)", theme == "light" ? Self.all : .contrast)
        }
    }

    static var isPaired = false

    func pairOnce() throws {
        if !Self.isPaired { try launchPaired() }
        Self.isPaired = true
    }

    func tap(_ words: String) {
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        XCTAssert(button.waitForExistence(timeout: 10), words)
        for _ in 0..<5 where !button.isHittable { app.swipeUp(velocity: .slow) }
        button.tap()
    }
}
