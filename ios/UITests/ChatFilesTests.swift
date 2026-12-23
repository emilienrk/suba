import SubaCore
import SubaTesting
import UIKit
import XCTest

/// Files in a conversation: what waits above the field, how it leaves, and what an agent sends. The position needs `xcrun simctl
/// location SIMULATOR set 45.764,4.8357` before.
final class ChatFilesTests: OutsideCase {
    private let word = String(newID().prefix(6))

    private var chips: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "attachment") }
    private var send: XCUIElement { app.buttons["send"] }

    private func attach(_ choice: String) throws {
        try need(app.buttons["attach"], "the button +").tap()
        try need(app.buttons[choice], "« \(choice) »").tap()
    }

    private func choosePhotos(_ count: Int) throws {
        try attach("Photo ou vidéo")
        let photos = app.scrollViews.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'"))
        try need(photos.firstMatch, "a photo to choose")
        for index in 0..<count { photos.element(boundBy: index).tap() }
        app.buttons.matching(NSPredicate(format: "identifier == 'Add' OR label IN {'Ajouter', 'Terminé'}")).firstMatch.tap()
        areReady(count)
    }

    private func areReady(_ count: Int) {
        let expected = NSPredicate { [chips, send] _, _ in chips.count == count && send.exists && send.isEnabled }
        wait(for: [expectation(for: expected, evaluatedWith: nil)], timeout: 20)
    }

    private func isAboveTheKeyboard() {
        if app.keyboards.firstMatch.exists { XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY) }
    }

    /// Once it is in this conversation.
    private func message(_ other: API, _ conversation: String, _ isIt: (Message) -> Bool) async throws -> Message {
        for _ in 0..<200 {
            if let found = try? await other.messages(conversation, around: 100).last(where: isIt) { return found }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("it never came in \(conversation)")
        throw CancellationError()
    }

    /// A conversation where an agent has sent these files.
    private func receive(_ files: [URL], from other: API) async throws -> String {
        let conversation = newID(), media = files.map { "\\nMEDIA:\($0.path(percentEncoded: false))" }.joined()
        _ = try await other.sendIncognito(OutgoingMessage(text: "SAY Voici\(media)"), to: conversation)
        _ = try await message(other, conversation) { $0.files.count == files.count && $0.status == .done }
        return conversation
    }

    private func open(_ conversation: String) { relaunch(page: "suba://conversation/\(conversation)") }

    func testPhotos() async throws {
        let proxy = try await Proxy(to: server.port)
        try launchPaired(port: proxy.port)
        startConversation()
        write("SAY bonjour \(word)")
        waitFor("bonjour \(word)")
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        try choosePhotos(2)
        isAboveTheKeyboard()
        try shoot("files-chips")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Retirer'")).firstMatch.tap()
        areReady(1)
        // It survives the app.
        app.terminate()
        proxy.close()
        relaunch()
        try need(discussion(word), "the conversation").tap()
        areReady(1)
        send.tap()
        let ring = app.buttons["leaving"], picture = app.buttons["Image"].firstMatch
        try need(ring, "the picture that waits")
        XCTAssertEqual(chips.count, 0)
        try shoot("files-waiting")
        ring.tap()
        XCTAssert(picture.waitForNonExistence(timeout: 5), "the message is still there")

        try choosePhotos(1)
        field.tap()
        field.typeText("SAY reçue \(word)")
        send.tap()
        try need(ring, "the picture that waits")
        try await proxy.open()
        // Back on the screen, the app does not wait for its next attempt, which can be thirty seconds away.
        XCUIDevice.shared.press(.home)
        app.activate()
        waitFor("SAY reçue \(word)")
        // The false agent says what came with the words.
        let said = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'ECHO'")).firstMatch
        try need(said, "the answer", 30)
        XCTAssert(picture.exists)
        XCTAssert(ring.waitForNonExistence(timeout: 10))
        try shoot("files-sent")
    }

    func testPasteAndPlace() async throws {
        app.resetAuthorizationStatus(for: .location)
        try launchPaired()
        startConversation()
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        field.tap()
        field.press(forDuration: 1.2)
        try need(app.menuItems["Coller"], "« Coller »").tap()
        areReady(1)

        try attach("Position")
        try need(springboard.alerts.buttons["Autoriser lorsque l’app est active"].firstMatch, "the question of iOS").tap()
        let place = app.buttons["Retirer Ma position"]
        try need(place, "the position", 20)
        areReady(1)
        isAboveTheKeyboard()
        try shoot("files-place")
        field.tap()
        field.typeText("SAY vu \(word)")
        send.tap()
        waitFor("SAY vu \(word)")
        XCTAssertFalse(place.exists)
        let other = try await otherDevice(), found = try await other.search(word)
        let conversation = try XCTUnwrap(found.first?.conversation)
        let sent = try await message(other, conversation) { $0.role == .user }
        XCTAssert(sent.shared?.contains("45.76") == true, sent.shared ?? "nothing shared")
        XCTAssertEqual(sent.files.map(\.kind), [.image])
    }

    /// Its answer waits in the field, and the page itself comes back above it to be changed.
    func testAPage() async throws {
        let page = server.folder.appending(path: "Relevé \(word).html"), note = server.folder.appending(path: "Notes \(word).txt")
        try Data("""
            <!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
            <h1>Bilan du mois</h1><button onclick="suba.reply('Garde 30 copies')">Répondre</button></html>
            """.utf8).write(to: page)
        try Data("Trois sauvegardes sur quatre.".utf8).write(to: note)
        let other = try await otherDevice(), conversation = try await receive([page, note], from: other)
        try launchPaired()
        open(conversation)
        let cards = app.descendants(matching: .any).matching(identifier: "file")
        let card = cards.matching(NSPredicate(format: "label CONTAINS 'Relevé'")).firstMatch, web = app.webViews.firstMatch
        try need(card, "the page")
        try shoot("files-received")
        cards.matching(NSPredicate(format: "label CONTAINS 'Notes'")).firstMatch.tap()
        let title = app.navigationBars.matching(NSPredicate(format: "identifier CONTAINS %@", "Notes \(word)")).firstMatch
        try need(title, "the preview").buttons.firstMatch.tap()

        try need(field, "the field").tap()
        field.typeText("Merci")
        card.tap()
        try need(web.buttons["Répondre"], "the page", 15).tap()
        let words = NSPredicate(format: "value == %@", "Merci\nGarde 30 copies")
        await fulfillment(of: [expectation(for: words, evaluatedWith: field)], timeout: 10)
        isAboveTheKeyboard()
        XCTAssertEqual(chips.count, 0)

        try need(card, "the page").tap()
        try need(app.buttons["Demander une modification"], "« Demander une modification »", 15).tap()
        areReady(1)
        XCTAssertEqual(field.value as? String, "Merci\nGarde 30 copies")
        try shoot("files-page")
        send.tap()
        let sent = try await message(other, conversation) { $0.role == .user && $0.text.contains("Garde 30 copies") }
        XCTAssertEqual(sent.files.map(\.kind), [.page])
    }

    /// From the tab: the conversation is open, with words in its field.
    func testAPageFromTheTab() async throws {
        let page = server.folder.appending(path: "Suivi \(word).html")
        try Data("<!doctype html><meta charset=utf-8><h1>Suivi</h1><button onclick=\"suba.reply('Oui \(word)')\">Répondre</button>".utf8).write(to: page)
        let conversation = try await receive([page], from: otherDevice())
        try launchPaired()
        open(conversation)
        try need(field, "the field").tap()
        field.typeText("Merci")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Fichiers"].tap()
        let tile = app.buttons.matching(NSPredicate(format: "identifier == 'tile' AND label BEGINSWITH %@", "Suivi \(word)")).firstMatch
        try need(tile, "the page").tap()
        try need(app.webViews.firstMatch.buttons["Répondre"], "the page", 15).tap()
        try need(field, "the conversation")
        XCTAssertEqual(field.value as? String, "Merci\nOui \(word)")
    }
}
