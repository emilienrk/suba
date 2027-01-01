import SQLite3
import SubaCore
import SubaTesting
import XCTest

/// The audit of Xcode on each screen outside of a conversation, in both themes. With `TEST_RUNNER_SUBA_SHOTS`, `testVeryLargeText`
/// takes a picture of each one with the largest text.
final class AccessibilityTests: AuditCase {
    func testPairing() async throws {
        Self.isPaired = false
        let proxy = try await Proxy(to: server.port)
        proxy.close()
        for theme in ["light", "dark"] {
            app.launchArguments = ["-unpair", "YES", "-theme", theme] + TrialCase.onTheList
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

    /// Of an agent, and of another that was deleted since, for which the CLI did not tell it all.
    func testUsageHistory() throws {
        func run(_ order: String) throws {
            var database: OpaquePointer?
            XCTAssertEqual(sqlite3_open(server.database.path(percentEncoded: false), &database), SQLITE_OK)
            defer { sqlite3_close(database) }
            sqlite3_busy_timeout(database, 5_000)
            XCTAssertEqual(sqlite3_exec(database, order, nil, nil, nil), SQLITE_OK)
        }
        try pairOnce()
        try run("DELETE FROM usage")
        defer { try? run("DELETE FROM usage") }
        open("settings/usage", [])
        tap("Historique")
        XCTAssert(app.staticTexts["Rien pour l’instant"].waitForExistence(timeout: 10))
        try shoot("usage-history-empty")
        try run("""
            WITH RECURSIVE past (n) AS (VALUES (0) UNION ALL SELECT n + 1 FROM past WHERE n < 28)
            INSERT INTO usage SELECT date('now', 'localtime', -n || ' days'), agent, 'claude', 'opus', 40000 + n * 9173 % 70000,
                12000 + n * 3571 % 20000, 2000000, 60000, agent = '' FROM past, (SELECT 'assistant' AS agent UNION ALL SELECT '')
            WHERE n % 5 != 3 AND (agent != '' OR n > 3)
            """)
        try audit(page: "settings/usage-history", ready: "Agents supprimés")
        app.segmentedControls.buttons["30 jours"].tap()
        try shoot("usage-history-month")
        open("settings/usage", Self.largest)
        tap("Historique")
        XCTAssert(app.segmentedControls.firstMatch.waitForExistence(timeout: 10))
        for part in 1...3 {
            try shoot("large-usage-history-\(part)")
            app.swipeUp()
        }
    }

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
        app.launchArguments = try ["-unpair", "YES", "-open", server.link(port: proxy.port).absoluteString] + TrialCase.onTheList + Self.largest
        app.launch()
        XCTAssert(app.buttons["retry"].waitForExistence(timeout: 20))
        for part in 1...4 {
            try shoot("large-pairing-\(part)")
            app.swipeUp()
        }
    }
}
