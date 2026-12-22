import XCTest

/// The measures of A1, on a false server and all the rest of the app. Those about time only mean something on an iPhone: a simulator draws with the Mac.
///
/// Gestures go by coordinates: asking for an element makes the table build every row for the accessibility tree, which
/// takes seconds and would be what is measured.
@MainActor
final class FluidityTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func open(answer: String? = nil) {
        app.launchArguments = ["-trial", "long"] + (answer.map { ["-answer", $0] } ?? [])
        app.launch()
    }

    private func drag(from start: CGFloat, to end: CGFloat, _ velocity: XCUIGestureVelocity) {
        func point(_ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)) }
        point(start).press(forDuration: 0.01, thenDragTo: point(end), withVelocity: velocity, thenHoldForDuration: 0)
    }

    private var once: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 1
        return options
    }

    /// Under 5 ms of hitches per second.
    func testThrowsWhileAnAnswerIsWritten() {
        open(answer: "long")
        measure(metrics: [XCTHitchMetric(application: app)], options: once) {
            for _ in 0..<4 { drag(from: 0.3, to: 0.8, .fast) }
            for _ in 0..<4 { drag(from: 0.75, to: 0.2, .fast) }
        }
    }

    /// The same measure without a finger, where every frame draws new text.
    func testAnswerIsWritten() {
        open(answer: "long")
        measure(metrics: [XCTHitchMetric(application: app)], options: once) {
            Thread.sleep(forTimeInterval: 8)
        }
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

    private func middle() throws -> Data {
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let height = image.height
        // Without the right edge, where the scroll indicator fades out.
        let middle = CGRect(x: 0, y: height / 4, width: image.width * 19 / 20, height: height / 3)
        return try XCTUnwrap(image.cropping(to: middle).flatMap { UIImage(cgImage: $0).pngData() })
    }
}
