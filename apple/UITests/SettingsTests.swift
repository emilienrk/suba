import SQLite3
import SubaCore
import SubaTesting
import XCTest

/// Everything that is set outside of a conversation. With `TEST_RUNNER_SUBA_SHOTS`, a picture of each page.
final class SettingsTests: TrialCase {
    private func open(_ page: String) {
        relaunch(page: "suba://settings/\(page)")
        XCTAssert(app.tabBars.buttons["Réglages"].waitForExistence(timeout: 10))
    }

    private func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }
    private func button(_ words: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch }

    /// A row that is under the screen does not exist yet.
    private func reach(_ element: XCUIElement, file: StaticString, line: UInt) {
        if !element.waitForExistence(timeout: 3) || !element.isHittable {
            for _ in 0..<12 where !element.exists || !element.isHittable { app.swipeUp(velocity: .slow) }
            for _ in 0..<12 where !element.exists || !element.isHittable { app.swipeDown(velocity: .slow) }
        }
        XCTAssert(element.waitForExistence(timeout: 10), "\(element) is not on the screen", file: file, line: line)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        reach(element, file: file, line: line)
        element.tap()
    }

    private func toggle(_ name: String) -> XCUIElement { app.switches[name].firstMatch }

    private func flip(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let toggle = toggle(name)
        reach(toggle, file: file, line: line)
        let before = toggle.value as? String
        toggle.switches.firstMatch.tap()  // the row itself does not answer to a touch
        wait(for: [expectation(for: NSPredicate(format: "value != %@", before ?? ""), evaluatedWith: toggle)], timeout: 5)
    }

    private func type(_ text: String, in field: XCUIElement) {
        tap(field)
        field.typeText(text)
    }

    // MARK: Agents

    /// It answers, and its CLI is started without what it takes to make a file.
    func testAnAgentWithoutTerminal() async throws {
        try launchPaired()
        let name = "Lecteur \(unique)", other = try await otherDevice()
        open("")
        tap(button("Nouvel agent"))
        type(name, in: element("name"))
        type("Lit et résume", in: element("description"))
        type("Trois phrases au plus.", in: element("instructions"))
        app.swipeUp()
        XCTAssertEqual(toggle("terminal").value as? String, "0")
        XCTAssertEqual(toggle("web").value as? String, "1")
        app.swipeDown()
        tap(app.buttons["Changer l’avatar"])
        tap(app.buttons["book"])
        tap(app.buttons["Turquoise"])
        try shoot("avatar")
        app.buttons["OK"].tap()
        try shoot("agent-new")
        app.buttons["Créer"].tap()
        XCTAssert(button(name).waitForExistence(timeout: 10))
        let made = try await agent(name, other)
        addTeardownBlock { try? await other.deleteAgent(made.id) }
        XCTAssertEqual(made.avatar, .init(symbol: "book", color: "#0f766e"))
        XCTAssertEqual(made.instructions?.trimmingCharacters(in: .whitespacesAndNewlines), "Trois phrases au plus.")

        app.tabBars.buttons["Discussions"].tap()
        startConversation(with: name)
        let word = "bonjour\(unique)"
        write("SAY \(word)")
        waitFor(word)
        let call = try XCTUnwrap(calls().last { ($0["prompt"] as? String)?.contains(word) == true })
        let arguments = try XCTUnwrap(call["args"] as? [String]), tools = try XCTUnwrap(arguments.firstIndex(of: "--tools"))
        XCTAssertEqual(arguments[tools + 1], "Read,WebSearch,WebFetch")
        XCTAssert(arguments.contains("dontAsk") && !arguments.contains("bypassPermissions"))
    }

    func testChangeAnAgent() async throws {
        try launchPaired()
        let other = try await otherDevice(), name = "Coach \(unique)"
        var changes = AgentChanges()
        (changes.name, changes.models) = (name, ["claude": "opus"])
        let id = try await other.addAgent(changes).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        open("")
        tap(button(name))
        XCTAssert(element("instructions").waitForExistence(timeout: 10))
        try await Task.sleep(for: .seconds(2))  // the engines take a moment to answer
        try shoot("agent")
        reach(app.buttons["model"], file: #filePath, line: #line)
        XCTAssertEqual(app.buttons["model"].value as? String, "Opus 5.5")

        choose("Effort", "Élevé")
        flip("terminal")
        app.buttons["Enregistrer"].tap()
        try await eventually("the changes are not on the server") {
            let agent = try await other.agent(id)
            return agent.effort == "high" && !agent.terminal && agent.models == ["claude": "opus"]
        }

        // Another engine forgets the model, and this one cannot do without the web.
        choose("Moteur", "Antigravity")
        XCTAssertEqual(app.buttons["model"].value as? String, "Par défaut")
        reach(toggle("web"), file: #filePath, line: #line)
        XCTAssertEqual(toggle("web").value as? String, "1")
        XCTAssertFalse(toggle("web").isEnabled)
        XCTAssert(app.staticTexts["Toujours actif avec Antigravity"].exists || toggle("web").label.contains("Toujours actif"))
        try shoot("agent-rights")
        app.buttons["Annuler"].tap()
        tap(app.buttons["Abandonner"])
        XCTAssert(app.buttons["Enregistrer"].waitForNonExistence(timeout: 5))

        // A folder that does not exist is refused, and nothing of what was typed is lost.
        let folder = app.textFields["folder"]  // the tab « Fichiers » has the same name
        for _ in 0..<3 where !folder.isHittable { app.swipeDown() }
        type("/nulle/part", in: folder)
        app.buttons["Enregistrer"].tap()
        XCTAssert(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS '/nulle/part'")).firstMatch.waitForExistence(timeout: 10))
        try shoot("agent-refused")
        app.alerts.buttons.firstMatch.tap()
        XCTAssertEqual(folder.value as? String, "/nulle/part")
        app.buttons["Annuler"].tap()
        tap(app.buttons["Abandonner"])
    }

    /// Every server, or some of them. One that is too old to list them asks for a name.
    func testTheServersOfAnAgent() async throws {
        try launchPaired()
        let other = try await otherDevice(), number = unique
        var changes = AgentChanges()
        changes.name = "Outils \(number)"
        let id = try await other.addAgent(changes).id, listed = try await other.mcpServers()
        addTeardownBlock { try? await other.deleteAgent(id) }
        open("")
        tap(button("Outils \(number)"))
        if let listed {
            try XCTSkipIf(listed.isEmpty, "this server has no MCP server")
            for server in listed { reach(toggle(server.name), file: #filePath, line: #line) }
            flip(listed[0].name)
            try shoot("agent-servers")
            app.buttons["Enregistrer"].tap()
            try await eventually("the choice is not on the server") { try await other.agent(id).mcpServers == listed.dropFirst().map(\.name).sorted() }
        } else {
            flip("all-servers")
            type("inconnu\n", in: app.textFields["Ajouter par son nom"])
            XCTAssert(toggle("inconnu").waitForExistence(timeout: 5))
            try shoot("agent-servers")
            app.buttons["Enregistrer"].tap()
            XCTAssert(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS 'config.yaml'")).firstMatch.waitForExistence(timeout: 10))
            app.alerts.buttons.firstMatch.tap()
        }
    }

    /// Made on the server, as an agent would. Gone at the end of the test, unless the test takes it away itself.
    private func addSkill(_ name: String, _ description: String) throws -> URL {
        let folder = server.folder.appending(path: "suba/workspace/skills/\(name)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try Data("---\nname: \(name)\ndescription: \(description)\n---\n".utf8).write(to: folder.appending(path: "SKILL.md"))
        return folder
    }

    /// All of them, or those that are ticked. One that is deleted later does not get in the way, and none works without the terminal.
    func testTheSkillsOfAnAgent() async throws {
        try launchPaired()
        let other = try await otherDevice(), number = unique, (backup, notes, old) = ("backup-\(number)", "notes-\(number)", "old-\(number)")
        guard try await other.skills() != nil else { return try await withoutSkills(other) }
        _ = try addSkill(backup, "Vérifie la sauvegarde de la nuit et dit ce qui manque, dossier par dossier")
        _ = try addSkill(notes, "Range une note")
        let gone = try addSkill(old, "Ne sert plus")
        let kept = "zz-\(number)"  // stays off: with every switch on, the agent gets all of them again
        _ = try addSkill(kept, "Reste éteint")
        var changes = AgentChanges()
        (changes.name, changes.terminal) = ("Doué \(number)", true)
        let id = try await other.addAgent(changes).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        open("")
        tap(button("Doué \(number)"))
        for name in [backup, notes, old, kept] { reach(toggle(name), file: #filePath, line: #line) }
        flip(backup)
        flip(kept)
        try shoot("agent-skills")
        app.buttons["Enregistrer"].tap()
        try await eventually("the choice is not on the server") { try await other.agent(id).skills == [notes, old] }

        try FileManager.default.removeItem(at: gone)
        open("")
        tap(button("Doué \(number)"))
        flip(backup)
        XCTAssertFalse(toggle(old).exists)
        app.buttons["Enregistrer"].tap()
        try await eventually("the deleted one was sent back") { try await other.agent(id).skills == [backup, notes] }

        XCTAssert(app.buttons["Enregistrer"].waitForNonExistence(timeout: 5))
        flip(kept)
        app.buttons["Enregistrer"].tap()
        try await eventually("it does not have them all again") { try await other.agent(id).skills == nil }
        XCTAssert(app.buttons["Enregistrer"].waitForNonExistence(timeout: 5))
        flip("terminal")
        reach(toggle(backup), file: #filePath, line: #line)
        XCTAssertFalse(toggle(backup).isEnabled)
        reach(text("Il lui faut « Terminal et fichiers »."), file: #filePath, line: #line)
        try shoot("agent-skills-off")
    }

    /// A server that is older than the choice of skills: nothing speaks of them, and an agent is made and changed as before.
    private func withoutSkills(_ other: API) async throws {
        let name = "Ancien \(unique)"
        open("")
        tap(button("Nouvel agent"))
        type(name, in: element("name"))
        reach(toggle("suba"), file: #filePath, line: #line)
        XCTAssertFalse(text("Skills").exists)
        app.buttons["Créer"].tap()
        XCTAssert(button(name).waitForExistence(timeout: 10))
        let id = try await agent(name, other).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        tap(button(name))
        flip("terminal")
        app.buttons["Enregistrer"].tap()
        try await eventually("the change is not on the server") { try await other.agent(id).terminal }
        open("tools")
        XCTAssert(text("Serveurs MCP").waitForExistence(timeout: 10))
        XCTAssertFalse(text("Skills").exists)
        try shoot("tools-old")
    }

    func testTheTools() async throws {
        try launchPaired()
        let other = try await otherDevice(), number = unique, name = "backup-\(number)"
        let skills = try await other.skills(), servers = try await other.mcpServers()
        try XCTSkipIf(skills == nil, "this server has no choice of skills")
        open("tools")
        if skills == [] { waitFor("Aucun skill") }
        try shoot("tools-empty")
        _ = try addSkill(name, "Vérifie la sauvegarde de la nuit et dit ce qui manque, dossier par dossier")
        _ = try addSkill("notes-\(number)", "Range une note")
        let known = try await other.skills()?.map(\.name) ?? []
        var changes = AgentChanges()
        (changes.name, changes.terminal) = ("Doué \(number)", true)
        let able = try await other.addAgent(changes).id
        (changes.name, changes.terminal) = ("Lecteur \(number)", false)
        let reader = try await other.addAgent(changes).id
        addTeardownBlock { for id in [able, reader] { try? await other.deleteAgent(id) } }
        open("tools")
        XCTAssert(button(name).waitForExistence(timeout: 10))
        XCTAssert(button(name).label.contains("Doué \(number)") && !button(name).label.contains("Lecteur \(number)"), button(name).label)
        try shoot("tools")

        tap(button(name))
        let switches = { (agent: String) in self.app.switches.matching(NSPredicate(format: "label CONTAINS %@", agent)).firstMatch }
        reach(switches("Lecteur \(number)"), file: #filePath, line: #line)
        XCTAssertFalse(switches("Lecteur \(number)").isEnabled)
        XCTAssertEqual(switches("Lecteur \(number)").value as? String, "0")
        flip("Doué \(number)")
        try await eventually("it still has it") { try await other.agent(able).skills == known.filter { $0 != name }.sorted() }
        try await eventually("the switch waits") { switches("Doué \(number)").isEnabled }
        try shoot("tool")
        flip("Doué \(number)")
        try await eventually("it does not have them all again") { try await other.agent(able).skills == nil }

        guard let server = servers?.first else { return }
        open("tools")
        tap(button(server.name))
        try await eventually("the switch waits") { switches("Doué \(number)").isEnabled }
        flip("Doué \(number)")
        try await eventually("it still has the server") { try await other.agent(able).mcpServers?.contains(server.name) == false }
        try shoot("tool-server")
    }

    /// The first of the servers, off for all until the user gives it, there or on the page of an agent.
    func testSubaAmongTheTools() async throws {
        try launchPaired()
        let other = try await otherDevice(), name = "Majordome \(unique)"
        var changes = AgentChanges()
        changes.name = name
        let id = try await other.addAgent(changes).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        let isOff = try await other.agent(id).suba
        XCTAssertEqual(isOff, false)
        open("tools")
        XCTAssert(button("Suba").waitForExistence(timeout: 10))
        XCTAssert(!button("Suba").label.contains(name), button("Suba").label)
        try shoot("tools-suba")
        tap(button("Suba"))
        flip(name)
        try await eventually("it does not have it") { try await other.agent(id).suba == true }
        try await eventually("its servers changed too") { try await other.agent(id).mcpServers == nil }
        try shoot("tool-suba")

        open("")
        tap(button(name))
        reach(toggle("suba"), file: #filePath, line: #line)
        XCTAssertEqual(toggle("suba").value as? String, "1")
        try shoot("agent-suba")
        flip("suba")
        app.buttons["Enregistrer"].tap()
        try await eventually("it still has it") { try await other.agent(id).suba == false }
    }

    /// To look at: the skills of an agent, the tools, and one of them.
    func testPicturesOfTheTools() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SUBA_SHOTS"] == nil, "SUBA_SHOTS is not set")
        try launchPaired()
        let other = try await otherDevice()
        let looks = ["light": ["-theme", "light"], "dark": ["-theme", "dark"],
                     "large": ["-theme", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]]
        func go(_ page: String, _ look: String) {
            app.terminate()
            app.launchArguments = ["-open", "suba://settings/\(page)"] + looks[look]!
            app.launch()
        }
        for look in looks.keys {
            go("tools", look)
            XCTAssert(app.navigationBars["Outils"].waitForExistence(timeout: 10))
            try await Task.sleep(for: .seconds(1))
            try shoot("empty-\(look)")
        }
        _ = try addSkill("sauvegarde", "Vérifie la sauvegarde de la nuit et dit ce qui manque, dossier par dossier")
        _ = try addSkill("revue-de-presse", "Résume les nouvelles du matin")
        var changes = AgentChanges()
        (changes.name, changes.terminal, changes.skills) = ("Archiviste", true, ["sauvegarde"])
        let able = try await other.addAgent(changes).id
        (changes.name, changes.terminal, changes.skills) = ("Lecteur", false, .some(nil))
        let reader = try await other.addAgent(changes).id
        addTeardownBlock { for id in [able, reader] { try? await other.deleteAgent(id) } }
        for look in looks.keys {
            for (name, last) in [("Archiviste", "able"), ("Lecteur", "reader")] {
                go("", look)
                tap(button(name))
                reach(toggle("sauvegarde"), file: #filePath, line: #line)
                app.swipeUp(velocity: .slow)
                try await Task.sleep(for: .seconds(1))
                try shoot("agent-\(last)-\(look)")
            }
            go("tools", look)
            XCTAssert(button("sauvegarde").waitForExistence(timeout: 10))
            try shoot("tools-\(look)")
            tap(button("sauvegarde"))
            try await Task.sleep(for: .seconds(1))
            try shoot("tool-\(look)")
            go("tools", look)
            tap(button("Suba"))
            try await Task.sleep(for: .seconds(1))
            try shoot("tool-suba-\(look)")
        }
    }

    func testMoveAndDeleteAnAgent() async throws {
        try launchPaired()
        let other = try await otherDevice(), name = "Dernier \(unique)"
        var changes = AgentChanges()
        changes.name = name
        let id = try await other.addAgent(changes).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        open("")
        XCTAssert(button(name).waitForExistence(timeout: 10))
        app.buttons["Modifier"].tap()
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Réorganiser'"))
        XCTAssert(handles.firstMatch.waitForExistence(timeout: 5))
        try shoot("agents-edit")
        let handle = handles.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        handle.press(forDuration: 0.6, thenDragTo: handles.element(boundBy: 0))
        try await eventually("it has not moved") { try await other.agent(id).position < 3 }
        app.buttons["OK"].firstMatch.tap()
        XCTAssert(app.buttons["Modifier"].waitForExistence(timeout: 5))

        // The list ignores a swipe while its handles go away.
        for _ in 0..<3 where !app.buttons["Supprimer"].firstMatch.waitForExistence(timeout: 1) { button(name).swipeLeft() }
        tap(app.buttons["Supprimer"].firstMatch)
        XCTAssert(app.staticTexts["Supprimer \(name) ?"].waitForExistence(timeout: 5))
        try shoot("agents-delete")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()  // no
        XCTAssert(button(name).waitForExistence(timeout: 5), "it left the list without a yes")
        try await Task.sleep(for: .seconds(1))

        tap(button(name))
        // The row may still be open on its « Supprimer »: that tap has only closed it, as in any list of iOS.
        if !element("instructions").waitForExistence(timeout: 3) { tap(button(name)) }
        XCTAssert(element("instructions").waitForExistence(timeout: 10))
        tap(button("Supprimer cet agent"))
        XCTAssert(app.buttons["Supprimer"].waitForExistence(timeout: 5))
        try shoot("agent-delete")
        app.buttons["Supprimer"].tap()
        XCTAssert(button("Nouvel agent").waitForExistence(timeout: 10))
        XCTAssert(button(name).waitForNonExistence(timeout: 10))
        do { _ = try await other.agent(id); XCTFail("it is still there") } catch let error as APIError { XCTAssertEqual(error.code, .notFound) }
    }

    private func agent(_ name: String, _ api: API) async throws -> Agent {
        // Its id is made from its name, in the way of the server.
        try await api.agent(name.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    private func choose(_ picker: String, _ value: String) {
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", picker)).firstMatch)
        let choice = app.buttons[value].firstMatch
        XCTAssert(choice.waitForExistence(timeout: 15), "no \(value)")
        choice.tap()
    }

    /// What the fake CLIs were started with.
    private func calls() throws -> [[String: Any]] {
        try String(contentsOf: server.folder.appending(path: "fakes/calls.jsonl"), encoding: .utf8).split(separator: "\n")
            .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    // MARK: Secrets

    /// Its value reaches the server, and is nowhere in the folders of the app, nor on its screen.
    func testASecret() async throws {
        try launchPaired()
        let other = try await otherDevice(), name = "TOKEN_\(unique)", (first, second) = ("pamplemousse\(unique)", "clementine\(unique)")
        open("secrets")
        tap(button("Ajouter un secret"))
        type(name, in: element("name"))
        type(first, in: element("value"))
        flip("Assistant")
        try shoot("secret-new")
        app.buttons["Enregistrer"].tap()
        XCTAssert(button(name).waitForExistence(timeout: 10))
        XCTAssertFalse(try environment().contains(first))
        let vault = server.folder.appending(path: "suba/vault.enc")
        let encrypted = try Data(contentsOf: vault)
        XCTAssertNil(encrypted.range(of: Data(first.utf8)))
        try await eventually("no agent has it") { try await other.agent("assistant").secrets.contains(name) }
        try shoot("secrets")

        tap(button(name))
        try await eventually("its agent is not shown") { toggle("Assistant").value as? String == "1" }
        flip("Assistant")
        try await eventually("the agent still has it") { try await !other.agent("assistant").secrets.contains(name) }
        type(second, in: element("value"))
        app.buttons["Remplacer la valeur"].tap()
        waitFor("Remplacée")
        XCTAssertFalse(try environment().contains(second))
        let replaced = try Data(contentsOf: vault)
        XCTAssertNotEqual(encrypted, replaced)
        XCTAssertNil(replaced.range(of: Data(second.utf8)))
        try shoot("secret")
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        for value in [first, second] { XCTAssertEqual(try filesOfTheApp(with: value), []) }
        // The search finds what is there: the name of the server is in its database.
        XCTAssertFalse(try filesOfTheApp(with: "Assistant").isEmpty)
        app.activate()

        tap(button("Supprimer ce secret"))
        tap(app.buttons["Supprimer"])
        XCTAssert(button("Ajouter un secret").waitForExistence(timeout: 10))
        let secrets = try await other.secrets()
        XCTAssertFalse(secrets.contains { $0.name == name })
    }

    private func environment() throws -> String { try String(contentsOf: server.folder.appending(path: "suba/.env"), encoding: .utf8) }

    /// In every container of the app and of its extensions, in UTF-8 and in UTF-16. A simulator sees the files of the Mac.
    private func filesOfTheApp(with text: String) throws -> [String] {
        let containers = URL.homeDirectory.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(containers.lastPathComponent, "Containers")
        let words = [Data(text.utf8), text.data(using: .utf16LittleEndian)!]
        var found: [String] = [], searched = 0
        for kind in ["Data/Application", "Data/PluginKitPlugin", "Shared/AppGroup"] {
            for container in (try? FileManager.default.contentsOfDirectory(at: containers.appending(path: kind), includingPropertiesForKeys: nil)) ?? [] {
                let owner = NSDictionary(contentsOf: container.appending(path: ".com.apple.mobile_container_manager.metadata.plist"))?["MCMMetadataIdentifier"]
                guard let owner = owner as? String, owner.contains("com.example.suba"), !owner.contains("UITests") else { continue }
                searched += 1
                for case let file as URL in FileManager.default.enumerator(at: container, includingPropertiesForKeys: nil) ?? .init() {
                    guard let content = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
                    if words.contains(where: { content.range(of: $0) != nil }) { found.append(file.path()) }
                }
            }
        }
        XCTAssertGreaterThan(searched, 0, "the containers of the app were not found")
        return found
    }

    // MARK: Memory

    func testTheMemory() async throws {
        try launchPaired()
        let other = try await otherDevice(), fact = "Homelab sous Proxmox \(unique)", quote = "mon homelab tourne sous Proxmox"
        _ = try await other.changeMemory(file: "MEMORY.md", text: "Aime le thé\n\(fact)")
        try remember([["id": "c\(unique)", "date": "2026-12-22 18:05 CET", "file": "MEMORY.md", "before": "Aime le café", "after": fact,
                       "quotes": "“\(quote)”", "position": 1]])
        open("memory")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'fact' AND label CONTAINS %@", fact)).firstMatch
        XCTAssert(row.waitForExistence(timeout: 10))
        XCTAssert(row.label.contains(quote), row.label)
        try shoot("memory")

        tap(row)
        XCTAssert(element("text").waitForExistence(timeout: 5))
        try shoot("memory-fact")
        app.buttons["Annuler"].firstMatch.tap()
        XCTAssertFalse(app.buttons["undo"].exists)
        tap(app.buttons["history"])
        tap(app.buttons["undo"].firstMatch)
        try await eventually("nothing was undone") {
            try await other.memory().files.first { $0.name == "MEMORY.md" }?.text.contains("Aime le café") == true
        }
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(row.waitForNonExistence(timeout: 5))

        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Aime le café'")).firstMatch)
        tap(button("Supprimer ce fait"))
        tap(app.buttons["Supprimer"])
        try await eventually("the fact is still there") {
            try await other.memory().files.first { $0.name == "MEMORY.md" }?.text.contains("Aime le café") == false
        }

        let added = "Parle français \(unique)"
        tap(button("Ajouter un fait"))
        type(added, in: element("text"))
        app.buttons["Enregistrer"].tap()
        XCTAssert(button(added).waitForExistence(timeout: 10))
        let known = try await other.memory()
        XCTAssertEqual(known.files.first { $0.name == "USER.md" }?.facts.last?.text, added)
    }

    /// It writes in the general memory, in its own, or nowhere. Its own is then among the others.
    func testTheMemoryOfAnAgent() async throws {
        try launchPaired()
        let other = try await otherDevice(), name = "Coach \(unique)", fact = "Développé couché \(unique)"
        var changes = AgentChanges()
        changes.name = name
        let id = try await other.addAgent(changes).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        open("")
        tap(button(name))
        reach(toggle("memory_write"), file: #filePath, line: #line)
        XCTAssertFalse(toggle("own_memory").exists)
        flip("memory_write")
        XCTAssert(toggle("own_memory").waitForExistence(timeout: 5))
        flip("memory")
        XCTAssert(toggle("memory_write").waitForNonExistence(timeout: 5))
        flip("own_memory")
        app.buttons["Enregistrer"].tap()
        try await eventually("the rights are not on the server") {
            let agent = try await other.agent(id)
            return !agent.memory && agent.memoryWrite == false && agent.ownMemory == true
        }

        open("memory")
        reach(app.staticTexts[name], file: #filePath, line: #line)
        // The last one of the page: the agent was made last.
        app.swipeUp()
        let add = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ajouter un fait'"))
        tap(add.element(boundBy: add.count - 1))
        type(fact, in: element("text"))
        XCTAssert(app.staticTexts["Une phrase courte. \(name) la lira au prochain message."].exists)
        app.buttons["Enregistrer"].tap()
        XCTAssert(button(fact).waitForExistence(timeout: 10))
        let memory = try await other.memory()
        XCTAssertEqual(memory.files(of: id).first?.known.map(\.text), [fact])
        XCTAssertFalse(memory.files.contains { $0.text.contains(fact) })

        let better = "\(fact) : 80 kg"
        try remember([["id": "c\(unique)", "agent": id, "date": "2026-12-24 18:05 CET", "file": "OWN_MEMORY.md", "before": fact, "after": better,
                       "quotes": "“80 kg”", "position": 0]])
        _ = try await other.changeFact(of: id, in: "OWN_MEMORY.md", from: fact, to: better)
        open("memory-history")
        tap(app.buttons["undo"].firstMatch)
        try await eventually("nothing was undone") { try await other.memory().files(of: id).first?.known.map(\.text) == [fact] }
    }

    /// To look at: the rights of three agents, and the memory with that of two of them.
    func testPicturesOfTheMemory() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SUBA_SHOTS"] == nil, "SUBA_SHOTS is not set")
        try launchPaired()
        let other = try await otherDevice()
        var made: [String] = []
        for (name, symbol, color, reads) in [("Coach", "dumbbell", "#0f766e", true), ("Compta", "eurosign", "#b45309", false)] {
            var changes = AgentChanges()
            (changes.name, changes.avatar) = (name, .init(symbol: symbol, color: color))
            (changes.memory, changes.memoryWrite, changes.ownMemory) = (reads, false, true)
            made.append(try await other.addAgent(changes).id)
        }
        let ids = made
        addTeardownBlock { for id in ids { try? await other.deleteAgent(id) } }
        _ = try await other.changeMemory(file: "USER.md", text: "Parle français, réponses courtes")
        _ = try await other.changeMemory(file: "MEMORY.md", text: "Homelab sous Proxmox")
        _ = try await other.changeMemory(of: ids[0], file: "OWN_MEMORY.md", text: "Développé couché : 80 kg\nPas de course, genou fragile")
        try remember([["id": "c\(unique)", "agent": ids[0], "date": "2026-12-24 18:05 CET", "file": "OWN_MEMORY.md", "before": "Développé couché : 75 kg",
                       "after": "Développé couché : 80 kg", "quotes": "“je suis passé à 80 kg au développé couché”", "position": 0],
                      ["id": "d\(unique)", "date": "2026-12-24 03:00 CET", "file": "MEMORY.md", "before": "Homelab chez lui\nSon homelab tourne sous Proxmox",
                       "after": "Homelab sous Proxmox", "quotes": "“j’ai un homelab”\n“il tourne sous Proxmox”", "position": 0],
                      ["id": "e\(unique)", "date": "2026-12-23 03:00 CET", "file": "USER.md", "before": "Train pour Brest le 02/12/2026", "after": "",
                       "quotes": "“je pars à Brest le 2”", "position": 0]])
        for (look, arguments) in ["light": ["-theme", "light"], "dark": ["-theme", "dark"],
                                  "large": ["-theme", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]] {
            func go(_ page: String) {
                app.terminate()
                app.launchArguments = ["-open", "suba://settings/\(page)"] + arguments
                app.launch()
            }
            for name in ["Assistant", "Coach", "Compta"] {
                go("")
                tap(button(name))
                reach(toggle("phone"), file: #filePath, line: #line)
                try await Task.sleep(for: .seconds(1))
                try shoot("rights-\(name)-\(look)")
            }
            go("memory")
            XCTAssert(app.staticTexts["Toi"].waitForExistence(timeout: 10))
            for part in 1...(look == "large" ? 5 : 2) {
                try await Task.sleep(for: .seconds(1))
                try shoot("memory-\(look)-\(part)")
                app.swipeUp()
            }
            tap(app.buttons["history"])
            try await Task.sleep(for: .seconds(1))
            try shoot("history-\(look)")
        }
    }

    /// What the server found in the conversations, by itself.
    private func remember(_ changes: [[String: Any]]) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(server.database.path(percentEncoded: false), &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 5_000)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: changes), as: UTF8.self).replacingOccurrences(of: "'", with: "''")
        XCTAssertEqual(sqlite3_exec(database, """
            DELETE FROM memory_changes;
            INSERT INTO memory_changes (id, agent_id, date, file, before, after, quotes, position)
            SELECT value ->> 'id', value ->> 'agent', value ->> 'date', value ->> 'file', value ->> 'before', value ->> 'after',
                   value ->> 'quotes', value ->> 'position' FROM json_each('\(json)')
            """, nil, nil, nil), SQLITE_OK)
    }

    // MARK: Quotas and logins

    /// The whole way: the link, a wrong code, the right one, and the agent works again.
    func testReconnectAnEngine() async throws {
        try launchPaired()
        try server.set(mode: "logged-out")
        defer { try? server.set(mode: "ok") }
        open("usage")
        XCTAssert(app.staticTexts["Gemini, semaine"].waitForExistence(timeout: 25) || button("Gemini, semaine").exists)
        let reconnect = app.buttons["reconnect claude"]
        XCTAssert(reconnect.waitForExistence(timeout: 15))
        try shoot("usage")
        tap(reconnect)
        XCTAssert(app.buttons["open"].waitForExistence(timeout: 20))
        try shoot("login")
        // The page of the provider covers the app: the server has to wait for the code all the same.
        app.buttons["open"].tap()
        try await Task.sleep(for: .seconds(4))
        try shoot("login-page")
        XCTAssertFalse(app.buttons["open"].isHittable)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)).tap()  // its « Fermer » belongs to Safari, not to the app
        try await Task.sleep(for: .seconds(1.5))
        try shoot("login-back")
        XCTAssert(app.buttons["open"].waitForExistence(timeout: 10))
        let waiting = try await otherDevice().login("claude")
        XCTAssertEqual(waiting.status, .waiting)
        type("mauvais", in: element("answer"))
        app.buttons["Valider"].tap()
        XCTAssert(button("Recommencer").waitForExistence(timeout: 20))
        try shoot("login-failed")
        tap(button("Recommencer"))
        XCTAssert(app.buttons["open"].waitForExistence(timeout: 20))
        type("good#code", in: element("answer"))
        app.buttons["Valider"].tap()
        XCTAssert(app.staticTexts["Claude est connecté"].waitForExistence(timeout: 20))
        try shoot("login-done")
        app.buttons["Terminé"].tap()
        XCTAssert(reconnect.waitForNonExistence(timeout: 15))
        try shoot("usage-connected")

        app.tabBars.buttons["Discussions"].tap()
        startConversation()
        write("SAY reparti \(unique)")
        XCTAssert(app.buttons["work"].waitForExistence(timeout: 15))
    }

    /// Codex gives its code to enter on the page. Closing the sheet gives up on the server too.
    func testGiveUpALogin() async throws {
        try launchPaired()
        try server.set(mode: "logged-out", of: "codex")
        defer { try? server.set(mode: "ok", of: "codex") }
        open("usage")
        tap(app.buttons["reconnect codex"])
        XCTAssert(element("code").waitForExistence(timeout: 20))
        XCTAssertEqual(element("code").label, "6VSI-GCVPT")
        try shoot("login-code")
        let other = try await otherDevice(), waiting = try await other.login("codex")
        XCTAssertEqual(waiting.status, .waiting)
        app.buttons["Fermer"].firstMatch.tap()
        try await eventually("the server still waits") {
            do { _ = try await other.login("codex"); return false } catch let error as APIError { return error.code == .notFound }
        }
    }

    /// opencode signs in with several kinds of accounts, and its page ends the login without a word from the app.
    func testChooseAnAccount() async throws {
        try launchPaired()
        let approved = server.folder.appending(path: "fakes/approved")
        try server.set(mode: "logged-out", of: "opencode")
        defer {
            try? server.set(mode: "ok", of: "opencode")
            try? FileManager.default.removeItem(at: approved)
        }
        open("usage")
        tap(app.buttons["reconnect opencode"])
        tap(app.buttons["GitHub Copilot"])
        XCTAssert(element("code").waitForExistence(timeout: 20))
        XCTAssertEqual(element("code").label, "F421-CE83")
        try Data().write(to: approved)
        XCTAssert(app.staticTexts["opencode est connecté"].waitForExistence(timeout: 20))
    }

    /// The key of a provider of opencode: added, replaced, then removed. It is nowhere in the folders of the app.
    func testTheKeyOfAProvider() async throws {
        try launchPaired()
        let other = try await otherDevice(), (first, second) = ("pamplemousse\(unique)", "clementine\(unique)")
        for left in try await other.providers(of: "opencode").connected where !left.id.isEmpty { try await other.disconnect(left.id, from: "opencode") }
        func serving() async throws -> String? { try await other.providers(of: "opencode").connected.first { $0.provider == "acme" && $0.active }?.id }
        open("usage")
        tap(app.buttons["providers opencode"])
        waitFor("Réglé sur le serveur")
        tap(button("Ajouter une clé"))
        tap(button("Acme"))
        type(first, in: element("value"))
        try shoot("provider-new")
        tap(button("Ajouter la clé"))
        waitFor("Clé enregistrée. Elle sera vérifiée à la première réponse.")
        let added = try await serving()
        XCTAssertNotNil(added)
        try shoot("providers")

        tap(button("Acme"))
        type(second, in: element("value"))
        try shoot("provider")
        tap(button("Remplacer la clé"))
        try await eventually("the former key still serves") { let now = try await serving(); return now != nil && now != added }
        XCTAssert(button("Remplacer la clé").waitForNonExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        for key in [first, second] { XCTAssertEqual(try filesOfTheApp(with: key), []) }
        app.activate()

        tap(button("Acme"))
        tap(button("Retirer la clé"))
        tap(app.buttons["Retirer"])
        try await eventually("the key is still there") { try await serving() == nil }
    }

    /// A provider with an address of its own, which gives no list: its models are written by hand.
    func testAProviderWithItsAddress() async throws {
        try launchPaired()
        let other = try await otherDevice()
        for left in try await other.providers(of: "opencode").added { try await other.removeProvider(left.id, from: "opencode") }
        open("usage")
        tap(app.buttons["providers opencode"])
        tap(button("Ajouter une adresse"))
        type("Maison", in: element("name"))
        type("http://127.0.0.1:9/v1", in: element("url"))
        app.buttons["Enregistrer"].tap()
        XCTAssert(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "n’a pas donné la liste")).firstMatch.waitForExistence(timeout: 20))
        app.alerts.buttons.firstMatch.tap()
        type("llama3:8b", in: element("models"))
        try shoot("address")
        app.buttons["Enregistrer"].tap()
        XCTAssert(button("Maison").waitForExistence(timeout: 20))
        let made = try await other.providers(of: "opencode").added
        XCTAssertEqual(made.map(\.models), [["llama3:8b"]])
        try shoot("providers-address")

        tap(button("Maison"))
        tap(button("Retirer ce fournisseur"))
        tap(app.buttons["Retirer"])
        try await eventually("it is still there") { try await other.providers(of: "opencode").added.isEmpty }
    }

    // MARK: The server and the iPhone

    func testTidying() async throws {
        try launchPaired()
        open("tidying")
        waitFor("Encore libre")
        choose("Archiver", "90 jours")
        XCTAssert(button("Archiver après, 90 jours").waitForExistence(timeout: 5))
        try shoot("tidying")
        open("tidying")
        XCTAssert(button("Archiver après, 90 jours").waitForExistence(timeout: 5), "the server has not kept it")
        choose("Archiver", "30 jours")
        tap(button("Tout exporter"))
        let name = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'suba-'")).firstMatch
        XCTAssert(name.waitForExistence(timeout: 30))
        try await Task.sleep(for: .seconds(1))
        try shoot("export")
    }

    /// Only against `tests.trial`, which pretends: any other trial server would really pull the repository that it runs from.
    func testAnUpdate() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SUBA_PRETENDS_TO_UPDATE"] == nil, "SUBA_PRETENDS_TO_UPDATE is not set")
        try launchPaired()
        open("server")
        tap(button("Mettre à jour"))
        try server.release("velos")  // an update waits for the agents at work, such as the one of `suba fill`
        waitFor("Mettre à jour le serveur ?")
        let yes = app.buttons.matching(NSPredicate(format: "label == 'Mettre à jour'")).allElementsBoundByIndex.last { $0.isHittable }
        try XCTUnwrap(yes).tap()
        XCTAssert(app.staticTexts["Quelques minutes. Tu peux quitter cette page."].waitForExistence(timeout: 10))
        try shoot("server-updating")
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Le serveur revient dans un instant'")).firstMatch.waitForExistence(timeout: 30))
        try shoot("server-restarting")
        let done = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '1a2b3c4d → 5e6f7a8b'")).firstMatch
        XCTAssert(app.staticTexts["Quelques minutes. Tu peux quitter cette page."].waitForNonExistence(timeout: 60))
        reach(done, file: #filePath, line: #line)
        try shoot("server-updated")
    }

    func testTheServer() async throws {
        try launchPaired()
        open("server")
        tap(button("Lancer le diagnostic"))
        XCTAssert(app.descendants(matching: .any)["check"].firstMatch.waitForExistence(timeout: 30))
        try shoot("server-checks")
        for _ in 0..<3 where !button("Mettre à jour").isHittable { app.swipeDown() }
        button("Mettre à jour").tap()
        XCTAssert(app.staticTexts["Mettre à jour le serveur ?"].waitForExistence(timeout: 5))
        try shoot("server-update")
    }

    /// What is hidden leaves the menu of a conversation, and what is pinned comes first there.
    func testTheModels() throws {
        try launchPaired()
        open("models")
        tap(button("Claude"))
        tap(app.buttons["Cacher Opus 5.5"])
        tap(app.buttons["Épingler Opus 5"])
        XCTAssert(app.staticTexts["Cachés"].waitForExistence(timeout: 5) && app.staticTexts["Épinglés"].exists)
        tap(app.buttons["Effort de Opus 5"])
        tap(app.buttons["Maximum"])
        XCTAssert(app.buttons.matching(NSPredicate(format: "label == 'Effort de Opus 5' AND value == 'Maximum'")).firstMatch.waitForExistence(timeout: 5))
        try shoot("models")
        relaunch()
        startConversation()
        element("engine").tap()
        XCTAssert(app.buttons["Opus 5"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Opus 5.5"].exists)
        try shoot("models-menu")
        open("models")
        tap(button("Claude"))
        tap(app.buttons["Afficher Opus 5.5"])
        XCTAssert(app.staticTexts["Cachés"].waitForNonExistence(timeout: 5))
    }

    func testTheApplication() async throws {
        try launchPaired()
        open("application")
        choose("Vitesse de lecture", "× 1,5")
        flip("Photos et vidéos en original")
        tap(button("Langue de la dictée"))
        try await Task.sleep(for: .seconds(1))
        try shoot("application-languages")
        app.navigationBars.buttons.firstMatch.tap()
        try await Task.sleep(for: .seconds(1))
        try shoot("application")
        open("application")
        XCTAssert(button("× 1,5").waitForExistence(timeout: 5))
        XCTAssertEqual(toggle("Photos et vidéos en original").value as? String, "1")
        flip("Photos et vidéos en original")
        choose("Vitesse de lecture", "× 1")
    }

    /// Without a network, a page says it, keeps what it has, and refuses nothing silently.
    func testOffline() async throws {
        let proxy = try await Proxy(to: server.port)
        try launchPaired(port: proxy.port)
        XCTAssert(app.buttons["Nouvelle discussion"].waitForExistence(timeout: 10))
        proxy.close()
        for page in ["usage", "secrets", "memory"] {
            open(page)
            XCTAssert(element("problem").waitForExistence(timeout: 15), page)
            XCTAssert(element("offline").waitForExistence(timeout: 10), page)
            try shoot("offline-\(page)")
        }
        open("")
        tap(button("Assistant"))
        waitFor("Elles viendront avec la connexion.")
        type(" bis", in: element("name"))
        app.buttons["Enregistrer"].tap()
        XCTAssert(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS 'injoignable'")).firstMatch.waitForExistence(timeout: 15))
        try shoot("offline-agent")
        app.alerts.buttons.firstMatch.tap()
        try await proxy.open()
        XCTAssert(element("offline").waitForNonExistence(timeout: 45))
        open("secrets")
        XCTAssert(button("Ajouter un secret").waitForExistence(timeout: 15))
    }

    /// Some MCP servers are not for every engine. The trial server needs one in its `config.yaml`: `backends: [claude]`.
    func testAServerThatIsNotForEveryEngine() async throws {
        try launchPaired()
        let other = try await otherDevice(), name = "Ailleurs \(unique)"
        guard let server = try await other.mcpServers()?.first(where: { $0.backends == ["claude"] }) else { throw XCTSkip("no such MCP server") }
        var changes = AgentChanges()
        (changes.name, changes.backend) = (name, "codex")
        let id = try await other.addAgent(changes).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        open("tools")
        tap(button(server.name))
        let toggle = app.switches.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        reach(toggle, file: #filePath, line: #line)
        XCTAssertFalse(toggle.isEnabled)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssert(toggle.label.contains("Pas avec Codex."), toggle.label)
        XCTAssert(app.switches.matching(NSPredicate(format: "label CONTAINS 'Assistant'")).firstMatch.isEnabled)
        try shoot("tool-engine")
    }

    /// Erased from the server while its page is on the screen.
    func testAToolThatIsGone() async throws {
        try launchPaired()
        let other = try await otherDevice(), number = unique, name = "parti-\(number)"
        guard try await other.skills() != nil else { throw XCTSkip("this server has no choice of skills") }
        let folder = try addSkill(name, "Ne sera bientôt plus là")
        var changes = AgentChanges()
        (changes.name, changes.terminal, changes.skills) = ("Doué \(number)", true, .some([]))
        let id = try await other.addAgent(changes).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        open("tools")
        tap(button(name))
        let toggle = app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Doué \(number)")).firstMatch
        reach(toggle, file: #filePath, line: #line)
        XCTAssertEqual(toggle.value as? String, "0")
        try FileManager.default.removeItem(at: folder)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        let alert = app.alerts.firstMatch
        XCTAssert(alert.waitForExistence(timeout: 10), "nothing says it")
        XCTAssert(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "\(name) n’est plus sur le serveur.")).firstMatch.exists)
        try shoot("tool-gone")
        alert.buttons.firstMatch.tap()
        try await eventually("it looks as if it had it") { toggle.value as? String == "0" && toggle.isEnabled }
    }
}
