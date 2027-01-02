import SubaCore
import SubaTesting
import XCTest

/// The Live Activities, on the lock screen and in the Dynamic Island. Without Apple, the app alone keeps them up to date.
final class ActivityTests: OutsideCase {
    private var isLocked = false
    private var held: [String] = []
    private var resumed: [String] = []
    private var other: API!

    override func setUp() async throws {
        try await super.setUp()
        other = try await otherDevice()
        try launchPaired()
    }

    override func tearDown() async throws {
        if isLocked { unlock() }
        for name in held { try server.release(name) }
        try server.set(mode: "ok")
        for conversation in resumed { try? await other.stop(conversation) }
        try await super.tearDown()
    }

    /// In a new conversation, whose agent then works until the end of the test.
    private func start(_ text: String) throws {
        startConversation()
        write(text)
        try need(app.buttons["stop"], "the work of the agent")
        app.navigationBars.buttons.firstMatch.tap()
    }

    private func hold(_ words: String) -> String {
        held.append("\(words) \(Int.random(in: 0..<1_000_000))")
        return held.last!
    }

    private func lock() {
        press()
        press()  // the lock screen, lit
        isLocked = true
        for question in ["Autoriser", "Toujours autoriser"] where springboard.buttons[question].waitForExistence(timeout: 1) {
            springboard.buttons[question].tap()
        }
    }

    private func unlock() {
        press()
        press()
        XCUIDevice.shared.press(.home)
        isLocked = false
    }

    private func press() {
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Thread.sleep(forTimeInterval: 1)
    }

    /// The button of the activity that has this title: they are one above the other.
    private func button(_ name: String, of title: String) throws -> XCUIElement {
        let words = try need(springboard.staticTexts[title].firstMatch, "the activity « \(title) »")
        try need(springboard.buttons[name].firstMatch, "the button « \(name) »")
        return springboard.buttons.matching(identifier: name).allElementsBoundByIndex.min {
            abs($0.frame.midY - words.frame.midY) < abs($1.frame.midY - words.frame.midY)
        }!
    }

    /// The last answer in the conversation that begins with these words.
    private func answer(_ words: String, _ isIt: (Message) -> Bool) async throws -> Message? {
        for _ in 0..<100 {
            if let found = try await other.search(words).first,
               let last = try await other.messages(found.conversation, around: 1).last(where: { $0.role == .agent }), isIt(last) { return last }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// iOS puts them in a pile, which a touch spreads. This one is on top.
    private func spread(_ title: String) async throws {
        try need(springboard.staticTexts[title].firstMatch, "the activities").tap()
        try await Task.sleep(for: .seconds(1))
    }

    private func showIsland(_ name: String) async throws {
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(1.5))
        try shoot("island-\(name)")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).press(forDuration: 1)
        try await Task.sleep(for: .seconds(1))
        try shoot("island-\(name)-open")
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(1))
    }

    func testStopTheRightOneThenResume() async throws {
        let (first, second) = (hold("vélos"), hold("photos"))
        try start("HOLD \(first)")
        try start("HOLD \(second)")
        try await showIsland("two")
        lock()
        try await spread("HOLD \(first)")
        try shoot("lock-two")
        try need(springboard.staticTexts["Looking."].firstMatch, "what the agent said before it went on working")
        try button("Arrêter", of: "HOLD \(first)").tap()
        let stopped = try await answer(first) { $0.status == .stopped }
        XCTAssertNotNil(stopped, "the first one was not stopped")
        try need(springboard.buttons["Reprendre"], "« Reprendre »")
        let untouched = try await answer(second) { _ in true }
        XCTAssertEqual(untouched?.status, .running)
        try shoot("lock-stopped")
        try server.set(mode: "slow")
        try button("Reprendre", of: "HOLD \(first)").tap()
        let resumed = try await answer(first) { $0.status == .running && $0.id != stopped?.id }
        XCTAssertNotNil(resumed, "it did not go on")
        self.resumed = [resumed?.conversation ?? ""]
        XCTAssert(springboard.buttons["Reprendre"].waitForNonExistence(timeout: 10))
        try await spread("HOLD \(second)")
        try shoot("lock-resumed")
        _ = try button("Arrêter", of: "HOLD \(first)")
        XCTAssertFalse(app.state == .runningForeground)
    }

    func testAnswerAQuestion() async throws {
        let title = "Je relance \(Int.random(in: 0..<1_000_000)) ?"
        try start(#"TOOL ask_user {"question": "\#(title) La place est libérée, et la dernière copie date d’hier soir.", "options": ["Maintenant", "Cette nuit", "Jamais", "Demain"]}"#)
        try await showIsland("question")
        lock()
        try need(springboard.buttons["Cette nuit"], "the options")
        XCTAssertFalse(springboard.buttons["Demain"].exists)
        try shoot("lock-question")
        springboard.buttons["Cette nuit"].tap()
        let answer = try await answer(title) { $0.status == .done }
        XCTAssertEqual(answer?.text, "Cette nuit")
        XCTAssert(springboard.buttons["Cette nuit"].waitForNonExistence(timeout: 10))
        try shoot("lock-over")
    }

    /// Its title and its words leave the lock screen as soon as it is locked.
    func testALockedConversation() async throws {
        let words = hold("zanzibar")
        try start("HOLD \(words)")
        let found = try await other.search(words).first
        let conversation = try XCTUnwrap(found).conversation
        try await other.changeConversations([conversation], ConversationChanges(locked: true))
        try need(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Verrouillée'")).firstMatch, "the lock in the list")
        lock()
        try need(springboard.staticTexts["Un agent travaille"], "the hidden activity")
        XCTAssertFalse(springboard.staticTexts["HOLD \(words)"].exists)
        XCTAssertFalse(springboard.staticTexts["Looking."].exists)
        try shoot("lock-hidden")
    }
}
