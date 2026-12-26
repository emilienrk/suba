import SubaCore
import SubaTesting
import XCTest

/// An agent that gives missions to sub-agents: what shows of them from their chief, and what the user does with them.
final class SubAgentsTests: TrialCase {
    private var other: API!
    private var holds: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        try server.set(mode: "ok")
        other = try await otherDevice()
        func right(_ isOn: Bool) -> AgentChanges {
            var changes = AgentChanges()
            changes.delegate = isOn
            return changes
        }
        _ = try await other.changeAgent("assistant", right(true))
        let off = right(false)
        holds = ["security\(unique)", "tests\(unique)"]
        func start(_ title: String, _ mission: String, _ more: String = "") -> String {
            #"TOOL delegate {"action": "start", "title": "\#(title)", "text": "\#(mission)"\#(more)}"#
        }
        let security = "Relis le serveur comme un spécialiste de la sécurité. Cherche où une **entrée** de l’extérieur atteint une commande ou un fichier."
        let tests = "Lance les tests, et dis lesquels sont lents ou échouent une fois sur deux."
        try server.set(script: [
            "Relis ce projet avec deux sous-agents, dont un sur Codex": [
                start("Relecture sécurité", security), start("Tests lents", tests, #", "backend": "codex""#),
                "SAY J’ai lancé deux agents : un relit la sécurité, l’autre cherche les tests lents. Je reviens quand ils ont fini.",
            ].joined(separator: "\n"),
            security: "HOLD \(holds[0])\nSAY Rien de grave. Un seul point : le nom d’un fichier reçu n’est pas vérifié.",
            tests: "HOLD \(holds[1])\nSAY 781 tests passent. Le plus lent prend 4 secondes.",
            "results. They only see what you write now.)": "SAY Les deux ont fini. **Sécurité** : un nom de fichier à vérifier. **Tests** : tous passent, le plus lent en 4 secondes.",
            "Regarde aussi les webhooks": "SAY Vu : ils demandent un secret.",
            "Quel fichier ?": "SAY `attachments.py`, dans `take`.",
        ])
        addTeardownBlock { [other, server, holds] in
            for hold in holds { try? server?.release(hold) }
            try? server?.set(script: [:])
            try? server?.set(mode: "ok")
            _ = try? await other?.changeAgent("assistant", off)
        }
    }

    private var bars: XCUIElementQuery { app.buttons.matching(identifier: "sub-agent") }

    private func bar(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'sub-agent' AND label BEGINSWITH %@", title)).firstMatch
    }

    private func goBack() { app.navigationBars.buttons.firstMatch.tap() }

    /// Whether it is on or not does not matter in a sub-agent.
    private func words(startingWith start: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    func testTwoSubAgents() async throws {
        try launchPaired()
        startConversation()
        write("Relis ce projet avec deux sous-agents, dont un sur Codex")
        XCTAssert(bar("Tests lents").waitForExistence(timeout: 20))
        XCTAssert(words(startingWith: "J’ai lancé deux agents").waitForExistence(timeout: 10))
        XCTAssertEqual(bars.count, 2)
        XCTAssert(bar("Tests lents").label.contains("Codex") && bar("Relecture").label.contains("Claude"), bar("Tests lents").label)
        let line = app.buttons["agents"].firstMatch
        XCTAssert(line.waitForExistence(timeout: 5) && line.label.contains("2 agents"), line.label)
        XCTAssert(app.buttons["stop-agents"].exists && !app.buttons["stop"].exists)
        try shoot("sub-agents-bars")

        // It joins the work, which this fake agent only looks at in this mode.
        try server.set(mode: "steer")
        bar("Relecture").tap()
        let mission = app.descendants(matching: .any)["mission"].firstMatch
        XCTAssert(mission.waitForExistence(timeout: 5) && mission.label.contains("Assistant"), mission.label)
        XCTAssert(words(startingWith: "Looking.").exists, "what it says on the way does not show")
        write("Regarde aussi les webhooks")
        try shoot("sub-agent")
        try server.release(holds[0])
        XCTAssert(words(startingWith: "Rien de grave").waitForExistence(timeout: 15))
        goBack()
        XCTAssert(bar("Relecture").waitForNonExistence(timeout: 5) && bar("Tests lents").exists)
        XCTAssertFalse(words(startingWith: "Les deux ont fini").exists)
        try shoot("sub-agents-one-left")
        try server.set(mode: "ok")

        try server.release(holds[1])
        let last = words(startingWith: "Les deux ont fini")
        XCTAssert(last.waitForExistence(timeout: 15))
        XCTAssert(bars.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertFalse(words(startingWith: "The sub-agent").exists || words(startingWith: "The user").exists)
        try await eventually("the list did not follow the last answer") { last.frame.maxY < app.buttons["engine"].firstMatch.frame.minY }
        try shoot("sub-agents-over")

        line.tap()
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Relecture sécurité'")).firstMatch
        XCTAssert(first.waitForExistence(timeout: 5))
        try shoot("sub-agents-list")
        first.tap()
        XCTAssert(words(startingWith: "Rien de grave").waitForExistence(timeout: 5))
        write("Quel fichier ?")
        waitFor("attachments.py, dans take.")
        goBack()
        XCTAssert(line.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Les deux ont fini'")).count, 1, "it was woken again")

        // They are in no list, and the chief is where going back from one of them leads.
        goBack()
        XCTAssert(discussion("Relis ce projet").waitForExistence(timeout: 5) || app.buttons["discussion"].firstMatch.exists)
        XCTAssertFalse(discussion("Relecture sécurité").exists)
        let agent = try await subAgent("Tests lents")
        relaunch(page: "suba://conversation/\(agent)")
        XCTAssert(words(startingWith: "781 tests").waitForExistence(timeout: 10))
        goBack()
        XCTAssert(line.waitForExistence(timeout: 5), "going back does not lead to the chief")
    }

    func testAQuestionThenStopThemAll() async throws {
        try server.set(script: [
            "Range mes notes à deux": [
                #"TOOL delegate {"action": "start", "title": "Notes de 2025", "text": "Classe les notes de 2025"}"#,
                #"TOOL delegate {"action": "start", "title": "Notes de 2026", "text": "Classe les notes de 2026"}"#, "SAY C’est parti.",
            ].joined(separator: "\n"),
            "Classe les notes de 2025": #"TOOL ask_user {"question": "Je garde les doublons ?", "options": ["Oui", "Non"]}"#,
            "Classe les notes de 2026": "HOLD \(holds[0])",
        ])
        try launchPaired()
        startConversation()
        write("Range mes notes à deux")
        let asking = app.buttons.matching(NSPredicate(format: "identifier == 'sub-agent' AND label CONTAINS 'attend ta réponse'")).firstMatch
        XCTAssert(asking.waitForExistence(timeout: 20))
        XCTAssert(words(startingWith: "C’est parti").waitForExistence(timeout: 10))
        try shoot("sub-agents-question")
        goBack()
        XCTAssert(app.staticTexts["Un agent attend ta réponse"].waitForExistence(timeout: 5) || discussion("Un agent attend ta réponse").exists)
        try shoot("sub-agents-in-the-list")
        app.buttons["discussion"].firstMatch.tap()
        asking.tap()
        let no = app.buttons["Non"].firstMatch
        XCTAssert(no.waitForExistence(timeout: 5))
        no.tap()
        goBack()
        XCTAssert(asking.waitForNonExistence(timeout: 10))
        app.buttons["stop-agents"].tap()
        XCTAssert(bars.firstMatch.waitForNonExistence(timeout: 10))
        app.buttons["agents"].firstMatch.tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Arrêté'")).firstMatch.waitForExistence(timeout: 5))
    }

    /// Off at first. It is the user who gives it, on the page of the agent.
    func testTheRight() async throws {
        var off = AgentChanges()
        off.delegate = false
        _ = try await other.changeAgent("assistant", off)
        try launchPaired()
        app.tabBars.buttons["Réglages"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Assistant'")).firstMatch.tap()
        let right = app.switches["delegate"].firstMatch
        for _ in 0..<8 where !right.exists || !right.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertEqual(right.value as? String, "0")
        right.switches.firstMatch.tap()
        try shoot("sub-agents-right")
        app.buttons["Enregistrer"].firstMatch.tap()
        try await eventually("the server does not have it") { try await other.agent("assistant").delegate == true }
    }

    private func subAgent(_ title: String) async throws -> String {
        let found = try await other.search(title).last { $0.message == nil }
        return try XCTUnwrap(found, "no \(title)").conversation
    }
}
