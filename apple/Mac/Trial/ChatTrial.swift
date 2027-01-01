#if DEBUG
import AppKit
import SubaCore
import SubaUI
import SwiftUI

/// A conversation with the fake agents of the trial server.
@MainActor
enum ChatTrial {
    static let scenarios: [String: Trial.Scenario] = [
        "write": write, "approve": approve, "limit": limit, "place": place, "commands": commands, "cards": cards, "attach": files, "incognito": incognito, "rewind": goBack, "panel": panel, "dictate": dictate, "click": click, "between": between, "away": away, "undo": undo, "menu": menu, "early": sendTooEarly, "quit": quit, "queue": queue, "recall": recall,
    ]

    private static func open(_ client: Client, _ chat: Router.Chat? = nil, width: CGFloat = 900, isDark: Bool = false) throws -> ChatStage {
        try ChatStage(client, chat ?? .init(id: newID(), agent: client.agents.first?.id), width: width, isDark: isDark)
    }

    private static func ended(_ stage: ChatStage, _ count: Int) -> Bool {
        let rows = stage.controller.model.rows
        return rows.count >= count && rows.first?.message.role == .agent && rows.first?.message.isUnderWay == false && rows.first?.isWriting == false
    }

    /// Return sends, Shift and Return does not, and a message that joins the work is not lost.
    private static func write(_ app: AppModel) async throws {
        let stage = try open(try await Trial.pair(app)), model = stage.controller.model
        try await stage.wait("the field has no cursor") { stage.window.firstResponder === stage.field && stage.field != nil }
        let low = stage.list.contentInsets.bottom
        stage.type("SAY premier")
        stage.pressReturn(.shift)
        stage.type("second")
        try Trial.check("Shift and Return: \(model.draft.text.debugDescription)", model.draft.text == "SAY premier\nsecond")
        try await stage.wait("the field does not grow") { stage.list.contentInsets.bottom > low + 10 }
        stage.pressReturn()
        try Trial.check("not sent: \(model.draft.text.debugDescription)", model.draft.text.isEmpty)
        try await stage.wait("no answer") { ended(stage, 2) }
        try Trial.check("the answer is \(model.rows[0].message.text)", model.rows[0].message.text.contains("second"))
        // An accent that is being composed is not sent.
        stage.field?.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let before = model.rows.count
        _ = stage.field?.delegate?.textView?(stage.field!, doCommandBy: #selector(NSResponder.insertNewline))
        try Trial.check("sent in the middle of a composition", model.rows.count == before)
        stage.field?.unmarkText()
        model.draft.text = ""

        stage.settle()
        stage.type("HOLD mac")
        stage.pressReturn()
        try await stage.wait("not at work") { model.working?.message.status == .running }
        stage.shoot("write-working")
        model.stop()
        try await stage.wait("not stopped") { model.rows.first?.message.status == .stopped }
        try stage.checkRows("stopped")
        stage.shoot("write-stopped")
        stage.close()
    }

    /// What is written while the agent works waits under its answer. It comes back to the field, or joins the work.
    private static func queue(_ app: AppModel) async throws {
        let stage = try open(try await Trial.pair(app)), model = stage.controller.model, name = "queue-\(newID().prefix(6))"
        func waiting() -> [MessageRow] { model.rows.reversed().filter(\.canJoin) }
        try Trial.check("not sent", model.send("HOLD \(name)"))
        try await stage.wait("not at work") { model.working?.message.status == .running }
        for text in ["SAY premier", "SAY second"] { try Trial.check("not sent", model.send(text)) }
        try await stage.wait("they do not wait") { waiting().count == 2 }
        stage.settle()
        try stage.checkRows("waiting")
        try await Task.sleep(for: .seconds(1))
        stage.shoot("queue")
        let file = URL.temporaryDirectory.appending(path: "Relevé.txt")
        try Data("12 €".utf8).write(to: file)
        model.attachments.add(chosen: [file])
        try await stage.wait("no file") { model.attachments.isReady && !model.attachments.isEmpty }
        try Trial.check("not sent", model.send("SAY troisième"))
        try await stage.wait("the file did not leave") { waiting().count == 3 && waiting().last?.message.files.first?.complete == true }

        model.draft.text = "déjà là"
        model.edit(waiting()[2])
        try await stage.wait("not taken back") { waiting().count == 2 && !model.errand.isRunning }
        try Trial.check("the field has \(model.draft.text.debugDescription)", model.draft.text.contains("déjà là") && model.draft.text.contains("SAY troisième"))
        try Trial.check("the file did not come back", model.attachments.items.map(\.name) == ["Relevé.txt"] && model.attachments.isReady)
        try Trial.check("not sent again", model.send("SAY troisième, corrigé"))
        model.draft.text = ""
        try await stage.wait("not sent again") { waiting().count == 3 && waiting().last?.message.files.first?.complete == true }

        model.join(waiting()[0])
        try await stage.wait("the first one did not join") { waiting().count == 2 && model.rows.last { $0.message.role == .agent }.map { $0.message.position < waiting()[0].message.position } == true }
        stage.settle()
        try stage.checkRows("joined")
        stage.shoot("queue-joined")
        try Data().write(to: WindowTrial.server.appending(path: "fakes/\(name).released"))
        try await stage.wait("no last answer") { ended(stage, 6) }
        let shown = model.rows.reversed().map(\.message), last = shown.last?.id
        try Trial.check("something still waits", waiting().isEmpty)
        try Trial.check("not in one turn: \(shown.map(\.text))", shown.suffix(3).map(\.turn).prefix(2).allSatisfy { $0 == last })
        stage.close()
    }

    /// The list of commands follows the keys.
    private static func commands(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model
        try await stage.wait("no cursor") { stage.window.firstResponder === stage.field && stage.field != nil }
        stage.type("/")
        try await stage.wait("no command") { model.commands(startingWith: "").count > 1 }
        let names = model.commands(startingWith: "").map(\.name)
        print("  \(names)")
        try await Task.sleep(for: .milliseconds(300))
        stage.settle()
        stage.press("\u{F701}", 125)
        stage.settle()
        stage.press("\t", 48)
        try await stage.wait("Tab does not take the second one: \(model.draft.text)") { model.draft.text == "/\(names[1]) " }
        model.draft.text = ""
        stage.settle()
        stage.type("/new")
        stage.settle()
        let former = stage.router.discussions.last?.id
        stage.pressReturn()
        try await stage.wait("/new does nothing") { stage.router.discussions.last?.id != former }
        stage.close()
    }

    static func show(_ card: String, in stage: ChatStage) async throws {
        let count = stage.controller.model.rows.count
        try Trial.check("not sent", stage.controller.model.send("TOOL show \(card)"))
        try await stage.wait("no card: \(card.prefix(40))") { ended(stage, count + 2) }
    }

    private static func cards(_ app: AppModel) async throws {
        let client = try await Trial.pair(app)
        let cards = [
            #"{"type": "checklist", "title": "Avant de partir", "items": ["Fermer le gaz", "Arroser les plantes du salon et celles du balcon", "Couper l’eau"]}"#,
            #"{"type": "buttons", "options": ["Oui, lance-le", "Pas maintenant", "Demain matin"]}"#,
            #"{"type": "form", "title": "Réserver", "submit": "Réserver", "fields": [{"id": "name", "label": "Nom", "required": true}, {"id": "seats", "label": "Places", "type": "number"}, {"id": "day", "label": "Jour", "type": "date"}, {"id": "room", "label": "Salle", "type": "choice", "options": ["Bleue", "Verte"]}, {"id": "extras", "label": "Options", "type": "choices", "options": ["Café", "Écran"]}, {"id": "note", "label": "Remarque", "type": "long_text"}, {"id": "ok", "label": "Prévenir l’équipe", "type": "toggle"}]}"#,
            #"{"type": "secret", "name": "MAIL_PASSWORD_\#(Int.random(in: 1_000...9_999))", "why": "Pour lire tes messages"}"#,
            #"{"type": "chart", "kind": "bar", "title": "Place par dossier", "x": ["Photos", "Bases", "Films"], "series": [{"name": "Avant", "values": [412, 318, 120]}, {"name": "Après", "values": [412, 46, 90]}]}"#,
        ]
        let first = try open(client), id = first.controller.model.id
        for card in cards {
            do { try await show(card, in: first) } catch { print("  \((error as? Trial.Failure)?.words ?? "")") }
            let row = first.controller.model.rows.first
            print("  \(row?.message.blocks.map(\.type) ?? []) \(row?.message.text.prefix(120) ?? "")")
        }
        first.close()
        for isDark in [false, true] {
            let stage = try open(client, .init(id: id), isDark: isDark)
            try await Task.sleep(for: .milliseconds(500))
            stage.settle()
            try stage.checkRows("cards")
            var page = 0
            while page < 4 {
                stage.shoot("cards-\(isDark ? "dark" : "light")-\(page)")
                page += 1
                let end = stage.list.documentView!.frame.height + stage.list.contentInsets.top - stage.list.height
                guard stage.list.offset < end - 1 else { break }
                stage.move(to: min(stage.list.offset + stage.list.height * 0.8, end))
                stage.settle()
            }
            stage.close()
        }
    }

    /// Once approved, the card folds, and what the agent says since then is under it.
    private static func approve(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model, name = "Coach \(Int.random(in: 1_000...9_999))"
        var right = AgentChanges()
        right.suba = true
        _ = try await client.api.changeAgent(client.agents[0].id, right)
        try Trial.check("not sent", model.send(#"TOOL agents {"action": "create", "name": "\#(name)", "instructions": "Sois bref.\nParle de sport."}"#))
        try await stage.wait("no card") { model.rows.first?.message.blocks.first?.open == true }
        try await Task.sleep(for: .milliseconds(300))
        stage.settle()
        stage.shoot("approve-asked")
        guard let row = model.rows.first, let block = row.message.blocks.first else { throw Trial.Failure(words: "no card") }
        let card = RowID(message: row.id, part: .block(block.id)), whole = stage.list.height(of: card) ?? 0
        _ = try await client.api.answer(block.id, .approved)
        try await stage.wait("no answer") { ended(stage, 2) }
        try await Task.sleep(for: .milliseconds(300))
        stage.settle()
        try stage.checkRows("approved")
        stage.shoot("approve-done")
        guard let above = stage.top(of: card), let words = stage.top(of: RowID(message: row.id, part: .text(0))) else { throw Trial.Failure(words: "no row") }
        try Trial.check("the answer is over the card: \(above) and \(words)", above < words)
        try Trial.check("not folded: \(stage.list.height(of: card) ?? 0) of \(whole)", stage.list.height(of: card) ?? 0 < whole / 2)
        stage.click(card, CGPoint(x: 60, y: 30))
        try await stage.wait("it does not unfold") { stage.list.height(of: card) ?? 0 > whole / 2 }
        try stage.checkRows("unfolded")
        stage.shoot("approve-unfolded")
        stage.close()
    }

    /// The subscription has no room left. Nothing is said to have written the answer.
    private static func limit(_ app: AppModel) async throws {
        guard let folder = ProcessInfo.processInfo.environment["SUBA_TRIAL_FOLDER"] else { return }
        let mode = URL(filePath: folder).appending(path: "fakes/claude.mode")
        try Data("quota".utf8).write(to: mode)
        defer { try? FileManager.default.removeItem(at: mode) }
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model
        try Trial.check("not sent", model.send("SAY bonjour"))
        try await stage.wait("no failure") { model.rows.first?.message.failure == .quota }
        await client.loadBackends()
        try await Task.sleep(for: .milliseconds(300))
        stage.settle()
        try stage.checkRows("limit")
        stage.shoot("limit")
        try Trial.check("answered by \(model.modelName)", !model.modelName.contains("<"))
        stage.close()
    }

    /// The app opens where it was left, but never on a private conversation.
    private static func place(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), stage = try open(client), id = stage.controller.model.id, key = Preferences.lastPlace
        defer { UserDefaults.standard.removeObject(forKey: key) }
        try Trial.check("not sent", stage.controller.model.send("SAY bonjour"))
        try await stage.wait("no answer") { ended(stage, 2) }
        try Trial.check("nothing to keep", stage.router.spot?.hasPrefix("discussions/\(id)/") == true)
        UserDefaults.standard.set(stage.router.spot, forKey: key)
        let again = Router(), other = Router()
        again.comeBack(client)
        try Trial.check("not there: \(again.discussions)", again.discussions.map(\.id) == [id])
        UserDefaults.standard.set("discussions/gone/\(client.agents[0].id)", forKey: key)
        other.comeBack(client)
        try Trial.check("not a new one: \(other.discussions)", other.discussions.count == 1 && other.discussions[0].id != "gone" && other.discussions[0].agent == client.agents[0].id)
        other.discussions = [.init(id: newID(), isIncognito: true)]
        try Trial.check("a trace of a private one", other.spot == nil)
        stage.close()
    }

    /// A file and a picture of the clipboard, and what is dropped, leave with the message.
    private static func files(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model
        let note = Trial.home.appending(path: "Notes de réunion.txt")
        try Data("Bonjour".utf8).write(to: note)
        let picture = Trial.home.appending(path: "Couleur.png")
        let image = NSImage(size: NSSize(width: 400, height: 300), flipped: false) { NSColor.systemTeal.setFill(); $0.fill(); return true }
        try image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])?.write(to: picture)
        try Trial.check("not dropped", model.attachments.add(dropped: [note, picture].compactMap { NSItemProvider(contentsOf: $0) }))
        try await stage.wait("not attached: \(model.attachments.items.map(\.state))") { model.attachments.items.count == 2 && model.attachments.isReady }
        stage.type("SAY reçu")
        stage.pressReturn()
        try await stage.wait("no answer") { ended(stage, 2) }
        try await stage.wait("the files did not leave") { model.rows.last?.message.files.allSatisfy(\.complete) == true && model.rows.last?.message.files.count == 2 }
        print("  \(model.rows.last?.message.files.map { "\($0.name) \($0.kind)" } ?? [])")
        stage.shoot("files")
        stage.close()
    }

    /// What was written there is nowhere once it is left.
    private static func incognito(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), stage = try open(client)
        try await stage.wait("no cursor") { stage.field != nil }
        stage.type("SAY ouistiti")
        let turned = try require(stage.controller.model.turned())
        stage.router.turned = turned
        stage.router.discussions = [.init(id: turned.id, agent: turned.choice.agent, isIncognito: true)]
        try await stage.wait("no private conversation") { stage.controller.model.isIncognito && stage.field?.string == "SAY ouistiti" }
        stage.pressReturn()
        try await stage.wait("no answer") { ended(stage, 2) }
        stage.shoot("incognito")
        try Trial.check("it is in the database", try client.store.search("ouistiti").isEmpty)
        stage.router.discussions = []
        stage.frame()
        try await Trial.eventually("the server still has it") { client.live.rooms[turned.id] == nil }
        stage.close()
    }

    /// Back to a question: what follows is erased, and the question is in the field again.
    private static func goBack(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model
        for (count, words) in ["SAY un", "SAY deux"].enumerated() {
            try Trial.check("not sent", model.send(words))
            try await stage.wait("no answer to \(words)") { ended(stage, 2 * count + 2) }
        }
        let question = model.rows[1]
        guard let rewind = model.rewind(to: question) else { throw Trial.Failure(words: "nothing to erase") }
        model.goBack(rewind)
        try await stage.wait("not erased") { model.rows.count == 2 }
        try Trial.check("not in the field: \(model.draft.text)", model.draft.text == "SAY deux")
        try await stage.wait("not in the view") { stage.field?.string == "SAY deux" }
        try await stage.wait("still erasing") { !model.errand.isRunning }
        try Trial.check("cannot go on elsewhere", model.canBranch(from: model.rows[0]))
        model.branch(from: model.rows[0])
        try await stage.wait("no other conversation: \(model.errand.problem ?? "")") { stage.router.discussions.last?.id != model.id }
        stage.close()
    }

    /// A card and the steps answer to the mouse, in rows that AppKit places.
    private static func click(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model
        try await show(#"{"type": "checklist", "title": "Avant de partir", "items": ["Fermer le gaz", "Arroser"]}"#, in: stage)
        guard let row = model.rows.first, let block = row.message.blocks.first else { throw Trial.Failure(words: "no card") }
        stage.click(RowID(message: row.id, part: .block(block.id)), CGPoint(x: 60, y: 60))
        try await stage.wait("nothing is checked") { model.row(row.id)?.message.blocks.first?.answer == .done([0]) }
        let work = RowID(message: row.id, part: .work), folded = stage.list.height(of: work) ?? 0
        stage.click(work, CGPoint(x: 60, y: 30))
        try await stage.wait("the steps do not unfold") { row.isExpanded && row.steps != nil && stage.list.height(of: work) ?? 0 > folded + 20 }
        try stage.checkRows("unfolded")
        stage.shoot("unfolded")
        stage.close()
    }

    /// What the agent says before its action is there once, at work and afterwards.
    private static func between(_ app: AppModel) async throws {
        UserDefaults.standard.set(true, forKey: Preferences.asides)
        defer { UserDefaults.standard.removeObject(forKey: Preferences.asides) }
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model
        let hold = "between\(Int.random(in: 1_000...9_999))"
        try Trial.check("not sent", model.send("HOLD \(hold)"))
        try await stage.wait("not at work") { model.working?.steps?.contains { $0.kind == .shell } == true }
        try await Task.sleep(for: .milliseconds(300))
        stage.settle()
        stage.shoot("between")
        try Trial.check("not once", model.working?.answer?.isEmpty == true && model.working?.parts.count == 2)
        guard let folder = ProcessInfo.processInfo.environment["SUBA_TRIAL_FOLDER"] else { return }
        try Data().write(to: URL(filePath: folder).appending(path: "fakes/\(hold).released"))
        try await stage.wait("no answer") { ended(stage, 2) }
        try stage.checkRows("answered")
        stage.close()
    }

    /// The answer ends while the app hears nothing: what was said before is there all the same when it is back.
    private static func away(_ app: AppModel) async throws {
        UserDefaults.standard.set(true, forKey: Preferences.asides)
        defer { UserDefaults.standard.removeObject(forKey: Preferences.asides) }
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model, hold = "away\(Int.random(in: 1_000...9_999))"
        try Trial.check("not sent", model.send("HOLD \(hold)"))
        try await stage.wait("not at work") { model.working?.message.status == .running }
        await client.pause()
        guard let folder = ProcessInfo.processInfo.environment["SUBA_TRIAL_FOLDER"] else { return }
        try Data().write(to: URL(filePath: folder).appending(path: "fakes/\(hold).released"))
        try await Task.sleep(for: .seconds(1.5))
        client.resume()
        try await stage.wait("no answer") { ended(stage, 2) }
        try await stage.wait("what was said is lost: \(model.rows[0].steps?.map(\.label) ?? [])") { model.rows[0].hasAsides && model.rows[0].parts.count == 2 }
        try stage.checkRows("back")
        stage.close()
    }

    /// Undoing is about what was typed, never about a text that the app has put there or taken away.
    private static func undo(_ app: AppModel) async throws {
        let stage = try open(try await Trial.pair(app)), model = stage.controller.model
        try await stage.wait("no cursor") { stage.window.firstResponder === stage.field && stage.field != nil }
        stage.type("SAY un message")
        stage.pressReturn()
        try await stage.wait("no answer") { ended(stage, 2) }
        try Trial.check("something is left to undo", stage.field?.undoManager?.canUndo == false)
        stage.field?.undoManager?.undo()
        stage.type("abc")
        try await Task.sleep(for: .milliseconds(100))
        stage.field?.undoManager?.undo()
        stage.frame()
        try Trial.check("not undone: \(model.draft.text)", model.draft.text.isEmpty && stage.field?.string.isEmpty == true)
        stage.close()
    }

    /// Up and down go through what was sent, but first through the lines of what is in the field.
    private static func recall(_ app: AppModel) async throws {
        let stage = try open(try await Trial.pair(app)), model = stage.controller.model, two = "SAY deux\nlignes"
        try await stage.wait("no cursor") { stage.window.firstResponder === stage.field && stage.field != nil }
        for (number, text) in ["SAY un", two].enumerated() {
            try Trial.check("not sent", model.send(text))
            try await stage.wait("no answer") { ended(stage, 2 * number + 2) }
        }
        func press(isUp: Bool = true, _ wanted: String, _ what: String) async throws {
            stage.press(isUp ? "\u{F700}" : "\u{F701}", isUp ? 126 : 125)
            stage.settle()
            try await stage.wait("\(what): \(model.draft.text)") { model.draft.text == wanted && stage.field?.string == wanted }
        }
        try await press(two, "not the last one")
        try await press(two, "the cursor did not go to the first line")
        try await press("SAY un", "not the one before")
        try await press("SAY un", "nothing is before")
        try await press(isUp: false, two, "not back to the last one")
        try await press(isUp: false, "", "not empty again")
        stage.type("un brouillon")
        try await press("un brouillon", "the draft is lost")
        model.draft.text = ""
        stage.close()
    }

    /// A right click on a text, which can be selected since the mouse went over it, is for the message.
    private static func menu(_ app: AppModel) async throws {
        let stage = try open(try await Trial.pair(app)), model = stage.controller.model, list = stage.list
        try Trial.check("not sent", model.send("SAY une phrase assez longue"))
        try await stage.wait("no answer") { ended(stage, 2) }
        for id in list.ids where id.isText || id.part == .bubble {
            list.onHover(id)
            stage.settle()
            guard let cell = list.cell(of: id), cell.selects else { throw Trial.Failure(words: "not selectable") }
            let inside = CGPoint(x: (cell.bounds.width + list.column) / 2 - (id.isText ? list.column - 60 : 50), y: cell.bounds.height / 2)
            for kind in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
                // As if it came from the mouse, but nobody gets it: a menu would wait for the user.
                NSEvent.mouseEvent(
                    with: kind, location: cell.convert(inside, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: stage.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map { NSApp.postEvent($0, atStart: true) }
                guard let event = NSApp.nextEvent(matching: .init(type: kind), until: .now, inMode: .default, dequeue: true) else { throw Trial.Failure(words: "no event") }
                let hit = cell.hitTest(cell.convert(inside, to: cell.superview))
                if kind == .leftMouseDown {
                    try Trial.check("the text cannot be clicked", hit !== cell && hit != nil)
                } else {
                    let names = hit?.menu(for: event)?.items.map(\.title) ?? []
                    try Trial.check("\(id.part): \(names)", names.contains("Continuer dans une nouvelle discussion"))
                }
            }
        }
        stage.close()
    }

    /// Return in the middle of a dictation ends it, and sends nothing: the last words are not there yet.
    private static func sendTooEarly(_ app: AppModel) async throws {
        UserDefaults.standard.register(defaults: ["hear": "SAY un deux trois quatre cinq six sept huit neuf dix"])
        let stage = try open(try await Trial.pair(app)), model = stage.controller.model
        try await stage.wait("no field") { stage.field != nil }
        model.voice.perform(.dictate, field: Bindable(model.draft).text)
        try await stage.wait("nothing heard") { model.draft.text.split(separator: " ").count >= 4 }
        stage.pressReturn()
        try await stage.wait("it does not stop") { !model.voice.isDictating }
        try Trial.check("sent too early", model.rows.isEmpty)
        let words = model.draft.text
        stage.pressReturn()
        try await stage.wait("not sent") { model.rows.last?.message.text == words }
        stage.close()
    }

    /// Nothing of a private conversation outlives the app, not even what had not been sent.
    private static func quit(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), id = newID(), stage = try open(client, .init(id: id, agent: client.agents.first?.id, isIncognito: true))
        try await stage.wait("no private conversation") { client.live.rooms[id] != nil }
        let note = Trial.home.appending(path: "privé.txt")
        try Data("ouistiti".utf8).write(to: note)
        stage.controller.model.attachments.add(chosen: [note])
        try await stage.wait("not attached") { stage.controller.model.attachments.isReady && !stage.controller.model.attachments.isEmpty }
        let folder = URL.temporaryDirectory.appending(path: "Incognito")
        func left() -> [String] { (FileManager.default.enumerator(atPath: folder.path(percentEncoded: false))?.allObjects as? [String] ?? []).filter { $0.contains("priv") } }
        try Trial.check("the file is not where it was thought to be", !left().isEmpty)
        await client.closeEveryIncognito()
        try Trial.check("still there: \(left())", left().isEmpty)
        try await Trial.eventually("the server still has it") { client.live.rooms[id] == nil }
        stage.close()
    }

    /// Without a microphone: the words are given.
    private static func dictate(_ app: AppModel) async throws {
        UserDefaults.standard.register(defaults: ["hear": "bonjour tout le monde"])
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model
        model.draft.text = "Il dit"
        model.voice.perform(.dictate, field: Bindable(model.draft).text)
        try await stage.wait("not written: \(model.draft.text)") { model.draft.text.lowercased().contains("tout le monde") }
        try Trial.check("it is not over what was there", model.draft.text.hasPrefix("Il dit"))
        model.voice.perform(.dictate, field: Bindable(model.draft).text)
        try await stage.wait("it does not stop") { !model.voice.isDictating }
        try await stage.wait("not in the view: \(stage.field?.string ?? "")") { stage.field?.string == model.draft.text }
        stage.close()
    }

    /// What is beside the conversation, and the field alone.
    private static func panel(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), stage = try open(client), model = stage.controller.model
        try Trial.check("not sent", model.send("SAY une phrase à retrouver"))
        try await stage.wait("no answer") { ended(stage, 2) }
        await client.loadBackends()
        let width = stage.list.frame.width
        model.isDetailed = true
        try await stage.wait("no panel") { stage.list.frame.width < width - 200 }
        try stage.checkRows("beside the panel")
        model.isDetailed = false
        try await stage.wait("the panel stays") { stage.list.frame.width == width }
        for isDark in [false, true] {
            let name = isDark ? "dark" : "light"
            func shoot(_ view: some View, _ what: String, _ size: CGSize) async {
                await Trial.shoot(view.environment(client).environment(stage.router).environment(app), "\(what)-\(name)", size, isDark: isDark)
            }
            await shoot(ChatPanel(model: model), "panel", CGSize(width: 300, height: 620))
            model.draft.text = "Une première ligne\net une seconde, plus longue, qui dépasse la largeur du champ pour aller à la ligne toute seule, comme il se doit."
            await shoot(Composer(model: model).background(Palette.background), "composer", CGSize(width: 700, height: 160))
            model.draft.text = "/"
            await shoot(Composer(model: model).background(Palette.background), "commands", CGSize(width: 700, height: 340))
            model.draft.text = ""
            await shoot(SelectionSheet(text: model.rows[0].words) { _ in }, "selection", CGSize(width: 460, height: 300))
        }
        model.isSearching = true
        await Trial.shoot(ChatPanel(model: model).environment(client).environment(stage.router), "search", CGSize(width: 300, height: 400))
        stage.close()
    }

    private static func require<T>(_ value: T?) throws -> T { guard let value else { throw Trial.Failure(words: "nothing") }; return value }
}
#endif
