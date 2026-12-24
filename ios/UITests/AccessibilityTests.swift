import SubaCore
import SubaTesting
import XCTest

/// The audit of Xcode on each screen outside of a conversation, in both themes. With `TEST_RUNNER_SUBA_SHOTS`, `testVeryLargeText`
/// takes a picture of each one with the largest text.
final class AccessibilityTests: TrialCase {
    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = true
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
    }

    private static let largest = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]

    private func open(_ page: String, _ arguments: [String]) {
        app.terminate()
        app.launchArguments = ["-open", "suba://\(page)"] + arguments
        app.launch()
        XCTAssert(app.tabBars.firstMatch.waitForExistence(timeout: 10), "the app is not paired")
    }

    /// Without the sizes of the text, where it takes the rows of a `Form` for wrong: `testVeryLargeText` shows them.
    private static let all = XCUIAccessibilityAuditType.all.subtracting([.dynamicType, .textClipped])
    /// Measured on pictures, at 5.1 to 1 or more: the audit does not see through the glass.
    private static let onGlass = ["OK", "Scanner le QR code"]

    /// Everything that the audit finds, at once.
    private func audit(_ name: String, _ types: XCUIAccessibilityAuditType = all) throws {
        var found: [String] = []
        let tabs = app.tabBars.firstMatch, engine = app.buttons["connect-engine"].firstMatch
        let bottom = engine.exists ? engine.frame.minY : tabs.exists ? tabs.frame.minY : .infinity
        try app.performAccessibilityAudit(for: types) { issue in
            // What is under the tabs has no contrast, and often no element either. iOS draws the search field.
            guard let element = issue.element else { return true }
            if !element.isEnabled || element.elementType == .searchField { return true }
            if issue.auditType == .contrast, Self.onGlass.contains(element.label) { return true }
            if element.frame.maxY > bottom, element.identifier != "connect-engine" { return true }
            found.append("[\(name)] \(issue.compactDescription) — \(element.elementType.rawValue) « \(element.label) » \(element.identifier) \(element.frame)")
            return true
        }
        for one in found { XCTFail(one) }
    }

    /// Light, then dark for its colors only.
    private func audit(page: String, ready: String, then go: () -> Void = {}) throws {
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

    private static var isPaired = false

    private func pairOnce() throws {
        if !Self.isPaired { try launchPaired() }
        Self.isPaired = true
    }

    private func tap(_ words: String) {
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        XCTAssert(button.waitForExistence(timeout: 10), words)
        for _ in 0..<5 where !button.isHittable { app.swipeUp(velocity: .slow) }
        button.tap()
    }

    func testPairing() async throws {
        Self.isPaired = false
        let proxy = try await Proxy(to: server.port)
        proxy.close()
        for theme in ["light", "dark"] {
            app.launchArguments = ["-unpair", "YES", "-theme", theme]
            app.launch()
            waitFor("Relier cet iPhone à ton serveur")
            try audit("pairing \(theme)", theme == "light" ? Self.all : .contrast)
            app.launchArguments += try ["-open", server.link(port: proxy.port).absoluteString]
            app.launch()
            XCTAssert(app.buttons["retry"].waitForExistence(timeout: 20))
            try audit("pairing, no answer, \(theme)", theme == "light" ? Self.all : .contrast)
        }
    }

    func testTasks() throws { try audit(page: "tasks", ready: "Mises à jour des moteurs") }
    func testFiles() throws { try audit(page: "files", ready: "Options") }
    func testSettings() throws { try audit(page: "settings", ready: "Rangement") }
    func testApplication() throws { try audit(page: "settings/application", ready: "Thème") }
    func testNotifications() throws { try audit(page: "settings/notifications", ready: "Notifications") }
    func testPermissions() throws { try audit(page: "settings/permissions", ready: "Rappels") }
    func testUsage() throws { try audit(page: "settings/usage", ready: "5 heures") }
    func testSecrets() throws { try audit(page: "settings/secrets", ready: "Secrets") }
    func testTools() throws { try audit(page: "settings/tools", ready: "Skills") }
    func testMemory() throws { try audit(page: "settings/memory", ready: "Mémoire") }
    func testTidying() throws { try audit(page: "settings/tidying", ready: "Rangement") }
    func testDevices() throws { try audit(page: "settings/devices", ready: "Cet iPhone") }
    func testServer() throws { try audit(page: "settings/server", ready: "Lancer le diagnostic") }
    func testAgent() throws { try audit(page: "settings", ready: "Consignes") { tap("Assistant") } }
    func testAvatars() throws { try audit(page: "settings", ready: "Étincelle") { tap("Assistant"); tap("Changer l’avatar") } }
    func testNewAgent() throws { try audit(page: "settings", ready: "Créer") { tap("Nouvel agent") } }

    /// On a new server, what to do first is above the tabs, and goes away once an engine is there.
    func testNoEngine() throws {
        let engines = ["claude", "codex", "opencode", "agy"]
        for engine in engines { try server.set(mode: "logged-out", of: engine) }
        defer { for engine in engines { try? server.set(mode: "ok", of: engine) } }
        try launchPaired()
        let connect = app.descendants(matching: .any)["connect-engine"].firstMatch
        XCTAssert(connect.waitForExistence(timeout: 30))
        try shoot("no-engine")
        try audit("no engine")
        connect.tap()
        XCTAssert(app.navigationBars["Quotas"].waitForExistence(timeout: 5))
        XCTAssertFalse(connect.exists)
    }

    /// To look at: nothing may be cut.
    func testVeryLargeText() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SUBA_SHOTS"] == nil, "SUBA_SHOTS is not set")
        try pairOnce()
        for page in ["tasks", "files", "settings"] + ["application", "notifications", "permissions", "usage", "secrets", "tools", "memory", "tidying", "devices", "server"].map({ "settings/\($0)" }) {
            open(page, Self.largest)
            _ = app.activityIndicators.firstMatch.waitForNonExistence(timeout: 5)
            let name = "large-" + page.replacing("/", with: "-")
            try shoot(name)
            app.swipeUp()
            try shoot(name + "-2")
        }
        for (name, page, way) in [("agent", "settings", ["Assistant"]), ("avatar", "settings", ["Assistant", "Changer l’avatar"]), ("new", "settings", ["Nouvel agent"])] {
            open(page, Self.largest)
            way.forEach { tap($0) }
            for part in 1...3 {
                try shoot("large-\(name)-\(part)")
                app.swipeUp()
            }
        }
        let proxy = try await Proxy(to: server.port)
        proxy.close()
        Self.isPaired = false
        app.launchArguments = try ["-unpair", "YES", "-open", server.link(port: proxy.port).absoluteString] + Self.largest
        app.launch()
        XCTAssert(app.buttons["retry"].waitForExistence(timeout: 20))
        for part in 1...4 {
            try shoot("large-pairing-\(part)")
            app.swipeUp()
        }
    }
}
