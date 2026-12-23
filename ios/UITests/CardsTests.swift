import SQLite3
import SubaCore
import SubaTesting
import XCTest

/// The cards of a conversation: what the user answers, what waits, what the server refuses, and the pictures.
final class CardsTests: TrialCase {
    private var other: API!
    private let conversation = newID()

    override func setUp() async throws {
        try await super.setUp()
        try server.set(mode: "ok")
        other = try await otherDevice()
    }

    /// The server tells the agent in English, in a message of the conversation.
    func testASecretInOurWords() async throws {
        try await show(#"{"type": "secret", "name": "MAIL_PASSWORD", "why": "Pour lire tes messages"}"#)
        try launchPaired()
        relaunch(page: "suba://conversation/\(conversation)")
        let secret = app.secureTextFields.firstMatch
        XCTAssert(secret.waitForExistence(timeout: 10))
        secret.tap()
        secret.typeText("ouistiti")
        app.buttons["Enregistrer"].firstMatch.tap()
        waitFor("Secret MAIL_PASSWORD enregistré")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '(The user gave'")).firstMatch.exists)
        try shoot("secret-given")
    }

    func testAnswerCards() async throws {
        try await show(#"{"type": "checklist", "title": "Avant de partir", "items": ["Fermer le gaz", "Arroser", "Couper l’eau"]}"#)
        try await show(#"{"type": "secret", "name": "MAIL_PASSWORD", "why": "Pour lire tes messages"}"#)
        try await show(#"{"type": "form", "title": "Réserver", "submit": "Réserver", "fields": [{"id": "name", "label": "Nom", "required": true}, {"id": "seats", "label": "Places", "type": "number"}]}"#)
        try launchPaired()
        relaunch(page: "suba://conversation/\(conversation)")

        let name = app.textFields["Nom, obligatoire"].firstMatch
        XCTAssert(name.waitForExistence(timeout: 10), app.textFields.allElementsBoundByIndex.map(\.label).joined(separator: " / "))
        name.tap()
        name.typeText("Camille")
        XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY, "the composer is under the keyboard")
        XCTAssertLessThan(name.frame.maxY, field.frame.minY, "the field is under the composer")
        try shoot("card-typing")

        // A look at the other conversations: what was typed is still there.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(discussion("Avant").waitForExistence(timeout: 5) || app.tabBars.buttons["Discussions"].exists)
        app.buttons["discussion"].firstMatch.tap()
        XCTAssert(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Camille")

        let first = app.descendants(matching: .any)["Fermer le gaz"].firstMatch
        let list = app.scrollViews["messages"].firstMatch
        for _ in 0..<4 where !(first.exists && first.isHittable) { list.swipeDown() }
        first.tap()
        try await expect(.done([0]), "checklist")

        let secret = app.secureTextFields.firstMatch
        secret.tap()
        secret.typeText("ouistiti")
        app.buttons["Enregistrer"].firstMatch.tap()
        _ = try await block("secret") { !$0.open }

        if app.keyboards.firstMatch.exists { list.swipeDown() }
        let submit = app.buttons["Réserver"].firstMatch
        for _ in 0..<4 where !(submit.exists && submit.isHittable) { list.swipeUp() }
        submit.tap()
        try await expect(.values(["name": "Camille"]), "form")
        XCTAssert(name.waitForNonExistence(timeout: 5))
        try shoot("card-answered")
    }

    /// Without a network, the answer waits. Then the server refuses it, until it takes it.
    func testAnAnswerThatWaitsThenIsRefused() async throws {
        try await show(#"{"type": "buttons", "options": ["Maintenant", "Cette nuit"]}"#)
        let proxy = try await Proxy(to: server.port)
        defer { proxy.close() }
        try launchPaired(port: proxy.port)
        relaunch(page: "suba://conversation/\(conversation)")
        let tonight = app.buttons["Cette nuit"].firstMatch
        XCTAssert(tonight.waitForExistence(timeout: 10))
        proxy.close()
        tonight.tap()
        let clock = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'En attente d'")).firstMatch
        XCTAssert(clock.waitForExistence(timeout: 5))
        try shoot("card-waiting")
        relaunch(page: "suba://conversation/\(conversation)")
        XCTAssert(clock.waitForExistence(timeout: 10))

        let id = try await block("buttons") { $0.open }.id
        try onServer("UPDATE blocks SET data = '{\"options\": [\"Maintenant\"]}' WHERE id = '\(id)'")
        try await proxy.open()
        let again = app.buttons["Réessayer"].firstMatch
        XCTAssert(again.waitForExistence(timeout: 20))
        try shoot("card-refused")
        try onServer("UPDATE blocks SET data = '{\"options\": [\"Maintenant\", \"Cette nuit\"]}' WHERE id = '\(id)'")
        again.tap()
        try await expect(.option(1), "buttons")
        XCTAssert(again.waitForNonExistence(timeout: 5))
    }

    /// Those of a card, and those that come one after the other: they make one album, which grows.
    func testAlbums() async throws {
        let colors: [UIColor] = [.systemTeal, .systemOrange, .systemIndigo, .systemGreen]
        let files = try colors.enumerated().map { index, color in
            let file = server.folder.appending(path: "\(conversation)-\(index).png")
            try UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).pngData { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            }.write(to: file)
            return file.path(percentEncoded: false)
        }
        let paths = files.map { "\"\($0)\"" }.joined(separator: ", ")
        try await show(#"{"type": "album", "files": [\#(paths)], "caption": "Quatre couleurs"}"#)
        let sent = try await messages().flatMap(\.files).map(\.id)
        XCTAssertEqual(sent.count, 4)

        // While the agent works, these messages have no answer of their own between them.
        let hold = "album-\(conversation.prefix(6))"
        try await say("HOLD \(hold)")
        defer { try? server.release(hold) }
        for id in sent.prefix(3) { _ = try await other.sendIncognito(OutgoingMessage(text: "", attach: [id]), to: conversation) }
        try launchPaired()
        relaunch(page: "suba://conversation/\(conversation)")
        XCTAssert(app.buttons["Image 1 sur 4"].firstMatch.waitForExistence(timeout: 10))
        let mine = app.buttons["Image 1 sur 3"].firstMatch
        XCTAssert(mine.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Image"].exists)
        try shoot("albums")

        // With the keyboard open, closing the pictures must not bring it back over the field.
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        mine.tap()
        let close = app.buttons["Fermer"].firstMatch
        XCTAssert(close.waitForExistence(timeout: 5))
        try shoot("album-whole")
        close.tap()
        XCTAssert(mine.waitForExistence(timeout: 5))
        if app.keyboards.firstMatch.exists { XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY) }
        try shoot("album-closed")

        _ = try await other.sendIncognito(OutgoingMessage(text: "", attach: [sent[3]]), to: conversation)
        XCTAssert(mine.waitForNonExistence(timeout: 10))
        let last = app.buttons.matching(identifier: "Image 4 sur 4").allElementsBoundByIndex.max { $0.frame.maxY < $1.frame.maxY }
        XCTAssertLessThan(try XCTUnwrap(last).frame.maxY, field.frame.minY)
        try shoot("album-grown")
    }

    // MARK: What the server says

    private func say(_ text: String) async throws {
        _ = try await other.sendIncognito(OutgoingMessage(text: text), to: conversation)
    }

    /// A message with this card, by an agent whose turn is over.
    private func show(_ card: String) async throws {
        let before = (try? await messages().count) ?? 0
        try await say("TOOL show \(card)")
        for _ in 0..<100 {
            if let last = try? await messages(), last.count > before, last.last?.status == .done, last.last?.role == .agent { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("the agent never showed \(card)")
    }

    private func messages() async throws -> [Message] {
        try await other.messages(conversation, around: 100)
    }

    private func block(_ type: String, _ isIt: (Block) -> Bool) async throws -> Block {
        for _ in 0..<100 {
            if let found = try await messages().flatMap(\.blocks).last(where: { $0.type == type && isIt($0) }) { return found }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("the \(type) never came to this: \(try await messages().flatMap(\.blocks).map(\.state))")
        throw CancellationError()
    }

    private func expect(_ answer: BlockAnswer, _ type: String) async throws {
        _ = try await block(type) { $0.answer == answer }
    }

    /// The agent cannot change a block, and the app never sends what the server refuses: only the database can part them.
    private func onServer(_ sql: String) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_open(server.folder.appending(path: "suba/data.db").path(percentEncoded: false), &database), SQLITE_OK)
        sqlite3_busy_timeout(database, 5_000)
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(database)))
    }
}
