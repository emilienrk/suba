import SubaCore
import SubaTesting
import XCTest

/// The audit of Xcode on the conversations, in both themes. With `TEST_RUNNER_SUBA_SHOTS`, `testVeryLargeText` takes a picture of
/// each screen with the largest text.
final class ChatAccessibilityTests: AuditCase {
    private struct Seed { let blocks: String, outcome: String, task: String }
    /// Made once: these conversations are only read.
    private static var seed: Seed?
    private static let answer = #"""
        SAY ## Le disque est plein\n\nLes copies ne partent plus, depuis **mardi**. Voir [la page](https://example.com) et `restic`.\n\n- [x] Supprimer les vieilles copies\n- [ ] Vérifier une restauration\n\n1. Ouvrir le journal\n2. Relancer\n\n> Il reste 2 Go.\n\n```swift\nlet size = 412 // Go\nprint("plein", size)\n```\n\n| Dossier | Avant |\n|---|---|\n| Photos | 412 |\n| Bases | 318 |
        """#

    private func seed() async throws -> Seed {
        try pairOnce()
        if let seed = Self.seed { return seed }
        let other = try await otherDevice(), blocks = newID(), outcome = newID(), name = "Résumé \(unique)"
        for text in [
            Self.answer,
            #"TOOL show {"type": "checklist", "title": "Avant de partir", "items": ["Fermer le gaz", "Arroser les plantes du balcon"]}"#,
            #"TOOL show {"type": "secret", "name": "MAIL_PASSWORD", "why": "Pour lire tes messages"}"#,
            #"TOOL show {"type": "chart", "kind": "bar", "title": "Place prise", "unit": "Go", "x": ["Photos", "Bases"], "series": [{"name": "Avant", "values": [412, 318]}, {"name": "Après", "values": [212, 118]}]}"#,
            #"TOOL show {"type": "form", "title": "Réserver", "submit": "Réserver", "fields": [{"id": "name", "label": "Nom", "required": true}, {"id": "when", "label": "Quand", "type": "choice", "options": ["Midi", "Soir"]}]}"#,
            #"TOOL show {"type": "buttons", "options": ["Relancer maintenant", "Cette nuit"]}"#,
        ] { try await say(text, in: blocks, other) }
        try await other.changeConversations([blocks], ConversationChanges(title: "Sauvegarde du homelab"))
        try server.set(mode: "quota")
        defer { try? server.set(mode: "ok") }
        try await say("Continue le plan", in: outcome, other)
        try server.set(mode: "ok")
        try await other.changeConversations([outcome], ConversationChanges(title: "Quota épuisé"))
        try await say(#"TOOL task {"action": "create", "name": "\#(name)", "schedule": "0 8 * * 1-5", "prompt": "SAY Trois sujets"}"#, in: newID(), other)
        open("tasks", [])
        let card = app.buttons.matching(NSPredicate(format: "identifier == 'task' AND label CONTAINS %@", name)).firstMatch
        XCTAssert(card.waitForExistence(timeout: 15))
        card.press(forDuration: 0.8)
        tap("Lancer maintenant")
        try await eventually("the task did not run") { card.label.contains("Non lu") }
        Self.seed = Seed(blocks: blocks, outcome: outcome, task: name)
        return Self.seed!
    }

    private func say(_ text: String, in conversation: String, _ other: API) async throws {
        let before = (try? await other.messages(conversation, around: 100).count) ?? 0
        _ = try await other.sendIncognito(OutgoingMessage(text: text), to: conversation)
        try await eventually("no answer to \(text)") {
            let messages = (try? await other.messages(conversation, around: 100)) ?? []
            return messages.count > before + 1 && [.done, .failed].contains(messages.last?.status)
        }
    }

    /// Light, then dark for its colors only.
    private func inBothThemes(_ page: String, _ go: (_ types: XCUIAccessibilityAuditType, _ theme: String) async throws -> Void) async throws {
        for theme in ["light", "dark"] {
            XCUIDevice.shared.appearance = theme == "dark" ? .dark : .light
            open(page, ["-theme", theme])
            try await go(theme == "light" ? Self.all : .contrast, theme)
        }
    }

    private func look(_ name: String, _ theme: String, _ types: XCUIAccessibilityAuditType) throws {
        try shoot("\(theme)-chat-\(name)")
        let list = app.scrollViews["messages"], keyboard = app.keyboards.firstMatch
        let words = list.exists ? Self.labels(try list.snapshot()) : []
        let composer = ["stop", "engine"].map { app.buttons[$0] }.first(where: \.exists)?.frame.minY ?? app.frame.maxY
        let clear = app.navigationBars.firstMatch.frame.maxY + 30 ... max(composer - 40, 200)
        let suggestions = keyboard.exists ? keyboard.frame.minY - 50 : .infinity
        try audit("\(name) \(theme)", types) { issue, element in
            switch issue.auditType {
            // iOS fades what goes under the bars.
            case .contrast where words.contains(element.label): !(clear.contains(element.frame.minY) && clear.contains(element.frame.maxY))
            // Over that same fading. Its colors make 6.5 to 1 or more.
            case .contrast: element.identifier == "stop"
            // The title of iOS.
            case .hitRegion: element.frame.maxY < clear.lowerBound - 30 && element.identifier.isEmpty
            // The words of an agent, and the suggestions of the keyboard.
            case .sufficientElementDescription: !element.label.isEmpty && element.elementType == .staticText || element.frame.minY >= suggestions
            default: false
            }
        }
    }

    private static func labels(_ element: any XCUIElementSnapshot) -> Set<String> {
        element.children.reduce([element.label]) { $0.union(labels($1)) }
    }

    private func openChat(_ conversation: String, _ arguments: [String]) {
        app.terminate()
        app.launchArguments = ["-open", "suba://conversation/\(conversation)"] + arguments
        app.launch()
        XCTAssert(field.waitForExistence(timeout: 10))
    }

    /// The list, from its end to its beginning.
    private func pages(_ count: Int, _ each: (Int) throws -> Void) rethrows {
        for page in 1...count {
            try each(page)
            app.scrollViews["messages"].firstMatch.swipeDown(velocity: .slow)
        }
    }

    func testList() async throws {
        _ = try await seed()
        try await inBothThemes("discussions") { types, theme in
            XCTAssert(discussion("homelab").waitForExistence(timeout: 10))
            try look("list", theme, types)
            app.searchFields.firstMatch.tap()
            app.searchFields.firstMatch.typeText("copies")
            XCTAssert(app.buttons["result"].firstMatch.waitForExistence(timeout: 10))
            try look("search", theme, types)
        }
    }

    func testMessages() async throws {
        let seed = try await seed()
        for theme in ["light", "dark"] {
            XCUIDevice.shared.appearance = theme == "dark" ? .dark : .light
            let types: XCUIAccessibilityAuditType = theme == "light" ? Self.all : .contrast
            openChat(seed.blocks, ["-theme", theme])
            XCTAssert(app.buttons["Cette nuit"].firstMatch.waitForExistence(timeout: 10))
            try pages(4) { try look("blocks-\($0)", theme, types) }
            openChat(seed.outcome, ["-theme", theme])
            XCTAssert(app.descendants(matching: .any)["outcome"].firstMatch.waitForExistence(timeout: 10))
            try look("outcome", theme, types)
        }
    }

    func testAtWork() async throws {
        _ = try await seed()
        let other = try await otherDevice(), conversation = newID(), hold = "a11y\(unique)"
        _ = try await other.sendIncognito(OutgoingMessage(text: "HOLD \(hold)"), to: conversation)
        defer { try? server.release(hold) }
        for theme in ["light", "dark"] {
            XCUIDevice.shared.appearance = theme == "dark" ? .dark : .light
            openChat(conversation, ["-theme", theme])
            XCTAssert(app.buttons["stop"].waitForExistence(timeout: 10))
            if app.buttons["work"].firstMatch.waitForExistence(timeout: 3) { app.buttons["work"].firstMatch.tap() }
            try look("at-work", theme, theme == "light" ? Self.all : .contrast)
        }
    }

    func testSheets() async throws {
        let seed = try await seed()
        for theme in ["light", "dark"] {
            XCUIDevice.shared.appearance = theme == "dark" ? .dark : .light
            let types: XCUIAccessibilityAuditType = theme == "light" ? Self.all : .contrast
            openChat(seed.blocks, ["-theme", theme])
            app.buttons["details"].tap()
            XCTAssert(app.buttons["details-agent"].waitForExistence(timeout: 5))
            try look("details", theme, types)
            app.swipeUp()
            app.swipeUp()
            try look("details-end", theme, types)
            openChat(seed.blocks, ["-theme", theme])
            app.navigationBars.buttons.matching(NSPredicate(format: "label ENDSWITH 'Menu d’actions'")).firstMatch.tap()
            tap("Rechercher dans la discussion")
            XCTAssert(app.searchFields.firstMatch.waitForExistence(timeout: 5))
            app.searchFields.firstMatch.typeText("copies")
            XCTAssert(app.buttons["result"].firstMatch.waitForExistence(timeout: 10))
            try look("search-inside", theme, types)
            openChat(seed.outcome, ["-theme", theme])
            text("Continue le plan").press(forDuration: 1)
            tap("Sélectionner")
            XCTAssert(app.textViews["selectable"].waitForExistence(timeout: 5))
            try look("selection", theme, types)
        }
    }

    func testNewAndIncognito() async throws {
        _ = try await seed()
        try await inBothThemes("discussions") { types, theme in
            startConversation()
            try look("new", theme, types)
            app.buttons["incognito"].firstMatch.tap()
            waitFor("Rien n’est gardé")
            try look("incognito", theme, types)
            app.buttons["details"].tap()
            app.swipeUp()
            try look("incognito-details", theme, types)
        }
    }

    func testRuns() async throws {
        let seed = try await seed()
        try await inBothThemes("tasks") { types, theme in
            tap(seed.task)
            XCTAssert(app.buttons["run"].firstMatch.waitForExistence(timeout: 10))
            try look("runs", theme, types)
        }
    }

    /// To look at: nothing may be cut.
    func testVeryLargeText() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SUBA_SHOTS"] == nil, "SUBA_SHOTS is not set")
        let seed = try await seed()
        open("discussions", Self.largest)
        try shoot("large-list")
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("copies")
        XCTAssert(app.buttons["result"].firstMatch.waitForExistence(timeout: 10))
        try shoot("large-search")
        open("discussions", Self.largest)
        startConversation()
        try shoot("large-new")
        app.buttons["incognito"].firstMatch.tap()
        waitFor("Rien n’est gardé")
        try shoot("large-incognito")
        XCTAssert(app.buttons["details"].exists)
        openChat(seed.outcome, Self.largest)
        try shoot("large-outcome")
        let other = try await otherDevice(), working = newID(), hold = "a11y\(unique)"
        _ = try await other.sendIncognito(OutgoingMessage(text: "HOLD \(hold)"), to: working)
        openChat(working, Self.largest)
        XCTAssert(app.buttons["stop"].waitForExistence(timeout: 10))
        try shoot("large-at-work")
        try server.release(hold)
        openChat(seed.blocks, Self.largest)
        for page in 1...9 {
            try shoot("large-blocks-\(page)")
            app.scrollViews["messages"].firstMatch.swipeDown()
        }
        app.buttons["details"].tap()
        XCTAssert(app.buttons["details-agent"].waitForExistence(timeout: 5))
        for page in 1...3 {
            app.swipeUp()
            try shoot("large-details-\(page)")
        }
        open("tasks", Self.largest)
        tap(seed.task)
        XCTAssert(app.buttons["run"].firstMatch.waitForExistence(timeout: 10))
        try shoot("large-runs")
    }
}
