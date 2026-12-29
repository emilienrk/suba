import notify
import SubaCore
import SubaTesting
import XCTest

/// The app against a trial server, which `TEST_RUNNER_SUBA_TRIAL_PORT` and `TEST_RUNNER_SUBA_TRIAL_FOLDER` give to xcodebuild.
@MainActor
class TrialCase: XCTestCase {
    let app = XCUIApplication()
    private(set) var server: TrialServer!
    /// What the user would have chosen in « Réglages », as arguments.
    var choices: [String] = []

    override func setUp() async throws {
        continueAfterFailure = false
        server = try TrialServer()
    }

    /// Opens the app as on a new iPhone, then pairs it. With the port of a `Proxy`, its network can be cut.
    func launchPaired(port: UInt16? = nil) throws {
        try launch(link: server.link(port: port))
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 15), "the app is not paired")
    }

    /// `dark` or `light`, for the pictures. That of iOS without it.
    private var theme: [String] { ProcessInfo.processInfo.environment["SUBA_THEME"].map { ["-theme", $0] } ?? [] }

    /// The app opens on its list, and not where it was left nor on a first conversation.
    static let onTheList = ["-lastPlace", "discussions"]

    func launch(link: URL) throws {
        app.launchArguments = theme + choices + Self.onTheList + ["-unpair", "YES", "-open", link.absoluteString]
        app.launch()
    }

    /// Opens it again, as it was left. `page` is a `suba://` address.
    func relaunch(page: String? = nil) {
        app.terminate()
        app.launchArguments = theme + choices + Self.onTheList + (page.map { ["-open", $0] } ?? [])
        app.launch()
    }

    /// Another device of the same user, to act on the server without the app.
    func otherDevice() async throws -> API {
        let link = try XCTUnwrap(PairingLink(server.link()))
        return API(try await API.pair(link, name: "Le Mac"))
    }

    func startConversation(with agent: String = "Assistant") {
        app.buttons["Nouvelle discussion"].tap()
        let choice = app.buttons.containing(.staticText, identifier: agent).element(boundBy: 0)
        if app.staticTexts["Parler à qui ?"].waitForExistence(timeout: 2) { choice.tap() }
        XCTAssert(field.waitForExistence(timeout: 5))
    }

    var field: XCUIElement { app.descendants(matching: .any)["field"].firstMatch }

    func write(_ text: String) {
        field.tap()
        field.typeText(text)
        app.buttons["send"].tap()
        allowNotifications()
    }

    private static var isAllowed = false

    /// The first message ever is what makes iOS ask. Until it has its answer, the app is not active.
    func allowNotifications() {
        guard !Self.isAllowed else { return }
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Autoriser"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        Self.isAllowed = true
    }

    var unique: String { String(Int.random(in: 100_000..<1_000_000)) }

    /// Not at once: the stream brings what the server has just done.
    func eventually(_ what: String, _ condition: () async throws -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<60 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail(what, file: file, line: line)
    }

    func text(_ text: String) -> XCUIElement { app.staticTexts[text].firstMatch }

    /// A line of the list, by some of its words.
    func discussion(_ words: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'discussion' AND label CONTAINS %@", words)).firstMatch
    }

    func waitFor(_ text: String, _ timeout: TimeInterval = 15) {
        XCTAssert(self.text(text).waitForExistence(timeout: timeout), "« \(text) » is not on the screen")
    }

    /// A screenshot in the folder of `TEST_RUNNER_SUBA_SHOTS`, to look at. Does nothing without it.
    func shoot(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["SUBA_SHOTS"] else { return }
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }

    /// A face that shows before iOS looks for it is not seen, and nothing tells when it does.
    func showFace(toRead word: String) {
        for _ in 0..<10 {
            FaceID.match()
            if text(word).waitForExistence(timeout: 1.5) { return }
        }
        XCTFail("« \(word) » is still locked")
    }

    /// Face ID in the simulator: it has to be enrolled before the app asks for it.
    enum FaceID {
        static func enroll() { post("com.apple.BiometricKit.enrollmentChanged", 1) }
        static func match() { post("com.apple.BiometricKit_Sim.pearl.match", nil) }

        private static func post(_ name: String, _ state: UInt64?) {
            var token: Int32 = 0
            notify_register_check(name, &token)
            if let state { notify_set_state(token, state) }
            notify_post(name)
            notify_cancel(token)
        }
    }
}
