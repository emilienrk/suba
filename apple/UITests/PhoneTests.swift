import SQLite3
import SubaCore
import XCTest

/// The iPhone as a tool of the agents, with the reminders, the calendar and the position of the simulator. `xcrun simctl location
/// SIMULATOR set 45.764,4.8357` before.
final class PhoneTests: NoticeCase {
    private static let tomorrow = Moment.day(.now.addingTimeInterval(24 * 3_600))
    /// Only for this test.
    private let title = "Café \(newID().prefix(6))"

    override func setUp() async throws {
        try await super.setUp()
        try await allowPhone()
    }

    private func reminder(_ list: String = "") -> String {
        #"TOOL iphone {"action": "add_reminder", "title": "\#(title)", "start": "\#(Self.tomorrow)T18:00", "list": "\#(list)"}"#
    }

    /// The conversation with its card, and nothing else before it.
    private func open(_ conversation: String, _ arguments: String...) {
        app.terminate()
        app.launchArguments = ["-open", "suba://conversation/\(conversation)"] + arguments
        app.launch()
    }

    private func allow(_ button: String) throws {
        try need(springboard.alerts.buttons[button].firstMatch, "the alert with « \(button) »").tap()
    }

    /// The due dates of the reminders of this test, in the database of iOS.
    private func reminders() throws -> [Date] {
        let data = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"])
        let groups = URL(filePath: data).appending(path: "Containers/Shared/AppGroup"), files = FileManager.default
        let stores = try files.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil).flatMap { group in
            ((try? files.contentsOfDirectory(at: group.appending(path: "Container_v1/Stores"), includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "sqlite" }
        }
        XCTAssertFalse(stores.isEmpty)
        return try stores.flatMap { try dates("SELECT ZDUEDATE FROM ZREMCDREMINDER WHERE ZTITLE = ?", in: $0) }
    }

    private func events() throws -> [Date] {
        let data = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"])
        return try dates("SELECT start_date FROM CalendarItem WHERE summary = ?", in: URL(filePath: data).appending(path: "Library/Calendar/Calendar.sqlitedb"))
    }

    private func dates(_ sql: String, in file: URL) throws -> [Date] {
        var database: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(database) }
        guard sqlite3_open_v2(file.path(percentEncoded: false), &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw Missing(description: String(cString: sqlite3_errmsg(database))) }
        return title.utf8CString.withUnsafeBufferPointer { text in
            sqlite3_bind_text(statement, 1, text.baseAddress, -1, nil)
            var dates: [Date] = []
            while sqlite3_step(statement) == SQLITE_ROW { dates.append(Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 0))) }
            return dates
        }
    }

    private var tomorrowEvening: Date { Moment("\(Self.tomorrow)T18:00")!.date }

    private func done(_ conversation: String) async throws -> Message {
        try await message(conversation, "the end") { $0.status == .done && $0.text.contains("The iPhone") }
    }

    // MARK: Reminders

    func testAReminderFromItsCardThenWithTheAppClosed() async throws {
        app.resetAuthorizationStatus(for: .reminders)
        let first = try await say(reminder(), in: "Courses de Noël")
        open(first)
        try need(app.staticTexts[title], "the card")
        try shoot("card")
        app.buttons["Ajouter le rappel"].firstMatch.tap()
        try shoot("permission")
        try allow("Autoriser")
        try need(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Ajouté dans Rappels'")).firstMatch, "the outcome")
        try shoot("added")
        let told = try await done(first)
        XCTAssert(told.text.contains("\(Self.tomorrow)T18:00"), told.text)
        XCTAssertEqual(try reminders(), [tomorrowEvening])

        leave(closed: true)
        let second = try await say(reminder(), in: "Encore")
        try unfold("Encore")
        try press("Ajouter")
        guard case .result = try await done(second).blocks.first?.answer else { return XCTFail("nothing was added") }
        XCTAssertFalse(isOpen)
        XCTAssertEqual(try reminders(), [tomorrowEvening, tomorrowEvening])  // another request, for the same thing
    }

    /// iOS stops the app right after the reminder was added, before anybody knows.
    func testAnAppStoppedAtTheWorstMoment() async throws {
        app.resetAuthorizationStatus(for: .reminders)
        let conversation = try await say(reminder(), in: "Courses de Noël")
        open(conversation, "-stopOnceAdded", "YES")
        try need(app.buttons["Ajouter le rappel"].firstMatch, "the card").tap()
        try allow("Autoriser")
        XCTAssert(app.wait(for: .notRunning, timeout: 10))
        XCTAssertEqual(try reminders().count, 1)
        let asked = try await message(conversation, "the request") { !$0.blocks.isEmpty }
        XCTAssertEqual(asked.blocks.first?.open, true)
        open(conversation)
        try need(app.buttons["Ajouter le rappel"].firstMatch, "the card").tap()
        guard case .result = try await done(conversation).blocks.first?.answer else { return XCTFail("the agent was not told") }
        XCTAssertEqual(try reminders().count, 1)
    }

    func testWhatIsNotAllowed() async throws {
        app.resetAuthorizationStatus(for: .reminders)
        // iOS only asks for a permission on the screen.
        leave(closed: true)
        let conversation = try await say(reminder(), in: "Courses de Noël")
        try unfold("Courses de Noël")
        try press("Ajouter")
        try need(banner("Ouvre la discussion pour répondre à cette demande."), "the notification", 15)
        let asked = try await message(conversation, "the request") { !$0.blocks.isEmpty }
        XCTAssertEqual(asked.blocks.first?.open, true)

        open(conversation)
        try need(app.buttons["Ajouter le rappel"].firstMatch, "the card").tap()
        try allow("Ne pas autoriser")
        try need(app.staticTexts["iOS n'autorise pas Suba à utiliser Rappels."], "the outcome")
        try shoot("refused")
        let answer = try await done(conversation).blocks.first?.answer
        XCTAssertEqual(answer, .notAllowed)
        XCTAssertEqual(try reminders(), [])
        app.buttons["Ouvrir les réglages d'iOS"].firstMatch.tap()
        XCTAssert(XCUIApplication(bundleIdentifier: "com.apple.Preferences").wait(for: .runningForeground, timeout: 10))
    }

    /// Everything that can be done to a reminder that is there, each time with an agreement.
    func testAReminderThatRepeatsThenChanges() async throws {
        app.resetAuthorizationStatus(for: .reminders)
        func ask(_ request: String, _ button: String, isFirst: Bool = false) async throws -> [String: JSON] {
            let conversation = try await say("TOOL iphone \(request)", in: button)
            open(conversation)
            try need(app.buttons[button].firstMatch, "the card").tap()
            if isFirst { try allow("Autoriser") }
            guard case .result(let result) = try await done(conversation).blocks.first?.answer else { throw Missing(description: "« \(button) » was not done") }
            return result
        }
        func listed() async throws -> [JSON] {
            let conversation = try await say(#"TOOL iphone {"action": "list_reminders"}"#, in: "Mes rappels")
            open(conversation)
            guard case .result(let result) = try await done(conversation).blocks.first?.answer else { return [] }
            return (result["not_done"]?.array ?? []).filter { $0["title"]?.string?.hasPrefix(title) == true }
        }
        let start = "\(Self.tomorrow)T18:00"
        _ = try await ask(#"{"action": "add_reminder", "title": "\#(title)", "start": "\#(start)", "repeat": "FREQ=DAILY"}"#, "Ajouter le rappel", isFirst: true)
        try shoot("repeats")
        let added = try await listed()
        XCTAssertEqual(added.map { $0["repeat"]?.string }, ["FREQ=DAILY"])
        let id = try XCTUnwrap(added.first?["id"]?.string)

        // The title that the user reads has to be the right one.
        let wrong = try await say(#"TOOL iphone {"action": "delete_reminder", "id": "\#(id)", "title": "Autre chose"}"#, in: "Le mauvais")
        open(wrong)
        try need(app.buttons["Supprimer le rappel"].firstMatch, "the card").tap()
        guard case .error = try await done(wrong).blocks.first?.answer else { return XCTFail("it was deleted under another name") }

        _ = try await ask(#"{"action": "change_reminder", "id": "\#(id)", "title": "\#(title)", "new_title": "\#(title) bis", "repeat": "FREQ=WEEKLY;BYDAY=MO"}"#, "Modifier le rappel")
        try shoot("changed")
        let changed = try await listed()
        XCTAssertEqual(changed.map { $0["title"]?.string }, ["\(title) bis"])
        XCTAssertEqual(changed.map { $0["repeat"]?.string }, ["FREQ=WEEKLY;BYDAY=MO"])
        XCTAssertEqual(changed.map { $0["due"]?.string }, [start])

        _ = try await ask(#"{"action": "complete_reminder", "id": "\#(id)", "title": "\#(title) bis"}"#, "Cocher le rappel")
        // It repeats: the next one is there.
        let next = try await listed()
        XCTAssertEqual(next.count, 1, "\(next)")
        XCTAssertNotEqual(next.first?["due"]?.string, start)
        let left = try XCTUnwrap(next.first?["id"]?.string)
        _ = try await ask(#"{"action": "delete_reminder", "id": "\#(left)", "title": "\#(title) bis"}"#, "Supprimer le rappel")
        let end = try await listed()
        XCTAssertEqual(end, [])
    }

    func testNo() async throws {
        let conversation = try await say(reminder(), in: "Courses de Noël")
        open(conversation)
        try need(app.buttons["Non"].firstMatch, "the card").tap()
        try await message(conversation, "the refusal") { $0.blocks.first?.answer == .refused }
        XCTAssert(app.buttons["Ajouter le rappel"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try reminders(), [])
    }

    // MARK: Calendar and position

    func testAnEventThenReadTheCalendar() async throws {
        app.resetAuthorizationStatus(for: .calendar)
        let first = try await say(
            #"TOOL iphone {"action": "add_event", "title": "\#(title)", "start": "\#(Self.tomorrow)T18:00", "place": "12 rue des Lilas"}"#, in: "Dentiste")
        open(first)
        try need(app.buttons["Ajouter l'événement"].firstMatch, "the card").tap()
        try allow("Autoriser l’accès complet")
        _ = try await done(first)
        XCTAssertEqual(try events(), [tomorrowEvening])

        // Nobody has to agree to what is only read: opening the app is enough.
        XCUIDevice.shared.press(.home)
        let second = try await say(#"TOOL iphone {"action": "list_events"}"#, in: "Ma semaine")
        app.activate()
        let told = try await done(second)
        XCTAssert(told.text.contains(title) && told.text.contains("12 rue des Lilas"), told.text)
        try shoot("read")
    }

    func testThePosition() async throws {
        app.resetAuthorizationStatus(for: .location)
        let conversation = try await say(#"TOOL iphone {"action": "location"}"#, in: "Où suis-je ?")
        open(conversation)
        try need(app.buttons["Donner ma position"].firstMatch, "the card").tap()
        try allow("Autoriser lorsque l’app est active")
        let told = try await done(conversation)
        XCTAssert(told.text.contains("45.76"), told.text)
        try shoot("position")
    }
}
