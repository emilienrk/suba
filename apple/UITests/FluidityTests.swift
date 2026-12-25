import XCTest

/// The measures of the list, on a false server and all the rest of the app. Those about time only mean something on an iPhone: a simulator draws with the Mac.
///
/// Gestures go by coordinates: asking for an element makes the table build every row for the accessibility tree, which
/// takes seconds and would be what is measured.
@MainActor
final class FluidityTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func open(answer: String? = nil, _ more: [String] = []) {
        app.launchArguments = ["-trial", "long"] + (answer.map { ["-answer", $0] } ?? []) + more
        app.launch()
    }

    /// Milliseconds of delay a second while an answer is written, by `FrameMeter`: `XCTHitchMetric` sees nothing.
    private func delay(for seconds: Int, _ more: String...) throws -> Double {
        open(answer: "long", ["-meter", String(seconds)] + more.flatMap { [$0, "YES"] })
        let result = app.staticTexts["meter"], isOver = NSPredicate(format: "label CONTAINS 'ms/s'")
        Thread.sleep(forTimeInterval: Double(seconds))  // to look for it would be what is measured
        wait(for: [expectation(for: isOver, evaluatedWith: result)], timeout: 30)
        print("fluidity: \(result.label)")
        return try XCTUnwrap(result.label.split(separator: " ").first.flatMap { Double($0) })
    }

    private var isOnIPhone: Bool { ProcessInfo.processInfo.environment["SIMULATOR_UDID"] == nil }

    private func drag(from start: CGFloat, to end: CGFloat, _ velocity: XCUIGestureVelocity) {
        func point(_ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)) }
        point(start).press(forDuration: 0.01, thenDragTo: point(end), withVelocity: velocity, thenHoldForDuration: 0)
    }

    private var once: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 1
        return options
    }

    /// Under 5 ms of delay a second.
    func testThrowsWhileAnAnswerIsWritten() throws {
        let delay = try delay(for: 24, "-throw")
        if isOnIPhone { XCTAssertLessThan(delay, 5) }
    }

    /// The same measure without a finger, where every frame draws new text.
    func testAnswerIsWritten() throws {
        let delay = try delay(for: 14)
        if isOnIPhone { XCTAssertLessThan(delay, 5) }
    }

    /// The counter works: the app stops for 80 ms every 60 frames.
    func testAStallIsSeen() throws {
        XCTAssertGreaterThan(try delay(for: 6, "-stall"), 60)
    }

    /// Under 100 ms, from the touch to the first frame.
    func testOpensAtTheBottom() {
        app.launchArguments = ["-trial", "list"]
        app.launch()
        measure(metrics: [XCTOSSignpostMetric(subsystem: "suba", category: "chat", name: "Open")], options: once) {
            app.staticTexts["Discussion de 2 000 messages"].tap()
            Thread.sleep(forTimeInterval: 1)
            app.navigationBars.buttons.firstMatch.tap()  // it is played once more than counted
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// Two screenshots of the middle of the screen, while the answer goes on below, have to be the same to the pixel.
    func testReadingLineDoesNotMove() throws {
        open(answer: "long")
        Thread.sleep(forTimeInterval: 6)
        drag(from: 0.4, to: 0.7, .slow)
        Thread.sleep(forTimeInterval: 1.5)
        let before = try middle()
        for _ in 0..<4 {
            Thread.sleep(forTimeInterval: 0.7)
            XCTAssertEqual(try middle(), before)
        }
    }

    /// What waited below the screen is all there once the user goes to it, down to the last word.
    func testGoesToTheEndOfALongAnswer() {
        open(answer: "burst")
        // The button is there from the start, transparent: the answer has to have come first.
        XCTAssert(app.staticTexts["puis, plus bas :"].waitForExistence(timeout: 15))
        let newest = app.buttons["Aller au dernier message"]
        wait(for: [expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: newest)], timeout: 10)
        XCTAssertFalse(app.staticTexts["Voilà, c’est tout."].exists)
        newest.tap()
        XCTAssert(app.staticTexts["Voilà, c’est tout."].waitForExistence(timeout: 10))
        XCTAssert(app.buttons["Copier"].firstMatch.waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Partager"].firstMatch.isHittable)
    }

    private func middle() throws -> Data {
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let height = image.height
        // Without the right edge, where the scroll indicator fades out.
        let middle = CGRect(x: 0, y: height / 4, width: image.width * 19 / 20, height: height / 3)
        return try XCTUnwrap(image.cropping(to: middle).flatMap { UIImage(cgImage: $0).pngData() })
    }
}
