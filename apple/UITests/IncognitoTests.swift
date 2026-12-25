import SubaCore
import SubaTesting
import XCTest

/// What `/` offers, and a conversation that leaves nothing. The proof that nothing is left on the disk needs to read the disk of
/// the simulator: it is made from the Mac, after `testNothingStays` and `testWitness`, with the word of `TEST_RUNNER_SUBA_WORD`.
final class IncognitoTests: TrialCase {
    private let word = ProcessInfo.processInfo.environment["SUBA_WORD"] ?? "fantome\(Int.random(in: 0..<1_000_000))"

    override func setUp() async throws {
        try await super.setUp()
        try server.set(mode: "ok")
        try launchPaired()
        // Of the pairing: the list has no agent before the first connection.
        XCTAssert(app.buttons["Nouvelle discussion"].waitForExistence(timeout: 10))
    }

    private var toggle: XCUIElement { app.descendants(matching: .any)["incognito"].firstMatch }

    private func turn(private isPrivate: Bool) {
        wait(for: [expectation(for: NSPredicate(format: "exists == true AND isEnabled == true"), evaluatedWith: toggle)], timeout: 20)
        toggle.tap()
        let welcome = app.descendants(matching: .any)["incognito-welcome"].firstMatch
        XCTAssert(isPrivate ? welcome.waitForExistence(timeout: 5) : welcome.waitForNonExistence(timeout: 5))
    }

    private func startIncognito() {
        startConversation()
        turn(private: true)
    }

    private func keep() {
        app.buttons["details"].tap()
        let keep = app.buttons["keep"]
        for _ in 0..<4 where !(keep.waitForExistence(timeout: 2) && keep.isHittable) { app.swipeUp() }
        keep.tap()
        XCTAssert(keep.waitForNonExistence(timeout: 10))
    }

    private func leaveChat() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 5))
    }

    /// Long enough for iOS to take its picture of the app.
    private func lookElsewhere() {
        XCUIDevice.shared.press(.home)
        XCTAssert(app.wait(for: .runningBackgroundSuspended, timeout: 20) || app.state == .runningBackground)
    }

    private func attachPhoto() {
        app.buttons["attach"].firstMatch.tap()
        app.buttons["Photo ou vidéo"].firstMatch.tap()
        let photo = app.scrollViews.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).firstMatch
        XCTAssert(photo.waitForExistence(timeout: 15), "a photo to choose")
        photo.tap()
        app.buttons.matching(NSPredicate(format: "identifier == 'Add' OR label IN {'Ajouter', 'Terminé'}")).firstMatch.tap()
    }

    private func sayVoiceNote() {
        let microphone = app.descendants(matching: .any)["microphone"].firstMatch
        XCTAssert(microphone.waitForExistence(timeout: 5))
        microphone.press(forDuration: 6)  // it can take more than a second to open
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Autoriser"].firstMatch
        if allow.waitForExistence(timeout: 2) {
            allow.tap()
            microphone.press(forDuration: 6)  // it can take more than a second to open
        }
    }

    /// The same words, the same photo and the same voice, in a conversation of each kind.
    private func talk() throws {
        write("SAY réponse \(word)")
        waitFor("réponse \(word)")
        attachPhoto()
        let send = app.buttons["send"]
        wait(for: [expectation(for: NSPredicate(format: "exists == true AND isEnabled == true"), evaluatedWith: send)], timeout: 20)  // it is prepared
        send.tap()
        XCTAssert(app.buttons["send"].waitForNonExistence(timeout: 20), "the photo has not left")
        sayVoiceNote()
        XCTAssert(app.buttons["voice-play"].firstMatch.waitForExistence(timeout: 20), "the voice note")
    }

    func testNothingStays() throws {
        startIncognito()
        try shoot("incognito-empty")
        try talk()
        XCTAssertFalse(toggle.exists, "too late to change")
        try shoot("incognito")
        field.tap()
        field.typeText("brouillon \(word)")
        lookElsewhere()
        app.activate()
        XCTAssert(app.buttons["voice-play"].firstMatch.waitForExistence(timeout: 10), "it is still there after another app")
        XCTAssertEqual(field.value as? String, "brouillon \(word)")
        leaveChat()
        XCTAssertFalse(discussion(word).exists)
        app.terminate()
    }

    /// What was written, and seen by iOS, before the conversation became private.
    func testMadePrivate() throws {
        startConversation()
        try shoot("new")
        field.tap()
        field.typeText("premiers mots \(word)")
        turn(private: true)
        app.typeText(", et la suite")  // the keyboard is still there
        turn(private: false)
        attachPhoto()
        turn(private: true)  // once the photo is prepared
        turn(private: false)
        lookElsewhere()
        app.activate()
        turn(private: true)
        try shoot("made-private")
        XCTAssertEqual(field.value as? String, "premiers mots \(word), et la suite")
        app.buttons["send"].tap()
        allowNotifications()
        XCTAssert(app.buttons["listen"].waitForExistence(timeout: 20), "the answer")
        XCTAssertFalse(toggle.exists, "too late to change")
        lookElsewhere()
        app.activate()
        XCTAssert(app.buttons["listen"].waitForExistence(timeout: 10))
        leaveChat()
        XCTAssertFalse(discussion(word).exists)
        app.terminate()
    }

    func testWitness() throws {
        startConversation()
        try talk()
        lookElsewhere()
        app.terminate()
    }

    /// Killed in the middle: neither the disk nor the server has it after the next launch.
    func testKilled() async throws {
        startIncognito()
        write("SAY réponse \(word)")
        waitFor("réponse \(word)")
        app.terminate()
        relaunch()
        XCTAssert(app.buttons["Nouvelle discussion"].waitForExistence(timeout: 10))
        XCTAssertFalse(discussion(word).exists)
    }

    func testKeep() throws {
        startIncognito()
        write("SAY gardée \(word)")
        waitFor("gardée \(word)")
        field.tap()
        field.typeText("la suite")
        app.buttons["details"].tap()
        XCTAssert(app.buttons["details-agent"].waitForExistence(timeout: 5))
        app.swipeUp()
        try shoot("incognito-details")
        app.navigationBars["Détails"].buttons.firstMatch.tap()
        keep()
        waitFor("gardée \(word)")
        XCTAssertEqual(field.value as? String, "la suite")
        // A title with a menu is a button.
        let title = app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "SAY gardée \(word)")).firstMatch
        XCTAssert(title.waitForExistence(timeout: 5), "its title")
        try shoot("kept")
        leaveChat()
        XCTAssert(discussion(word).waitForExistence(timeout: 5))
        relaunch()
        XCTAssert(discussion(word).waitForExistence(timeout: 10))
    }

    /// The files are on the disk, and the place is not. The position needs `xcrun simctl location SIMULATOR set 45.764,4.8357` before.
    func testKeepWithThePlace() async throws {
        startIncognito()
        write("SAY gardée \(word)")
        waitFor("gardée \(word)")
        app.buttons["attach"].firstMatch.tap()
        app.buttons["Position"].firstMatch.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Autoriser lorsque l’app est active"].firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        let place = app.buttons["Retirer Ma position"]
        XCTAssert(place.waitForExistence(timeout: 20), "the position")
        keep()
        XCTAssert(place.waitForExistence(timeout: 5), "it is still there")
        write("SAY ici \(word)")
        waitFor("ici \(word)")
        let other = try await otherDevice(), found = try await other.search("ici \(word)")
        let messages = try await other.messages(XCTUnwrap(found.first?.conversation), around: 100)
        XCTAssert(messages.contains { $0.shared?.contains("45.76") == true }, "it has left with the message")
    }

    /// `/stop` for an agent that has just ended is not a message. And the iPhone reads by itself: see the log of the server.
    func testStopAndListen() throws {
        startIncognito()
        write("HOLD \(word)")
        XCTAssert(app.buttons["stop"].waitForExistence(timeout: 10))
        try shoot("incognito-work")
        write("/stop")
        XCTAssert(app.buttons["stop"].waitForNonExistence(timeout: 10))
        for _ in 0..<2 { write("/stop") }
        XCTAssertFalse(app.buttons["send"].exists, "the field is empty")
        write("SAY Une réponse assez longue pour avoir le temps de l’écouter, puis de la mettre en pause.")
        XCTAssert(app.buttons["listen"].waitForExistence(timeout: 15))
        XCTAssertFalse(text("/stop").exists)
        app.buttons["listen"].tap()
        wait(for: [expectation(for: NSPredicate(format: "label == 'Mettre en pause'"), evaluatedWith: app.buttons["listen"])], timeout: 20)
        try shoot("incognito-listening")
        app.buttons["listen"].tap()
        leaveChat()
    }

    func testAVoiceNoteThatDoesNotLeave() async throws {
        let proxy = try await Proxy(to: server.port)
        try launchPaired(port: proxy.port)
        startIncognito()
        write("SAY avant \(word)")
        waitFor("avant \(word)")
        proxy.close()
        sayVoiceNote()
        // The words of the simulator's microphone, if it has any, are in the field.
        let notice = app.descendants(matching: .any)["voice-notice"].firstMatch
        XCTAssert(notice.waitForExistence(timeout: 60))
        try shoot("incognito-voice-lost")
        XCTAssertFalse(app.staticTexts["Ça n’a pas marché. Un vocal déjà enregistré n’est pas perdu."].exists)
        XCTAssertFalse(app.buttons["voice-play"].exists)
    }

    func testCommands() throws {
        startConversation()
        field.tap()
        field.typeText("/")
        XCTAssert(app.buttons["command-new"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["command-btw"].exists, "there is nothing to go on from")
        let ofServer = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'command-' AND NOT identifier IN {'command-new', 'command-stop', 'command-btw'}"))
        XCTAssert(ofServer.firstMatch.waitForExistence(timeout: 10), "those of the server")
        try shoot("commands")
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        write("SAY premier \(word)")
        waitFor("premier \(word)")
        field.tap()
        field.typeText("/b")
        app.buttons["command-btw"].tap()
        field.typeText("SAY aparté")
        app.buttons["send"].tap()
        waitFor("aparté")
        waitFor("premier \(word)")
        field.tap()
        field.typeText("/new")
        app.buttons["command-new"].tap()
        XCTAssert(text("aparté").waitForNonExistence(timeout: 5))
        XCTAssertNotEqual(field.value as? String, "/new")
    }
}
