import SubaCore
import SubaTesting
import XCTest

/// A picture of each screen, in both themes, to compare with the mockup. Only with `TEST_RUNNER_SUBA_SHOTS`.
final class ScreensTests: TrialCase {
    func testLight() async throws { try await goThrough("light") }
    func testDark() async throws { try await goThrough("dark") }

    private func goThrough(_ theme: String) async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SUBA_SHOTS"] == nil, "SUBA_SHOTS is not set")
        let proxy = try await Proxy(to: server.port)
        app.launchArguments = ["-unpair", "YES", "-theme", theme] + TrialCase.onTheList
        app.launch()
        waitFor("Relier cet iPhone à ton serveur")
        try shoot("\(theme)-pair")
        app.launchArguments = try ["-unpair", "YES", "-theme", theme, "-open", server.link(port: proxy.port).absoluteString] + TrialCase.onTheList
        app.launch()
        XCTAssert(app.buttons["Nouvelle discussion"].waitForExistence(timeout: 15))
        app.buttons["Nouvelle discussion"].tap()
        if app.staticTexts["Parler à qui ?"].waitForExistence(timeout: 2) {
            try await Task.sleep(for: .seconds(1))
            try shoot("\(theme)-agents")
            app.buttons.containing(.staticText, identifier: "Assistant").element(boundBy: 0).tap()
        }
        write("SAY ## Le disque est plein\\n\\nLes anciennes copies ne partent plus :\\n\\n| Dossier | Avant |\\n|---|---|\\n| Photos | 412 |\\n| Bases | 318 |")
        waitFor("Le disque est plein")
        app.buttons["work"].firstMatch.tap()
        waitFor("ls projects")
        try shoot("\(theme)-chat")
        // By its first line. Unfolded, the steps push what is next under the field.
        app.buttons["work"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.1)).tap()
        app.buttons["more"].firstMatch.tap()
        XCTAssert(app.buttons["Sélectionner le texte"].waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(0.5))
        try shoot("\(theme)-menu")
        app.buttons["Copier"].firstMatch.tap()
        proxy.close()
        try await Task.sleep(for: .seconds(4))
        write("Un message écrit sans réseau, un peu long, pour voir la petite horloge à côté de la bulle")
        try await Task.sleep(for: .seconds(1.5))
        try shoot("\(theme)-offline")
        app.launchArguments = ["-theme", theme] + TrialCase.onTheList
        app.launch()
        let search = app.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 10))
        try await Task.sleep(for: .seconds(4))
        try shoot("\(theme)-list")
        search.tap()
        search.typeText("disque")
        try await Task.sleep(for: .seconds(1))
        try shoot("\(theme)-search")
        for page in ["application", "server"] {
            app.launchArguments = ["-theme", theme, "-open", "suba://settings/\(page)"]
            app.launch()
            try await Task.sleep(for: .seconds(1.5))
            try shoot("\(theme)-\(page)")
        }
        app.launchArguments = ["-theme", theme, "-open", "suba://tasks"]
        app.launch()
        try await Task.sleep(for: .seconds(1.5))
        try shoot("\(theme)-tasks")
    }
}
