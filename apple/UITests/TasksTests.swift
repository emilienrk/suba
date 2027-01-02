import SubaCore
import SubaTesting
import XCTest

final class TasksTests: TrialCase {
    private func card(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'task' AND label CONTAINS %@", name)).firstMatch
    }

    private func open(_ list: String) {
        let button = app.segmentedControls.buttons[list]
        XCTAssert(button.waitForExistence(timeout: 15))
        button.tap()
    }

    private func menu(_ name: String, _ choices: String...) {
        for _ in 0..<4 where !card(name).isHittable { app.swipeUp(velocity: .slow) }
        card(name).press(forDuration: 0.8)
        for choice in choices {
            // Not the tab that has the same name.
            let button = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", choice)).firstMatch
            XCTAssert(button.waitForExistence(timeout: 5), "no \(choice) in the menu")
            button.tap()
        }
    }

    /// Where the answers of a task go, of the three choices of its menu, which is then closed.
    private func chosen(_ name: String) -> [String] {
        menu(name, "Discussions")
        let choices = ["Une par exécution", "Toutes ensemble", "Qui se suivent"].filter {
            let choice = app.collectionViews.buttons[$0].firstMatch
            return choice.waitForExistence(timeout: 5) && choice.images["checkmark"].exists
        }
        try? shoot("tasks-menu")
        while app.collectionViews.buttons["Une par exécution"].exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap() }
        return choices
    }

    /// Made in a conversation, then everything that the screen can do to it.
    func testATask() async throws {
        try launchPaired()
        let other = try await otherDevice(), number = unique, name = "Résumé \(number)", script = "Sauvegardes \(number)"
        var reader = AgentChanges()
        reader.name = "Lecteur \(number)"
        let id = try await other.addAgent(reader).id
        addTeardownBlock { try? await other.deleteAgent(id) }
        func ask(_ tool: String) async throws {
            let conversation = newID()
            _ = try await other.sendIncognito(OutgoingMessage(text: "TOOL task \(tool)"), to: conversation)
        }
        try await ask(#"{"action": "create", "name": "\#(name)", "schedule": "0 8 * * 1-5", "prompt": "SAY Trois sujets"}"#)
        try await ask(#"{"action": "create", "name": "\#(script)", "schedule": "0 */6 * * *", "command": "echo raté >&2; exit 1"}"#)
        relaunch(page: "suba://tasks")
        open("Récurrent")
        XCTAssert(card(name).waitForExistence(timeout: 15) && card(script).waitForExistence(timeout: 15))
        XCTAssert(card(name).label.contains("Du lundi au vendredi à 8 h"), card(name).label)
        XCTAssert(card(script).label.contains("Toutes les 6 h · script"), card(script).label)
        try shoot("tasks-new")

        menu(script, "Lancer maintenant")
        try await eventually("the script has not failed") { card(script).label.contains("A échoué à") }
        menu(name, "Lancer maintenant")
        try await eventually("the task has not run") { card(name).label.contains("sans sonner") }
        let toggle = app.switches[name].firstMatch
        toggle.tap()
        try await eventually("it is not paused") { card(name).label.contains("En pause") }
        try shoot("tasks")
        toggle.tap()
        try await eventually("it is still paused") { card(name).label.contains("Prochaine fois") }

        menu(name, "Sonner")
        try await eventually("it does not ring") { !card(name).label.contains("sans sonner") }

        menu(name, "Changer l’horaire")
        XCTAssert(app.staticTexts["words"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["words"].label, "Du lundi au vendredi à 8 h")
        try shoot("tasks-schedule")
        for day in ["Mercredi", "Jeudi", "Vendredi"] { app.buttons[day].tap() }
        XCTAssertEqual(app.staticTexts["words"].label, "Lundi et mardi à 8 h")
        app.buttons["Enregistrer"].tap()
        try await eventually("its schedule has not changed") { card(name).label.contains("Lundi et mardi à 8 h") }
        menu(name, "Changer l’horaire")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quand'")).firstMatch.tap()
        app.buttons["Autre (cron)"].tap()
        let cron = app.textFields["cron"]
        XCTAssert(cron.waitForExistence(timeout: 5))
        cron.tap()
        cron.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "0 99 * * *")
        app.buttons["Enregistrer"].tap()
        XCTAssert(app.alerts.firstMatch.waitForExistence(timeout: 10))
        try shoot("tasks-refused")
        app.alerts.buttons.firstMatch.tap()
        app.buttons["Annuler"].tap()

        card(name).press(forDuration: 0.8)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Changer d’agent'")).firstMatch.tap()
        XCTAssert(app.buttons["Lecteur \(number)"].firstMatch.waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(1))  // the menu unfolds
        try shoot("tasks-agents")
        XCTAssert(app.buttons["Lecteur \(number)"].firstMatch.isEnabled)
        app.buttons["Lecteur \(number)"].firstMatch.tap()
        try await eventually("its agent has not changed") { card(name).label.contains("Lecteur \(number)") }

        menu(script, "Supprimer")
        let confirm = app.buttons["Supprimer"].firstMatch
        XCTAssert(app.staticTexts["Supprimer « \(script) » ?"].waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssert(card(script).waitForNonExistence(timeout: 10))

        menu(name, "Supprimer")
        app.buttons["Supprimer"].firstMatch.tap()
        XCTAssert(card(name).waitForNonExistence(timeout: 10))
    }

    private var runs: XCUIElementQuery { app.buttons.matching(identifier: "run") }
    private func back() { app.navigationBars.buttons.firstMatch.tap() }

    func testOnDemand() async throws {
        try launchPaired()
        let other = try await otherDevice(), name = "État du trafic sur le trajet du retour \(unique)"
        _ = try await other.sendIncognito(OutgoingMessage(
            text: #"TOOL task {"action": "create", "name": "\#(name)", "schedule": "@ondemand", "prompt": "SAY Voie libre"}"#), to: newID())
        relaunch(page: "suba://tasks")
        open("Récurrent")
        XCTAssert(card(name).waitForExistence(timeout: 15))
        XCTAssert(card(name).label.contains("À la demande") && !card(name).label.contains("En pause"))
        XCTAssertFalse(app.switches[name].exists)
        try shoot("tasks-on-demand")
        app.buttons["Lancer maintenant, \(name)"].tap()
        try await eventually("the task has not run") { card(name).label.contains("Envoyée") }
        card(name).tap()
        try await eventually("the first run is missing") { runs.count == 1 }
        app.buttons["Lancer maintenant"].tap()
        try await eventually("the second run is missing") { runs.count == 2 }
        try shoot("runs-on-demand")
        back()
        menu(name, "Changer l’horaire")
        let when = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quand'")).firstMatch
        XCTAssert(when.waitForExistence(timeout: 5))
        try shoot("schedule-on-demand")
        when.tap()
        app.buttons["Tous les jours"].tap()
        app.buttons["Enregistrer"].tap()
        try await eventually("no next run") { card(name).label.contains("Prochaine fois") && app.switches[name].exists }
        menu(name, "Supprimer")
        app.buttons["Supprimer"].firstMatch.tap()
        XCTAssert(card(name).waitForNonExistence(timeout: 10))
    }

    /// Each run has a conversation of its own, until the task is asked to keep to one.
    func testTheRunsOfATask() async throws {
        try launchPaired()
        let other = try await otherDevice(), name = "Résumé \(unique)"
        _ = try await other.sendIncognito(OutgoingMessage(
            text: #"TOOL task {"action": "create", "name": "\#(name)", "schedule": "0 8 * * 1-5", "prompt": "SAY Trois sujets"}"#), to: newID())
        relaunch(page: "suba://tasks")
        open("Récurrent")
        XCTAssert(card(name).waitForExistence(timeout: 15))
        XCTAssertFalse(card(name).label.contains("Non lu"))
        menu(name, "Lancer maintenant")
        try await eventually("nothing to read") { card(name).label.contains("Non lu") && card(name).label.contains("Envoyée") }
        card(name).tap()
        try await eventually("the first run is not there") { runs.count == 1 && runs.element.label.contains("Trois sujets") }
        XCTAssert(runs.element.label.contains("Aujourd’hui") && runs.element.label.contains("Non lu"), runs.element.label)
        back()
        menu(name, "Lancer maintenant")
        card(name).tap()
        try await eventually("the second run is not there") { runs.count == 2 && runs.firstMatch.label.contains("Trois sujets") }
        try shoot("runs")

        runs.firstMatch.tap()
        waitFor("Trois sujets")
        XCTAssert(field.waitForExistence(timeout: 5))
        back()
        try await eventually("the wrong run was read") { runs.count == 2 && !runs.firstMatch.label.contains("Non lu") && runs.element(boundBy: 1).label.contains("Non lu") }

        // A new conversation is not a run: it shows in « Discussions ». The run is then written in there, and its words follow it.
        runs.firstMatch.tap()
        XCTAssert(field.waitForExistence(timeout: 5))
        write("/new")
        XCTAssert(app.navigationBars["Nouvelle discussion"].waitForExistence(timeout: 5))
        back()
        let chip = app.buttons["Automatiques"].firstMatch
        for _ in 0..<4 where !chip.isHittable { app.scrollViews.firstMatch.swipeLeft() }
        chip.tap()
        XCTAssert(discussion(name).waitForExistence(timeout: 5))
        try shoot("automatic")
        discussion(name).tap()
        try await eventually("its runs are not there") { runs.count == 2 }
        runs.firstMatch.tap()
        XCTAssert(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("brouillon")
        back()
        app.tabBars.buttons["Tâches"].tap()
        try await eventually("the run is open twice") { runs.count == 2 }
        runs.firstMatch.tap()
        try await eventually("its draft was lost") { field.exists && field.value as? String == "brouillon" }
        back()

        // From its own screen, which then goes back to them.
        runs.firstMatch.tap()
        app.buttons["details"].tap()
        let archive = app.buttons["Archiver"]
        for _ in 0..<4 where !(archive.exists && archive.isHittable) { app.swipeUp() }
        archive.tap()
        try await eventually("not archived from its details") { runs.count == 2 && runs.element(boundBy: 1).value as? String == "Archivée" }
        runs.element(boundBy: 1).swipeLeft()
        app.buttons["Désarchiver"].firstMatch.tap()
        try await eventually("still archived") { runs.count == 2 && runs.element(boundBy: 1).value as? String != "Archivée" }

        // Archived, it goes under the other one, and stays.
        runs.firstMatch.swipeLeft()
        app.buttons["Archiver"].firstMatch.tap()
        try await eventually("it is not archived") { runs.count == 2 && runs.element(boundBy: 1).value as? String == "Archivée" }
        XCTAssert(runs.firstMatch.label.contains("Non lu"))
        try shoot("runs-archived")
        back()
        XCTAssert(card(name).waitForExistence(timeout: 5) && card(name).label.contains("Non lu"))

        // All in one conversation, where the card now leads.
        menu(name, "Discussions", "Toutes ensemble")
        try await eventually("they are not together") { chosen(name) == ["Toutes ensemble"] }
        menu(name, "Lancer maintenant")
        try await eventually("it did not run") { !card(name).label.contains("Travaille") && card(name).label.contains("Non lu") }
        card(name).tap()
        XCTAssert(field.waitForExistence(timeout: 10))
        let answers = app.staticTexts.matching(NSPredicate(format: "label == 'Trois sujets'"))
        try await eventually("they are not in one conversation") { answers.count == 2 }
        let wave = app.descendants(matching: .any).matching(identifier: "wave")
        XCTAssertEqual(wave.count, 1)
        XCTAssert(wave.element.label.hasPrefix("Nouveau départ, aujourd’hui à "), wave.element.label)
        let places = [answers.element(boundBy: 0), wave.element, answers.element(boundBy: 1)].map(\.frame)
        XCTAssert(places[0].maxY < places[1].minY && places[1].maxY < places[2].minY, "\(places)")
        try shoot("tasks-together")
        back()
        menu(name, "Discussions", "Qui se suivent")
        try await eventually("they do not follow on") { chosen(name) == ["Qui se suivent"] }
        menu(name, "Supprimer")
        XCTAssert(app.staticTexts["Sa discussion reste."].waitForExistence(timeout: 5))
        app.buttons["Supprimer"].firstMatch.tap()
        XCTAssert(card(name).waitForNonExistence(timeout: 10))
    }

    /// What has a date waits, runs, then stays until the user is done with it.
    func testWhatHasADate() async throws {
        try launchPaired()
        let other = try await otherDevice(), number = unique
        let reminder = "Paul \(number)", stage = "Stage \(number)", later = "Bail \(number)"
        let clock = DateFormatter()
        (clock.locale, clock.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd HH:mm")
        let soon = clock.string(from: .now.addingTimeInterval(100))
        func ask(_ tool: String) async throws { _ = try await other.sendIncognito(OutgoingMessage(text: "TOOL task \(tool)"), to: newID()) }
        try await ask(#"{"action": "create", "name": "\#(later)", "schedule": "2099-01-01 10:00", "text": "Relire le bail"}"#)
        try await ask(#"{"action": "create", "name": "\#(stage)", "schedule": "\#(soon)", "prompt": "SAY Lettre prête"}"#)
        try await ask(#"{"action": "create", "name": "\#(reminder)", "schedule": "\#(soon)", "text": "Appeler Paul pour le bail"}"#)
        relaunch(page: "suba://tasks")
        open("À venir")
        XCTAssert(card(later).waitForExistence(timeout: 15) && card(stage).waitForExistence(timeout: 15) && card(reminder).waitForExistence(timeout: 15))
        XCTAssert(card(reminder).label.contains("rappel"), card(reminder).label)
        XCTAssertLessThan(card(reminder).frame.minY, card(later).frame.minY)
        menu(stage, "Sa propre discussion")
        try shoot("tasks-upcoming")

        let over = app.buttons["over"]
        for _ in 0..<130 where !(over.exists && !card(stage).exists && !card(reminder).exists) { try await Task.sleep(for: .seconds(1)) }
        XCTAssert(over.exists && !card(reminder).exists)
        XCTAssertFalse((app.tabBars.buttons["Tâches"].value as? String ?? "").isEmpty, "no badge")
        try shoot("tasks-over-folded")
        over.tap()
        XCTAssert(card(reminder).waitForExistence(timeout: 5) && card(stage).exists)
        try shoot("tasks-over")

        // In a conversation of its own, named after it. The reminder is a card where it was asked for.
        card(stage).tap()
        waitFor("Lettre prête")
        XCTAssertFalse(app.descendants(matching: .any)["reminder"].exists)
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", stage)).firstMatch.exists)
        try shoot("tasks-own")
        back()
        card(reminder).tap()
        let shown = app.descendants(matching: .any)["reminder"].firstMatch
        XCTAssert(shown.waitForExistence(timeout: 10) && shown.label.contains("Appeler Paul pour le bail"), shown.label)
        try shoot("reminder")
        back()

        // Done, it goes to the history, from where it comes back.
        let history = app.buttons["history"]
        app.buttons["Fait, \(reminder)"].tap()
        XCTAssert(card(reminder).waitForNonExistence(timeout: 10) && history.waitForExistence(timeout: 5))
        for _ in 0..<4 where !history.isHittable { app.swipeUp(velocity: .slow) }
        history.tap()
        XCTAssert(card(reminder).waitForExistence(timeout: 5) && card(reminder).label.contains("Fait à"), card(reminder).label)
        try shoot("tasks-history")
        app.buttons["Annuler, \(reminder)"].tap()
        XCTAssert(app.buttons["Fait, \(reminder)"].waitForExistence(timeout: 10))
        app.buttons["Fait, \(reminder)"].tap()
        XCTAssert(app.buttons["Annuler, \(reminder)"].waitForExistence(timeout: 10))

        // Its agent works on it at once.
        menu(stage, "Fait, et préviens l’agent")
        XCTAssert(app.buttons["Annuler, \(stage)"].waitForExistence(timeout: 10))
        for _ in 0..<4 where !card(stage).isHittable { app.swipeUp(velocity: .slow) }
        card(stage).tap()
        waitFor("Fait : \(stage)")
        try shoot("tasks-told")
        back()
        menu(later, "Supprimer")
        app.buttons["Supprimer"].firstMatch.tap()
        XCTAssert(card(later).waitForNonExistence(timeout: 10))
    }

    /// The server's own can only be paused and started, and has no conversation while all goes well.
    func testTheTaskOfTheServer() async throws {
        try launchPaired()
        relaunch(page: "suba://tasks")
        open("Récurrent")
        let updates = card("Mises à jour des moteurs")
        XCTAssert(updates.waitForExistence(timeout: 15))
        XCTAssert(updates.label.contains("Tous les jours à 4 h · Suba"), updates.label)
        updates.press(forDuration: 0.8)
        XCTAssert(app.buttons["Lancer maintenant"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Supprimer"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        updates.tap()
        XCTAssert(app.staticTexts["Pas encore de discussion"].waitForExistence(timeout: 5))
        try shoot("tasks-without")
    }

    /// A run is not in « Tous »: a dot says that there is one to read.
    func testTheDotOfTheRuns() async throws {
        let name = "Point \(unique)", other = try await otherDevice(), chip = app.buttons["Automatiques"].firstMatch
        try launchPaired()
        _ = try await other.sendIncognito(OutgoingMessage(
            text: #"TOOL task {"action": "create", "name": "\#(name)", "schedule": "0 8 * * 1-5", "prompt": "SAY Trois sujets"}"#), to: newID())
        app.tabBars.buttons["Discussions"].tap()
        XCTAssert(chip.waitForExistence(timeout: 10))
        for _ in 0..<4 where !chip.isHittable { app.scrollViews.firstMatch.swipeLeft() }
        let before = chip.value as? String
        try shoot("runs-no-dot")
        app.tabBars.buttons["Tâches"].tap()
        open("Récurrent")
        XCTAssert(card(name).waitForExistence(timeout: 15))
        menu(name, "Lancer maintenant")
        try await eventually("nothing to read") { card(name).label.contains("Non lu") }
        app.tabBars.buttons["Discussions"].tap()
        try await eventually("no dot") { chip.value as? String == "Non lues" }
        try shoot("runs-dot")
        chip.tap()
        XCTAssert(discussion(name).waitForExistence(timeout: 5))
        try shoot("runs-dot-on")
        discussion(name).tap()
        if runs.firstMatch.waitForExistence(timeout: 3) { runs.firstMatch.tap() }
        waitFor("Trois sujets")
        while !chip.exists { back() }
        try await eventually("the dot stays") { chip.value as? String == before }
        app.tabBars.buttons["Tâches"].tap()
        menu(name, "Supprimer")
        app.buttons["Supprimer"].firstMatch.tap()
    }
}
