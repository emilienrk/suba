import SubaCore
import SubaTesting
import XCTest

/// The voice in a conversation. The simulator has no model of speech: a dictation hears what `-hear` says, and a voice note leaves
/// without its words.
final class VoiceTests: OutsideCase {
    private var microphone: XCUIElement { app.descendants(matching: .any)["microphone"].firstMatch }
    private var notes: XCUIElementQuery { app.buttons.matching(identifier: "voice-play") }
    private var time: XCUIElement { app.staticTexts["voice-time"] }

    /// Slides far enough to lock the recording. The microphone can take more than a second to open: something is said once the time runs.
    private func lock() {
        microphone.center.press(forDuration: 1, thenDragTo: microphone.withOffset(dx: 0, dy: -140))
        wait(for: [expectation(for: NSPredicate(format: "label != '0:00'"), evaluatedWith: time)], timeout: 10)
    }

    private func cancel() {
        microphone.center.press(forDuration: 1, thenDragTo: microphone.withOffset(dx: -220, dy: 0))
    }

    private func count(_ expected: Int) {
        let isThere = expectation(for: NSPredicate(format: "count == \(expected)"), evaluatedWith: notes)
        wait(for: [isThere], timeout: 10)
    }

    func testDictateInTheField() throws {
        try launchPaired()
        reopen(["-hear", "SAY bonjour à toi"])
        startConversation()
        XCTAssertFalse(app.buttons["send"].exists, "the arrow is there with an empty field")
        microphone.tap()
        let heard = expectation(for: NSPredicate(format: "value CONTAINS 'bonjour à toi'"), evaluatedWith: field)
        wait(for: [heard], timeout: 10)
        try shoot("voice-dictating")
        microphone.tap()
        try need(app.buttons["send"], "the arrow, once the dictation is over").tap()
        waitFor("bonjour à toi")
        XCTAssert(microphone.waitForExistence(timeout: 5), "the microphone does not come back")
    }

    /// The field shows the last words that were said, whether the keyboard is there or not. The pictures are to look at.
    func testALongDictationFollowsTheWords() async throws {
        try launchPaired()
        for isTyping in [false, true] {
            reopen(["-hear", (1...60).map { "mot\($0)" }.joined(separator: " ")])
            startConversation()
            if isTyping { field.tap() }
            microphone.tap()
            for (name, word) in [("middle", "mot40"), ("end", "mot60")] {
                try await eventually("\(word) did not come") { (field.value as? String)?.contains(word) == true }
                try shoot("dictation-\(name)-\(isTyping)")
            }
            guard !isTyping else { continue }
            // Over, the end is still there. Once touched, it goes on from the end.
            microphone.tap()
            try need(app.buttons["send"], "the arrow, once the dictation is over")
            try shoot("dictation-over")
            field.tap()
            app.typeText(" fin")
            try await eventually("it does not go on from its end") { (field.value as? String)?.hasSuffix("mot60 fin") == true }
            try shoot("dictation-touched")
        }
    }

    /// The first recording of an iPhone asks for the microphone, and keeps nothing.
    private func allowMicrophone() throws {
        cancel()
        let allow = springboard.alerts.buttons.element(boundBy: 1)
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    func testVoiceNotes() throws {
        try launchPaired()
        startConversation()
        try allowMicrophone()
        microphone.press(forDuration: 8)  // it is played at the end, and has to last until it is looked at
        count(1)
        cancel()
        XCTAssertFalse(time.exists, "the recording goes on after it was cancelled")

        lock()
        try need(app.buttons["voice-pause"], "the pause").tap()
        try shoot("voice-locked")
        app.buttons["voice-cancel"].tap()
        XCTAssert(time.waitForNonExistence(timeout: 3))
        count(1)

        lock()
        microphone.tap()
        count(2)

        notes.element(boundBy: 0).tap()
        XCTAssert(app.buttons["voice-speed"].waitForExistence(timeout: 5), "it is not played")
        try shoot("voice-notes")
    }

    private var back: XCUIElement { app.navigationBars.buttons.element(boundBy: 0) }
    private var newest: XCUIElement { app.buttons.matching(identifier: "discussion").firstMatch }

    /// It is in the bar again, in pause, and nothing left meanwhile.
    private func isWaiting(_ notes: Int) throws {
        try need(time, "the note that was left")
        XCTAssertEqual(app.buttons["voice-pause"].label, "Continuer le vocal")
        XCTAssertNotEqual(time.label, "0:00")
        count(notes)
    }

    /// Half a sentence does not leave alone: the user goes on, sends or erases.
    func testLeftInTheMiddle() throws {
        try launchPaired()
        startConversation()
        try allowMicrophone()
        write("SAY la première")
        waitFor("la première")

        lock()
        back.tap()
        try need(newest, "the conversation").tap()
        try isWaiting(0)
        try shoot("voice-left")
        app.buttons["voice-pause"].tap()
        let goesOn = expectation(for: NSPredicate(format: "label == 'Mettre le vocal en pause'"), evaluatedWith: app.buttons["voice-pause"])
        wait(for: [goesOn], timeout: 10)

        // The app dies.
        reopen()
        try need(newest, "the conversation").tap()
        try isWaiting(0)
        microphone.tap()
        count(1)
        XCTAssertFalse(time.exists)

        lock()
        reopen()
        try need(newest, "the conversation").tap()
        try isWaiting(1)
        app.buttons["voice-cancel"].tap()
        XCTAssert(time.waitForNonExistence(timeout: 3))
        back.tap()
        try need(newest, "the conversation").tap()
        XCTAssert(microphone.waitForExistence(timeout: 5))
        XCTAssertFalse(time.waitForExistence(timeout: 2), "what was erased came back")
    }

    /// Nothing shows a conversation that does not exist yet: the app asks.
    func testLeftInANewConversation() throws {
        try launchPaired()
        startConversation()
        try allowMicrophone()
        let question = app.alerts["Envoyer ce vocal ?"]
        lock()
        back.tap()
        try need(question, "the question").buttons["Supprimer"].tap()
        XCTAssert(question.waitForNonExistence(timeout: 5))

        startConversation()
        lock()
        reopen()
        try need(question, "the question")
        try shoot("voice-lost")
        question.buttons["Plus tard"].tap()
        reopen()
        try need(question, "the question, again").buttons["Envoyer"].tap()
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Vocal'"), evaluatedWith: newest)], timeout: 10)
        newest.tap()
        count(1)
        try need(app.buttons["listen"], "an answer")
        reopen()
        XCTAssertFalse(question.waitForExistence(timeout: 2), "it was sent")
    }

    func testListenToAnAnswer() throws {
        try launchPaired()
        startConversation()
        write("SAY Une réponse assez longue pour avoir le temps de la mettre en pause, puis de changer sa vitesse.")
        try need(app.buttons["listen"], "the button that reads").tap()
        let isPlaying = expectation(for: NSPredicate(format: "label == 'Mettre en pause'"), evaluatedWith: app.buttons["listen"])
        wait(for: [isPlaying], timeout: 20)
        app.buttons["answer-speed"].tap()
        XCTAssertEqual(app.buttons["answer-speed"].value as? String, "1,25×")
        try shoot("voice-listening")
        app.buttons["listen"].tap()
        XCTAssertEqual(app.buttons["listen"].label, "Écouter")
    }

    /// It follows the voice around the button, or only gets brighter with « Réduire les animations ».
    func testTheHalo() async throws {
        defer { Self.reduceMotion(false) }
        for isReduced in [false, true] {
            Self.reduceMotion(isReduced)
            reopen(["-hear", "SAY bonjour à toi", "-loud", "0.9"])
            startConversation()
            let button = microphone.frame, near = CGPoint(x: button.midX, y: button.minY - 6), far = CGPoint(x: button.midX, y: button.minY - 15)
            let before = XCUIScreen.main.screenshot().image
            microphone.tap()
            await fulfillment(of: [expectation(for: NSPredicate(format: "value CONTAINS 'bonjour à toi'"), evaluatedWith: field)], timeout: 10)
            XCTAssertEqual(microphone.frame.midY, button.midY, accuracy: 1)
            let after = XCUIScreen.main.screenshot().image
            XCTAssertGreaterThan(Self.distance(before, after, at: near), 60, "no halo, reduced: \(isReduced)")
            if isReduced { XCTAssertLessThan(Self.distance(before, after, at: far), 20, "it moves all the same") }
            else { XCTAssertGreaterThan(Self.distance(before, after, at: far), 60, "it does not grow") }
            try shoot(isReduced ? "voice-halo-reduced" : "voice-halo")
            microphone.tap()
        }
    }

    /// The switch of iOS, for the whole simulator.
    private static func reduceMotion(_ isOn: Bool) {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW), let set = dlsym(library, "_AXSSetReduceMotionEnabled") else {
            return XCTFail("no such switch")
        }
        unsafeBitCast(set, to: (@convention(c) (Bool) -> Void).self)(isOn)
    }

    /// Between two colors, from 0 to 765.
    private static func distance(_ one: UIImage, _ other: UIImage, at point: CGPoint) -> Int {
        func color(_ image: UIImage) -> [Int] {
            var bytes = [UInt8](repeating: 0, count: 4)
            let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let size = image.size
            context.draw(image.cgImage!, in: CGRect(x: -point.x, y: point.y + 1 - size.height, width: size.width, height: size.height))
            return bytes.prefix(3).map(Int.init)
        }
        return zip(color(one), color(other)).map { abs($0 - $1) }.reduce(0, +)
    }
}

extension XCUIElement {
    fileprivate var center: XCUICoordinate { coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }

    fileprivate func withOffset(dx: CGFloat, dy: CGFloat) -> XCUICoordinate {
        center.withOffset(CGVector(dx: dx, dy: dy))
    }
}
