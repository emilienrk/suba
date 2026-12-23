import SubaCore
import SubaTesting
import XCTest

/// Settings: Notifications, Autorisations and Appareils.
final class PagesTests: TrialCase {
    private func iPhone(_ api: API) async throws -> Device? {
        try await api.devices().filter { $0.id != api.pairing.device && $0.name != "Autre" }.max { $0.createdAt < $1.createdAt }
    }

    private func toggle(_ name: String) -> XCUIElement { app.switches[name].switches.firstMatch }

    func testWhatItRingsFor() async throws {
        try launchPaired()
        let api = try await otherDevice()
        relaunch(page: "suba://settings/notifications")
        XCTAssert(toggle("Masquer le contenu").waitForExistence(timeout: 10))
        for name in ["Tâches réussies", "Masquer le contenu"] { toggle(name).tap() }
        for _ in 0..<50 {
            if let notify = try await iPhone(api)?.notify, !notify.tasks, notify.hide, notify.answers { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let notify = try await iPhone(api)?.notify
        XCTAssert(notify?.tasks == false && notify?.hide == true && notify?.answers == true && notify?.questions == true)
        relaunch(page: "suba://settings/notifications")
        XCTAssert(toggle("Masquer le contenu").waitForExistence(timeout: 10))
        XCTAssertEqual(toggle("Masquer le contenu").value as? String, "1")
        XCTAssertEqual(toggle("Tâches réussies").value as? String, "0")
    }

    func testRemoveADevice() async throws {
        try launchPaired()
        let api = try await otherDevice()
        for device in try await api.devices() where device.name == "Autre" { try await api.removeDevice(device.id) }
        _ = try await API.pair(XCTUnwrap(PairingLink(server.link())), name: "Autre")
        relaunch(page: "suba://settings/devices")
        waitFor("Cet iPhone")
        waitFor("Autre")
        app.buttons.matching(NSPredicate(format: "label == 'Retirer' AND identifier == 'remove-Autre'")).firstMatch.tap()
        XCTAssert(app.staticTexts["Retirer « Autre » ?"].waitForExistence(timeout: 5))
        app.buttons["Retirer"].firstMatch.tap()
        XCTAssert(text("Autre").waitForNonExistence(timeout: 10))
        let names = try await api.devices().map(\.name)
        XCTAssertFalse(names.contains("Autre"))
    }

    func testPictures() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SUBA_SHOTS"] == nil, "SUBA_SHOTS is not set")
        let api = try await otherDevice()
        for device in try await api.devices() where device.id != api.pairing.device { try await api.removeDevice(device.id) }
        try launchPaired()
        for theme in ["dark", "light"] {
            for page in ["notifications", "permissions", "devices"] {
                app.terminate()
                app.launchArguments = ["-theme", theme, "-open", "suba://settings/\(page)"]
                app.launch()
                try await Task.sleep(for: .seconds(2))
                if page == "devices" { text("Ajouter un appareil").tap(); try await Task.sleep(for: .seconds(1)) }
                try shoot("page-\(page)-\(theme)")
            }
        }
    }
}
