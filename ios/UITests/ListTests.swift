import XCTest

/// The message list, on a false server or alone: what it has to do since it is ours.
@MainActor
final class ListTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func open(_ arguments: String...) {
        app.launchArguments = arguments
        app.launch()
    }

    private func drag(from start: CGFloat, to end: CGFloat, _ velocity: XCUIGestureVelocity = .fast) {
        func point(_ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)) }
        point(start).press(forDuration: 0.01, thenDragTo: point(end), withVelocity: velocity, thenHoldForDuration: 0)
    }

    /// However far the user scrolls while they type, the field stays theirs.
    func testAFieldKeepsItsKeyboard() {
        open("-trial", "rows")
        let name = app.textFields["name"]
        XCTAssert(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("abc")
        for _ in 0..<6 { drag(from: 0.25, to: 0.5) }
        XCTAssertFalse(app.staticTexts["Ligne 0"].exists)
        XCTAssert(app.keyboards.firstMatch.exists)
        for _ in 0..<8 { drag(from: 0.5, to: 0.25) }
        XCTAssert(name.waitForExistence(timeout: 5))
        name.typeText("def")  // without a tap: it never lost the keyboard
        XCTAssertEqual(name.value as? String, "abcdef")
    }

    private var lines: [XCUIElement] {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Ligne'")).allElementsBoundByIndex
    }

    /// The rows that VoiceOver reads: those on screen, from top to bottom, so from the oldest to the newest.
    func testRowsAreReadFromTopToBottom() {
        open("-trial", "rows")
        XCTAssert(app.staticTexts["Ligne 0"].waitForExistence(timeout: 10))
        let screen = app.frame, frames = lines.map(\.frame), numbers = lines.compactMap { Int($0.label.dropFirst(6)) }
        XCTAssertGreaterThan(numbers.count, 4)
        XCTAssertEqual(numbers, numbers.sorted(by: >))
        XCTAssertEqual(frames.map(\.minY), frames.map(\.minY).sorted())
        XCTAssert(frames.allSatisfy { $0.intersects(screen) })
    }

    /// Three fingers up go to newer messages and down to older ones, as in any list, although this one is upside down.
    func testPagesOfVoiceOver() {
        open("-trial", "rows")
        XCTAssert(app.staticTexts["Ligne 0"].waitForExistence(timeout: 10))
        app.buttons["Page plus haut"].tap()
        XCTAssert(app.staticTexts["Ligne 12"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Ligne 0"].exists)
        app.buttons["Page plus bas"].tap()
        XCTAssert(app.staticTexts["Ligne 0"].waitForExistence(timeout: 5))
    }

    /// Up to the first message and back, twice: the app weighs no more the second time.
    func testMemorySettles() throws {
        open("-trial", "long", "-tour", "YES")
        let result = app.staticTexts["tour"]
        XCTAssert(result.waitForExistence(timeout: 280))
        print("tour: \(result.label)")
        let weights = result.label.split(separator: "|").compactMap { $0.replacing("start", with: "").split(separator: " ").first.flatMap { Double($0) } }
        XCTAssertEqual(weights.count, 3)
        XCTAssert(result.label.contains("up to m0,"))
        XCTAssertLessThan(weights[2], weights[1] * 1.1 + 10)
    }

    /// The size of the text changes in the middle of a reading: the first line on screen stays the first.
    func testTheTextGrowsInPlace() throws {
        open("-trial", "long", "-grow", "YES")
        let list = app.descendants(matching: .any)["messages"].firstMatch
        XCTAssert(list.waitForExistence(timeout: 10))
        drag(from: 0.3, to: 0.7, .slow)
        let title = app.navigationBars.firstMatch.frame.maxY
        func first() throws -> XCUIElement {
            try XCTUnwrap(list.staticTexts.allElementsBoundByIndex.first { $0.frame.minY > title && $0.frame.height > 0 })
        }
        let before = try first(), words = String(before.label.prefix(60)), frame = before.frame
        Thread.sleep(forTimeInterval: 8)
        let after = list.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
        XCTAssert(after.exists, "« \(words) » is not on the screen any more")
        XCTAssertGreaterThan(after.frame.height, frame.height)
        XCTAssertEqual(after.frame.minY, frame.minY, accuracy: 40)
    }

    /// The finger that goes down over the keyboard closes it, and the last message comes back above the field.
    func testTheKeyboardClosesUnderTheFinger() throws {
        open("-trial", "long")
        let field = app.descendants(matching: .any)["field"].firstMatch
        XCTAssert(field.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        let before = field.frame
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertLessThan(field.frame.minY, before.minY - 100)
        drag(from: 0.4, to: 0.98, .slow)
        let isGone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        wait(for: [isGone], timeout: 5)
        XCTAssertEqual(field.frame.minY, before.minY, accuracy: 1)
    }
}
