import AppIntentsTesting
import SubaCore
import SubaTesting
import XCTest

/// The Action button: iOS runs its intent, as the button does. The simulator has no model, so the app hears what `-hear` says.
final class DictationTests: OutsideCase {
    private var other: API!
    private let words = "café \(Int.random(in: 0..<1_000_000))"

    override func setUp() async throws {
        try await super.setUp()
        other = try await otherDevice()
        try launchPaired()
    }

    private func reopen(_ arguments: [String]) {
        app.terminate()
        app.launchArguments = arguments
        app.launch()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 15))
    }

    private var intents: IntentDefinitions {
        IntentDefinitions(bundleIdentifier: String(Bundle(for: Self.self).bundleIdentifier!.dropLast(".uitests".count)))
    }

    private func press(agent: AnyAppEntity? = nil) async throws {
        let intent = intents.intents["DictateIntent"]
        _ = try await (agent.map { intent.makeIntent(agent: $0) } ?? intent.makeIntent()).run()
    }

    private func leaveTheApp() async throws {
        XCUIDevice.shared.press(.home)
        XCTAssert(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
    }

    /// The answer to what was dictated, as another device sees it.
    private func answer(to words: String) async throws -> (conversation: String, text: String)? {
        for _ in 0..<150 {
            if let found = try await other.search(words).first,
               let last = try await other.messages(found.conversation, around: 1).last(where: { $0.role == .agent && $0.status == .done }) {
                return (found.conversation, last.text)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private func isOnTheServer(_ words: String) async throws -> Bool { try await !other.search(words).isEmpty }

    /// The first press is on the screen: iOS only allows the activity from the background to the real button and to Shortcuts, and
    /// not to a test.
    private func dictateThenLeave(_ arguments: [String] = []) async throws {
        reopen(["-hear", "SAY \(words)"] + arguments)
        try await press()
        waitFor("Assistant t’écoute")
        XCUIDevice.shared.press(.home)
    }

    private func openIsland(on title: String = "Assistant t’écoute") async throws {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).press(forDuration: 1)
        try need(springboard.staticTexts[title], "the island « \(title) »")
        try need(springboard.staticTexts["SAY \(words)"], "what is said")
    }

    func testTheSecondPressSendsWithoutTheApp() async throws {
        try await dictateThenLeave()
        try await openIsland()
        try shoot("dictation-island")
        XCUIDevice.shared.press(.home)
        try await press()
        let answer = try await answer(to: words)
        XCTAssertEqual(answer?.text, words)
        XCTAssertFalse(app.state == .runningForeground, "the app came on the screen")
    }

    func testCancelFromTheIsland() async throws {
        try await dictateThenLeave()
        try await openIsland()
        try need(springboard.buttons["Annuler"], "« Annuler »").tap()
        XCTAssert(springboard.staticTexts["SAY \(words)"].waitForNonExistence(timeout: 5))
        app.activate()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 5))
        XCTAssertFalse(text("SAY \(words)").exists)
        let isSent = try await isOnTheServer(words)
        XCTAssertFalse(isSent)
    }

    func testItWaitsForAChoiceAfterTheLimit() async throws {
        try await dictateThenLeave(["-limit", "5"])
        try need(springboard.staticTexts["Envoyer ce message ?"], "the choice, which iOS unfolds")
        try shoot("dictation-limit")
        let isSent = try await isOnTheServer(words)
        XCTAssertFalse(isSent)
        if !springboard.buttons["Envoyer"].isHittable { try await openIsland(on: "Envoyer ce message ?") }
        springboard.buttons["Envoyer"].tap()
        let answer = try await answer(to: words)
        XCTAssertEqual(answer?.text, words)
    }

    /// iOS starts it again for the button of the activity, in the background.
    func testTheAppDiesAndTheIslandSends() async throws {
        try await dictateThenLeave()
        try await openIsland()
        XCUIDevice.shared.press(.home)
        app.terminate()
        try await openIsland()
        springboard.buttons["Envoyer"].tap()
        let answer = try await answer(to: words)
        XCTAssertEqual(answer?.text, words)
        XCTAssertFalse(app.state == .runningForeground, "the app came on the screen")
    }

    func testTheAppDiesAndAsksWhenItOpens() async throws {
        try await dictateThenLeave()
        try await openIsland()
        reopen([])
        waitFor("Envoyer ce message ?")
        waitFor("SAY \(words)")
        try shoot("dictation-left")
        app.buttons["Envoyer"].tap()
        waitFor(words)
    }

    func testOnTheScreenOverASheet() async throws {
        reopen(["-hear", "SAY \(words)"])
        app.buttons["Nouvelle discussion"].tap()
        try await press()
        waitFor("Assistant t’écoute")
        waitFor("SAY \(words)")
        try shoot("dictation-screen")
        try await press()
        waitFor(words)
        XCTAssertFalse(text("Assistant t’écoute").exists)
    }

    /// The voice notes that came to the server since `before`.
    private func notes(after before: [File]) async throws -> [File] {
        for _ in 0..<100 {
            let new = try await other.files(kind: .voice).filter { file in !before.contains { $0.id == file.id } }
            if !new.isEmpty { return new }
            try await Task.sleep(for: .milliseconds(100))
        }
        return []
    }

    /// The first press waits for the answer of the user.
    private func pressWithoutTheRight(then button: String) async throws {
        app.resetAuthorizationStatus(for: .microphone)
        reopen([])
        try await leaveTheApp()
        // Not on the main actor, which the wait below holds.
        let intent = intents.intents["DictateIntent"].makeIntent()
        let pressing = Task.detached { _ = try await intent.run() }
        XCTAssert(app.wait(for: .runningForeground, timeout: 10))
        try need(springboard.alerts.buttons[button].firstMatch, "the alert with « \(button) »").tap()
        try await pressing.value
    }

    /// Without the right to the microphone, the background is not enough: the app comes, and says why.
    func testItOpensTheAppWhenItCannotListenAlone() async throws {
        try await pressWithoutTheRight(then: "Ne pas autoriser")
        waitFor("Personne ne t’écoute")
        try shoot("dictation-refused")
        app.buttons["Fermer"].tap()
        XCTAssert(text("Personne ne t’écoute").waitForNonExistence(timeout: 5))
    }

    /// The simulator has no model, like an iPhone that does not know the language.
    func testAVoiceNoteWithoutAModel() async throws {
        let before = try await other.files(kind: .voice)
        try await pressWithoutTheRight(then: "Autoriser")
        waitFor("Cet iPhone ne sait pas écrire cette langue : ce sera un vocal.")
        waitFor("0:02")
        try shoot("dictation-voice")
        try await press()
        XCTAssert(field.waitForExistence(timeout: 10), "its conversation")
        let sent = try await notes(after: before)
        XCTAssertEqual(sent.count, 1)
        XCTAssertGreaterThan(sent.first?.info.seconds ?? 0, 1.5)
    }

    /// Nothing of a voice note is lost either: the app asks when it opens.
    func testTheAppDiesDuringAVoiceNote() async throws {
        let before = try await other.files(kind: .voice)
        try await pressWithoutTheRight(then: "Autoriser")
        waitFor("0:02")
        reopen([])
        waitFor("Envoyer ce message ?")
        app.buttons["Envoyer"].tap()
        XCTAssert(field.waitForExistence(timeout: 10), "its conversation")
        let sent = try await notes(after: before)
        XCTAssertEqual(sent.count, 1)
    }

    func testTheAgentOfTheShortcut() async throws {
        var changes = AgentChanges()
        (changes.name, changes.description, changes.backend) = ("Coach \(Int.random(in: 0..<1_000))", "", "claude")
        let coach = try await other.addAgent(changes)
        reopen(["-hear", "SAY \(words)"])
        let agents = intents.entities["AgentEntity"]
        for _ in 0..<50 where try await agents.entities(identifiers: [coach.id]).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        try await press(agent: agents.makeReference(identifier: coach.id))
        waitFor("\(coach.name) t’écoute")
        waitFor("SAY \(words)")
        try await press()
        waitFor(words)
        try await other.deleteAgent(coach.id)
    }
}
