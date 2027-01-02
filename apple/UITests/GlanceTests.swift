import SubaCore
import SubaTesting
import XCTest

/// « Ce qui t’attend », on the home screen. Apple tells nothing to a simulator: the widget asks the server when the app leaves the screen, and
/// after each of its buttons.
final class GlanceTests: OutsideCase {
    private var other: API!
    private var started: [String] = []
    private var held: [String] = []
    /// No notification over the home screen, when the server has an Apple: see `apple.py`.
    private var silence: URL { server.folder.appending(path: "apple.off") }

    override func setUp() async throws {
        try await super.setUp()
        try Data().write(to: silence)
        other = try await otherDevice()
        try launchPaired()
    }

    override func tearDown() async throws {
        for name in held { try server.release(name) }
        for conversation in started { try? await other.stop(conversation) }
        try await other.deleteConversations(started)
        try remove()
        try FileManager.default.removeItem(at: silence)
        try await super.tearDown()
    }

    // MARK: From another device

    @discardableResult
    private func say(_ text: String, in title: String) async throws -> String {
        let conversation = newID()
        started.append(conversation)
        _ = try await other.sendIncognito(OutgoingMessage(text: text), to: conversation)
        try await other.changeConversations([conversation], ConversationChanges(title: title))
        return conversation
    }

    @discardableResult
    private func ask(_ question: String, _ options: [String], in title: String) async throws -> String {
        let asked = try JSONSerialization.data(withJSONObject: ["question": question, "options": options])
        let conversation = try await say("TOOL ask_user \(String(decoding: asked, as: UTF8.self))", in: title)
        try await eventually("the question") { try await last(conversation).contains { $0.type == "question" } }
        return conversation
    }

    private func last(_ conversation: String) async throws -> [Block] {
        try await other.messages(conversation, around: 1).last { $0.role == .agent }?.blocks ?? []
    }

    // MARK: The home screen

    private var widget: XCUIElement { springboard.icons.matching(NSPredicate(format: "label == 'Suba' AND value == 'Widget'")).firstMatch }

    /// « Petite », « Moyenne » or « Grande ».
    private func place(_ size: String) throws {
        try remove()
        try edit("Ajouter un widget")
        let search = springboard.searchFields.firstMatch
        try need(search, "the gallery").tap()
        search.typeText("Suba")
        try need(springboard.cells["Suba"].firstMatch, "Suba in the gallery").tap()
        let wanted = springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Ce qui t’attend' AND value CONTAINS %@", size)).firstMatch
        for _ in 0..<12 where !(wanted.exists && wanted.isHittable) { springboard.swipeLeft() }
        try need(springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Ajouter le widget'")).firstMatch, "« Ajouter le widget »").tap()
        try need(springboard.buttons["OK"].firstMatch, "the end of the change").tap()
    }

    private func edit(_ button: String) throws {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(forDuration: 1.5)
        try need(springboard.buttons["Modifier"].firstMatch, "the change of the home screen").tap()
        try need(springboard.buttons[button].firstMatch, "« \(button) »").tap()
    }

    /// In light, dark, clear and tinted: the home screen changes behind the panel that offers them.
    private func shootEachStyle(_ name: String) async throws {
        try edit("Personnaliser")
        for (style, suffix) in [("Sombre", "-dark"), ("Transp", "-clear"), ("Teinté", "-tinted"), ("Par défaut", "")] {
            try need(springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", style)).firstMatch, "« \(style) »").tap()
            try await Task.sleep(for: .seconds(1.5))
            try shoot(name + suffix)
        }
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()
    }

    private func remove() throws {
        if app.state == .runningForeground { XCUIDevice.shared.press(.home) }  // twice, it goes to the first page
        guard widget.exists else { return }
        widget.press(forDuration: 1.2)
        try need(springboard.buttons["Supprimer le widget"].firstMatch, "« Supprimer le widget »").tap()
        try need(springboard.alerts.buttons["Supprimer"].firstMatch, "« Supprimer »").tap()
        XCTAssert(widget.waitForNonExistence(timeout: 5))
    }

    func testAnswerFromTheWidget() async throws {
        let (first, second) = ("Je relance \(unique) ?", "Je range \(unique) ?")
        try await ask(second, ["Oui", "Non"], in: "Ménage")
        let conversation = try await ask(first, ["Maintenant", "Cette nuit"], in: "Sauvegarde des photos")
        try place("Moyenne")
        app.terminate()
        try need(springboard.staticTexts[first].firstMatch, "the question", 20)
        try shoot("glance-question")
        try need(springboard.buttons["Cette nuit"].firstMatch, "the option").tap()
        try await eventually("the answer") { try await last(conversation).first?.answer == .option(1) }
        try need(springboard.staticTexts[second].firstMatch, "the next question", 20)
        XCTAssertFalse(springboard.staticTexts[first].exists)
        XCTAssertFalse(app.state == .runningForeground)
        try shoot("glance-next")
        springboard.staticTexts[second].firstMatch.tap()
        XCTAssert(app.wait(for: .runningForeground, timeout: 10))
        waitFor(second)
    }

    /// What was just answered does not come back, and the rest stays as it was.
    func testAnswerWithoutAConnection() async throws {
        let (first, second) = ("Je relance \(unique) ?", "Je range \(unique) ?"), proxy = try await Proxy(to: server.port)
        try launchPaired(port: proxy.port)
        try await ask(second, ["Oui", "Non"], in: "Ménage")
        let conversation = try await ask(first, ["Maintenant", "Cette nuit"], in: "Sauvegarde des photos")
        try place("Moyenne")
        try need(springboard.staticTexts[first].firstMatch, "the question", 20)
        proxy.close()
        springboard.buttons["Cette nuit"].firstMatch.tap()
        try need(springboard.staticTexts[second].firstMatch, "the next question", 40)
        XCTAssertFalse(springboard.staticTexts[first].exists)
        try shoot("glance-offline")
        try await proxy.open()
        reopen()
        try await eventually("the answer") { try await last(conversation).first?.answer == .option(1) }
    }

    /// Neither the words nor the title: only that something waits.
    func testALockedConversation() async throws {
        let question = "Zanzibar \(unique) ?"
        let conversation = try await ask(question, ["Oui"], in: "Zanzibar")
        try place("Moyenne")
        try need(springboard.staticTexts[question].firstMatch, "the question", 20)
        app.activate()
        try await other.changeConversations([conversation], ConversationChanges(locked: true))
        try need(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Verrouillée'")).firstMatch, "the lock in the list")
        XCUIDevice.shared.press(.home)
        try shoot("glance-just-locked")
        XCTAssert(widget.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let words = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Zanzibar'")).firstMatch
        XCTAssert(words.waitForNonExistence(timeout: 10))
        try shoot("glance-locked")
    }

    func testAnIPhoneThatIsNotPaired() throws {
        app.launchArguments = ["-unpair", "YES"]
        app.launch()
        try place("Petite")
        try need(springboard.staticTexts["Relie cet iPhone à ton serveur, dans Suba."].firstMatch, "what to do", 20)
        try shoot("glance-unpaired")
    }

    func testEachSize() async throws {
        try await say("SAY C’est classé.", in: "Factures de décembre")
        try await say("SAY C’est classé.", in: "Veille de la semaine")
        for (title, name) in [("Voyage à Lisbonne", "lisbonne"), ("Photos de Noël", "noel")] {
            held.append("\(name)\(unique)")
            try await say("HOLD \(held.last!)", in: title)
        }
        try await ask("Quel dossier je prends pour commencer ?", [], in: "Ménage dans les documents")
        let question = "La place est libérée, et la dernière copie date d’hier soir. Je relance toute la sauvegarde maintenant, ou j’attends la nuit pour ne pas ralentir ta connexion ?"
        try await ask(question, ["Maintenant", "Cette nuit", "Quand je serai rentré"], in: "Sauvegarde des photos")
        for (size, name) in [("Petite", "small"), ("Moyenne", "medium"), ("Grande", "large")] {
            try place(size)
            try need(springboard.staticTexts.matching(NSPredicate(format: "label IN {'2', %@}", question)).firstMatch, "what waits", 20)
            try await shootEachStyle("glance-\(name)")
        }
    }
}
