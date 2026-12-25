import Foundation
import Testing
@testable import SubaCore

@Suite struct BlocksTests {
    /// Tuesday 22 December 2026, 14:35 in Paris.
    private static let words: DateWords = {
        var calendar = Calendar(identifier: .gregorian)
        (calendar.timeZone, calendar.locale) = (TimeZone(identifier: "Europe/Paris")!, Locale(identifier: "fr_FR"))
        return DateWords(now: Date(timeIntervalSince1970: 1_797_946_500), calendar: calendar)
    }()

    private func moment(_ text: String) throws -> Moment { try #require(Moment(text, timeZone: Self.words.calendar.timeZone)) }

    private func block(_ type: String, _ data: String, state: String = "{}") throws -> Block {
        try Wire.decode(from: Data("""
            {"id": "b", "type": "\(type)", "data": \(data), "state": \(state), "open": true, "text": ""}
            """.utf8))
    }

    /// No-break spaces are only a matter of display.
    private func plain(_ text: String) -> String { text.replacing(/[\u{A0}\u{202F}]/, with: " ") }

    // MARK: Dates

    @Test func datesOfAnAgent() throws {
        #expect(try moment("2026-12-23") == Moment(Date(timeIntervalSince1970: 1_797_980_400), hasTime: false))
        #expect(try moment("2026-12-23T18:00").date.timeIntervalSince1970 == 1_798_045_200)
        for same in ["2026-12-23 18:00", "2026-12-23T18:00:00.000", "2026-12-23T17:00:00Z", "2026-12-23T12:00:00-05:00", "2026-12-23T18:00+0100"] {
            #expect(try moment(same) == moment("2026-12-23T18:00"), "\(same)")
        }
        for wrong in ["", "demain", "2026-13-01", "2026-02-30", "2026-12-23T25:00", "18:00", "2026-12-23T18"] { #expect(Moment(wrong) == nil, "\(wrong)") }
        let zone = Self.words.calendar.timeZone, date = try moment("2026-12-23T08:05").date
        #expect(Moment.day(date, timeZone: zone) == "2026-12-23" && Moment.time(date, timeZone: zone) == "08:05")
        #expect(Moment(time: "08:05", now: date, timeZone: zone)?.date == date && Moment(time: "8 h") == nil)
        #expect(Moment("2026-12-23T08:05")?.text == "2026-12-23T08:05" && Moment("2026-12-23")?.text == "2026-12-23")
    }

    @Test func datesInWords() throws {
        let words = Self.words
        #expect(plain(words.at(try moment("2026-12-23T18:00"))) == "demain à 18 h")
        #expect(plain(words.at(try moment("2026-12-22T08:05"))) == "aujourd'hui à 8 h 05")
        #expect(words.at(try moment("2026-12-25")) == "vendredi 25 décembre")
        #expect(words.at(try moment("2027-01-04")) == "lundi 4 janvier 2027")
        func between(_ start: String, _ end: String) throws -> String { try plain(words.between(moment(start), moment(end))) }
        #expect(try between("2026-12-23T18:00", "2026-12-23T19:30") == "demain, de 18 h à 19 h 30")
        #expect(try between("2026-12-23T22:00", "2026-12-24T02:00") == "du mercredi 23 décembre à 22 h au jeudi 24 décembre à 2 h")
        #expect(try between("2026-12-22", "2026-12-29") == "du 22 au 29 décembre")
        #expect(try between("2026-12-28", "2027-01-03") == "du 28 décembre au 3 janvier 2027")
        #expect(try between("2026-12-01", "2026-12-11") == "du 1er au 11 décembre" && words.at(moment("2027-01-01")) == "vendredi 1er janvier 2027")
        #expect(try words.days(moment("2026-12-22T00:00"), moment("2026-12-30T00:00")) == "du 22 au 29 décembre")
        #expect(try words.days(moment("2026-12-23T00:00"), moment("2026-12-23T23:59:59")) == "demain")
    }

    // MARK: The iPhone

    private func phone(_ action: String, title: String = "", notes: String = "", list: String = "", start: String = "",
                       end: String = "", place: String = "") throws -> Block.PhoneRequest {
        let data: JSON = ["action": .string(action), "title": .string(title), "notes": .string(notes), "list": .string(list),
                          "start": .string(start), "end": .string(end), "place": .string(place)]
        return try Wire.decode(from: Wire.encode(data))
    }

    /// `Moment` reads the times of a request in the zone of the iPhone: these tests take that one.
    private var here: DateWords {
        var words = Self.words
        words.calendar.timeZone = .current
        return words
    }

    @Test func aCardSaysAllThatWillBeDone() throws {
        func details(_ request: Block.PhoneRequest) -> [String] { request.details(here).map(plain) }
        #expect(try details(phone("add_reminder", title: "Séance jambes", start: "2026-12-23T18:00"))
            == ["Rappel, demain à 18 h", "Dans ta liste par défaut"])
        #expect(try details(phone("add_reminder", title: "Pain", notes: "Complet", list: "Courses"))
            == ["Rappel sans date", "Dans la liste « Courses »", "Complet"])
        #expect(try details(phone("add_event", title: "Dentiste", list: "Perso", start: "2026-12-23T18:00", place: "12 rue X"))
            == ["Événement, demain, de 18 h à 19 h", "Dans le calendrier « Perso »", "Lieu : 12 rue X"])
        #expect(try details(phone("add_event", title: "Congés", start: "2026-12-24", end: "2026-12-31"))[0] == "Événement, du 24 au 31 décembre")
        #expect(try details(phone("add_event", title: "x", start: "mardi soir"))[0] == "Événement, « mardi soir »")
        #expect(try phone("add_event", start: "2026-12-23T18:00", end: "2026-12-23T17:00").ends == Moment("2026-12-23T19:00"))
        #expect(try phone("add_event", start: "2026-12-23").ends == Moment("2026-12-23") && phone("add_reminder", start: "2026-12-23").ends == nil)
        #expect(try phone("add_reminder").heading == "Sans titre" && phone("location", title: "x").heading == "Ta position")
    }

    @Test func aReminderThatRepeats() throws {
        for rule in ["FREQ=DAILY", "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH", "FREQ=YEARLY;UNTIL=20270131"] { #expect(Repetition(rule)?.rule == rule) }
        for rule in ["", "none", "FREQ=HOURLY", "FREQ=DAILY;COUNT=3", "FREQ=WEEKLY;BYDAY=2MO", "FREQ=DAILY;INTERVAL=0", "FREQ=DAILY;UNTIL=2027"] {
            #expect(Repetition(rule) == nil, "\(rule)")
        }
        func words(_ rule: String) -> String? { Repetition(rule)?.words(here) }
        #expect(words("FREQ=DAILY") == "tous les jours" && words("FREQ=MONTHLY;INTERVAL=3") == "tous les 3 mois")
        #expect(words("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH;UNTIL=20261231") == "toutes les 2 semaines, lundi et jeudi, jusqu'au 31 décembre")
        func details(_ action: Block.PhoneRequest.Action, start: String = "", _ rule: String? = nil, newTitle: String? = nil) -> [String] {
            Block.PhoneRequest(action: action, title: "Pilule", notes: "", list: "", start: start, end: "", place: "", repeat: rule, id: "r", newTitle: newTitle)
                .details(here).map(plain)
        }
        #expect(details(.addReminder, start: "2026-12-23T20:00", "FREQ=DAILY") == ["Rappel, demain à 20 h", "Tous les jours", "Dans ta liste par défaut"])
        #expect(details(.addReminder, start: "2026-12-23T20:00", "FREQ=HOURLY")[1] == "« FREQ=HOURLY »")
        #expect(details(.changeReminder, "none", newTitle: "Vitamine") == ["Nouveau titre : Vitamine", "Ne se répète plus"])
        #expect(details(.deleteReminder, start: "2026-12-23") == ["Dans l'app Rappels"])
    }

    @Test func whatTheIPhoneDid() throws {
        let week = try phone("list_events", start: "2026-12-22", end: "2026-12-29")
        #expect(week.isReading && week.reading(.result(["events": []]), isOpen: false, here) == "A lu ton calendrier, du 22 au 29 décembre")
        #expect(week.reading(nil, isOpen: true, here) == "Lit ton calendrier, du 22 au 29 décembre")
        #expect(try phone("list_reminders", list: "Courses").reading(.notAllowed, isOpen: false, here) == "N'a pas pu lire tes rappels «\u{A0}Courses\u{A0}»")
        #expect(try phone("list_events", start: "2026-12-22T14:00").reading(.result([:]), isOpen: false, here)
            == "A lu ton calendrier, à partir du 22 décembre")
        #expect(try phone("list_events").reading(.result(["from": "2026-12-22", "to": "2026-12-29"]), isOpen: false, here)
            == "A lu ton calendrier, du 22 au 29 décembre")
        #expect(try phone("list_reminders", end: "2027-01-01").reading(nil, isOpen: true, here) == "Lit tes rappels, jusqu'au 1er janvier 2027")
        let reminder = try phone("add_reminder", title: "x")
        #expect(!reminder.isReading && reminder.outcome(.result([:])) == "Ajouté dans Rappels.")
        #expect(plain(reminder.outcome(.result(["list": "Sport"]))) == "Ajouté dans Rappels, liste « Sport ».")
        #expect(reminder.outcome(.refused) == "Pas de rappel." && reminder.outcome(nil) == "Sans réponse")
        #expect(reminder.outcome(.error("boom")) == "L'iPhone n'a pas pu le faire.")
        #expect(reminder.outcome(.notAllowed) == "iOS n'autorise pas Suba à utiliser Rappels.")
        // As the server gives it back.
        let refused = try block("phone", "{}", state: String(decoding: Wire.encode(BlockAnswer.notAllowed.state), as: UTF8.self))
        #expect(refused.answer == .notAllowed)
    }

    // MARK: Approvals

    private func approval(_ data: String) throws -> Block.Approval {
        var whole = try JSONSerialization.jsonObject(with: Data("{\(data)}".utf8)) as! [String: Any]
        whole.merge(["name": "", "agent": NSNull(), "changes": [], "conversations": [], "deletes": false, "why": ""]) { given, _ in given }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: whole), as: UTF8.self)
        guard case .approval(let approval) = try block("approval", json).content else { throw CocoaError(.coderInvalidValue) }
        return approval
    }

    /// « label: -removed +added »
    private func lines(_ approval: Block.Approval) -> [String] {
        approval.lines.map { ([$0.label + ":"] + $0.removed.map { "-" + $0 } + $0.added.map { "+" + $0 }).joined(separator: " ") }
    }

    @Test func whatWouldBecomeOfAnAgent() throws {
        let made = try approval(#"""
            "action": "create_agent", "name": "Coach", "changes": [{"field": "backend", "before": null, "after": "claude"},
            {"field": "instructions", "before": null, "after": "Bref.\nCompte."}, {"field": "model", "before": null, "after": "claude-opus-5-5"},
            {"field": "symbol", "before": null, "after": "dumbbell"}, {"field": "color", "before": null, "after": "#0f766e"},
            {"field": "mcp_servers", "before": null, "after": "all"}, {"field": "rights", "before": null, "after": ["web", "memory_write", "fly"]}]
            """#)
        #expect(made.heading("") == "Créer l’agent Coach" && made.verb == "Créer" && made.avatar == .init(symbol: "dumbbell", color: "#0f766e"))
        #expect(lines(made) == ["Moteur: +Claude", "Consignes: +Bref.\nCompte.", "Modèle: +Opus 5.5", "Serveurs MCP: +Tous",
                                "Droits: +Web +Écrire dans la mémoire générale +fly"])
        #expect(made.lines.map(\.isText) == [false, true, false, false, false])

        let changed = try approval(#"""
            "action": "change_agent", "name": "Coach", "changes": [{"field": "model", "before": "opus", "after": null},
            {"field": "folder", "before": null, "after": "~/projets"}, {"field": "position", "before": 2, "after": 0},
            {"field": "mcp_servers", "before": "all", "after": []}, {"field": "secrets", "before": ["A", "B"], "after": ["B", "C"]},
            {"field": "rights", "before": ["web"], "after": ["terminal"]}, {"field": "new_thing", "before": true, "after": false}]
            """#)
        #expect(changed.heading("") == "Modifier l’agent Coach" && changed.verb == "Modifier" && changed.avatar == nil)
        #expect(lines(changed) == ["Modèle: -opus +Par défaut", "Dossier: -Aucun +~/projets", "Place dans la liste: -3 +1", "Serveurs MCP: -Tous +Aucun",
                                   "Secrets: -A +C", "Droits: -Web +Terminal et fichiers", "new_thing: -Oui +Non"])
        let gone = try approval(#""action": "delete_agent", "name": "Coach", "deletes": true, "changes": [{"field": "heir", "before": null, "after": "Assistant"}]"#)
        #expect(gone.heading("") == "Supprimer l’agent Coach" && gone.verb == "Supprimer" && gone.lines.isEmpty)
        #expect(gone.consequence.hasSuffix("passent à Assistant."))
    }

    @Test func whatElseAnAgentMayAsk() throws {
        let some = #"{"id": "a", "title": "Vélos", "agent": "x", "messages": 12, "active_at": 1797946500}, {"id": "b", "title": "Vacances", "agent": "x", "messages": 1, "active_at": 1797946500}"#
        let two = try approval(#""action": "delete_conversations", "deletes": true, "conversations": [\#(some)], "why": "Vides""#)
        #expect(two.heading("") == "Supprimer 2 discussions" && two.verb == "Supprimer" && two.conversations.map(\.words) == ["Vélos", "Vacances"])
        #expect(two.conversations[0].size.hasPrefix("12 messages, ") && two.conversations[1].size.hasPrefix("1 message, ") && two.why == "Vides")
        let sent = try approval(#""action": "write", "name": "Vélos", "changes": [{"field": "to", "before": null, "after": "Coach"}, {"field": "text", "before": null, "after": "Salut\nToi"}]"#)
        #expect(plain(sent.heading("")) == "Écrire dans « Vélos »" && lines(sent) == ["Pour: +Coach", "Message: +Salut\nToi"] && sent.verb == "Envoyer")
        func fact(_ before: String, _ after: String, deletes: Bool = false) throws -> Block.Approval {
            try approval(#""action": "change_memory", "name": "USER.md", "deletes": \#(deletes), "changes": [{"field": "fact", "before": \#(before), "after": \#(after)}]"#)
        }
        #expect(try fact("null", #""Un chat""#).heading("") == "Ajouter un fait à la mémoire" && fact("null", #""Un chat""#).verb == "Ajouter")
        #expect(try fact(#""Un chat""#, "null", deletes: true).heading("") == "Retirer un fait de la mémoire")
        #expect(try lines(fact(#""Un chat""#, #""Deux chats""#)) == [": -Un chat +Deux chats"])
        #expect(try plain(fact("null", #""x""#).consequence) == "Mémoire générale, « Toi »")
        let settings = try approval(#""action": "change_settings", "changes": [{"field": "archive_after_days", "before": 30, "after": null}]"#)
        #expect(lines(settings) == ["Archiver sans activité: -Après 30 jours +Jamais"])
        let server = try approval(#"""
            "action": "add_mcp_server", "name": "notes", "changes": [{"field": "command", "before": null, "after": "uvx notes-mcp --at 'my notes'"},
            {"field": "env", "before": null, "after": "TOKEN=${MAIL}\nMODE=a"}, {"field": "backends", "before": null, "after": ["claude", "agy"]},
            {"field": "agents", "before": null, "after": ["Assistant"]}]
            """#)
        #expect(server.heading("") == "Ajouter le serveur MCP notes" && server.verb == "Ajouter" && server.consequence.contains("tous tes droits"))
        #expect(lines(server) == ["Commande: +uvx notes-mcp --at 'my notes'", "Variables: +TOKEN=${MAIL}\nMODE=a", "Moteurs: +Claude +Antigravity", "Agents: +Assistant"])
        // A newer server: its own words, and all that it says.
        let later = try approval(#""action": "sing", "changes": [{"field": "song", "before": null, "after": "La mer"}]"#)
        #expect(later.heading("Sing a song\nsong:") == "Sing a song" && lines(later) == ["song: +La mer"] && later.verb == "Autoriser")
    }

    @Test func howAnApprovalEnds() throws {
        let change = try approval(#""action": "update""#), deletion = try approval(#""action": "delete_secret", "name": "A", "deletes": true"#)
        #expect(change.outcome(["approved": true, "done": true]) == ("Fait.", false) && deletion.outcome(["approved": true, "done": true]) == ("Supprimé.", false))
        #expect(change.outcome(["approved": true]) == ("En cours…", false) && change.outcome(["refused": true]) == ("Tu as refusé.", false))
        #expect(change.outcome([:]) == ("Sans réponse : rien n’a été fait.", false))
        #expect(change.outcome(["approved": true, "problem": "changed"]) == ("Rien n’a été fait : ça a changé entre-temps.", true))
        #expect(change.outcome(["approved": true, "problem": "failed"]) == ("Ça n’a pas marché.", true))
    }

    // MARK: Forms

    private func form(_ fields: String) throws -> Block.Form {
        guard case .form(let form) = try block("form", #"{"title": "", "submit": "", "fields": [\#(fields)]}"#).content else {
            throw CocoaError(.coderInvalidValue)
        }
        return form
    }

    private func field(_ id: String, _ type: String, options: String = "[]", required: Bool = false, value: String = "null") -> String {
        #"{"id": "\#(id)", "label": "L", "type": "\#(type)", "options": \#(options), "required": \#(required), "value": \#(value)}"#
    }

    @Test func aFormBeginsWithItsValues() throws {
        let form = try form([
            field("text", "text", value: #""Alex""#), field("number", "number", value: "2.5"), field("date", "date", value: #""2026-12-24T10:00""#),
            field("time", "time", value: #""18:30:00""#), field("choice", "choice", options: #"["S", "M"]"#, value: #""M""#),
            field("choices", "choices", options: #"["a", "b", "c"]"#, value: #"["c", "x", "a"]"#), field("toggle", "toggle", value: "true"),
            field("wrong", "choice", options: #"["S"]"#, value: #""XL""#), field("later", "date", value: #""bientôt""#), field("off", "toggle"),
        ].joined(separator: ","))
        let draft = FormDraft(form, locale: Locale(identifier: "fr_FR"))
        #expect(form.fields.map { draft[$0] } == ["Alex", "2,5", "2026-12-24", "18:30", "M", ["a", "c"], true, nil, nil, false])
        #expect(draft.answer == .values([
            "text": "Alex", "number": .number(2.5), "date": "2026-12-24", "time": "18:30", "choice": "M", "choices": ["a", "c"], "toggle": true,
            "off": false,
        ]))
    }

    @Test func whatIsRequiredAndWhatIsWrong() throws {
        let kinds = ["text", "long_text", "number", "date", "time", "choice", "choices", "toggle"]
        let form = try form(kinds.map { field($0, $0, options: $0.hasPrefix("choice") ? #"["S"]"# : "[]", required: true) }.joined(separator: ","))
        var draft = FormDraft(form)
        #expect(form.fields.map { draft.problem(of: $0) } == Array(repeating: .missing, count: 7) + [nil] && draft.answer == nil)
        draft[form.fields[0]] = "  \n"
        #expect(draft.problem(of: form.fields[0]) == .missing)
        draft[form.fields[0]] = " Alex "
        draft[form.fields[2]] = "trois"
        #expect(draft.problem(of: form.fields[0]) == nil && draft.problem(of: form.fields[2]) == .notANumber)
        for (field, value) in zip(form.fields[1...], ["a\nb", "3", "2026-12-24", "18:30", "S", ["S"], false] as [JSON]) { draft[field] = value }
        #expect(draft.answer == .values(["text": "Alex", "long_text": "a\nb", "number": 3, "date": "2026-12-24", "time": "18:30",
                                         "choice": "S", "choices": ["S"], "toggle": false]))
        let optional = try self.form([field("a", "number"), field("b", "text")].joined(separator: ","))
        #expect(FormDraft(optional).answer == .values([:]))
    }

    @Test func numbersAsTheyAreTyped() {
        for (text, number) in ["3": 3, "1 250,5": 1250.5, "1250.5": 1250.5, "-4": -4, "−4": -4, ",5": 0.5, "1\u{202F}000": 1000] {
            #expect(FormDraft.number(text) == number, "\(text)")
        }
        for text in ["nan", "inf", "0x10", "1e3", "1,2,3", "-", "3 kg", "."] { #expect(FormDraft.number(text) == nil, "\(text)") }
    }

    @Test func answersInWords() throws {
        let form = try form([field("a", "toggle"), field("b", "number"), field("c", "date"), field("d", "time"), field("e", "choices", options: #"["x"]"#),
                             field("f", "text")].joined(separator: ","))
        let shown = zip(form.fields, [true, .number(1250.5), "2027-01-04", "18:30", ["x", "y"], nil] as [JSON?]).map { plain($0.words($1, here)) }
        #expect(shown == ["Oui", "1 250,5", "lundi 4 janvier 2027", "18 h 30", "x, y", "–"])
    }

    // MARK: Checklists

    @Test func theLastStateOfAChecklistWins() throws {
        let start = try block("checklist", #"{"title": "", "items": ["a", "b", "c"]}"#, state: #"{"done": [0]}"#)
        func after(_ done: [Int]) -> Block { start.answered(.done(done)) }
        var draft = ChecklistDraft(start)
        #expect(draft.toggle(1) == .done([0, 1]) && draft.toggle(2) == .done([0, 1, 2]))
        draft.receive(after([0, 1]))  // late
        #expect(draft.done == [0, 1, 2] && draft.toggle(0) == .done([1, 2]))
        draft.receive(after([1, 2]))
        #expect(draft.done == [1, 2])
        draft.receive(after([]))  // unchecked from another device
        #expect(draft.done.isEmpty && draft.toggle(1) == .done([1]) && draft.toggle(1) == .done([]))
        draft.receive(after([1]))
        #expect(draft.done.isEmpty)
        draft.receive(after([]))
        #expect(draft.done.isEmpty)
    }

    // MARK: Pictures

    @Test func linesOfAnAlbum() {
        #expect((0...10).map(Album.lines) == [[], [1], [2], [3], [2, 2], [2, 3], [3, 3], [2, 2, 3], [2, 3, 3], [3, 3, 3], [3, 3, 3]])
    }

    @Test func picturesInARowGoTogether() throws {
        func message(_ id: String, at seconds: Double, _ role: Message.Role = .agent, kind: File.Kind = .image, text: String = "") -> Message {
            var message = Message(id: id, position: 0, role: role, text: text)
            message.createdAt = Date(timeIntervalSince1970: seconds)
            message.files = [File(id: id, kind: kind, name: "", mime: "", size: 0, info: .init(), complete: true, createdAt: .now)]
            return message
        }
        let groups = Album.groups([
            message("a", at: 0), message("b", at: 2), message("c", at: 3, .user), message("d", at: 4, .user, text: "Et ça ?"), message("e", at: 5, .user),
            message("f", at: 6, kind: .document), message("g", at: 7), message("h", at: 8), message("i", at: 900),
        ])
        #expect(groups.map { $0.map(\.id).joined() } == ["ab", "c", "d", "e", "f", "gh", "i"])
    }

    // MARK: Charts

    private func chart(_ kind: Block.Chart.Kind, _ x: [String], _ series: [[Double?]], unit: String = "") -> ChartPlot {
        ChartPlot(.init(kind: kind, title: "", unit: unit, x: x, series: series.enumerated().map { .init(name: "s\($0)", values: $1) }), Self.words)
    }

    @Test func aGapCutsALine() {
        let plot = chart(.line, ["a", "b", "b", "d", "e"], [[nil, 1, 2, nil, 3], []])
        #expect(plot.series[0].runs.map { $0.map(\.index) } == [[1, 2], [4]] && plot.series[1].runs.isEmpty)
        #expect(plot.names == ["a", "b", "b", "d", "e"] && plot.places == [0, 1, 2, 3, 4] && plot.nearest(2.4) == 2 && plot.nearest(9) == 4)
        #expect(plot.named(most: 5) == [0, 1, 2, 3, 4] && plot.named(most: 2) == [0, 3] && plot.named(most: 0) == [0])
    }

    @Test func datesHaveTheirPlace() {
        let days = chart(.line, ["2026-12-25", "2026-12-22", "2026-12-23"], [[3, 1, 2]])
        #expect(days.isDated && days.series[0].values == [1, 2, 3] && days.ticks == ["22 déc.", "23 déc.", "25 déc."])
        #expect(days.names == ["aujourd'hui", "demain", "vendredi 25 décembre"] && days.places[2] - days.places[1] == 2 * 86_400)
        #expect(chart(.area, ["2026-12-22T08:00", "2026-12-22T09:30"], [[1, 2]]).ticks.map(plain) == ["8 h", "9 h 30"])
        #expect(!chart(.line, ["2026-12-25", "total"], [[1, 2]]).isDated && chart(.bar, ["2026-12-22", "2026-12-29"], [[1, 2]]).places == [0, 1])
    }

    @Test func partsOfAPie() {
        let pie = chart(.pie, ["a", "b", "c"], [[1, nil, 3]])
        #expect(pie.kind == .pie && pie.slices == [.init(name: "a", value: 1, share: 0.25), .init(name: "c", value: 3, share: 0.75)])
        let many = chart(.pie, (0..<12).map(String.init), [(0..<12).map { Double($0 + 1) }])
        #expect(many.slices.count == 8 && many.slices.last?.name == "Autres" && many.slices.last?.value == 15)
        #expect(many.slices.map(\.share).reduce(0, +).isAlmost(1) && many.slices[0].name == "5")
        #expect(chart(.pie, ["a", "b"], [[1, -1]]).kind == .bar && chart(.pie, ["a"], [[1], [2]]).kind == .bar && chart(.pie, ["a"], [[0]]).kind == .bar)
    }

    @Test func valuesInWords() {
        let plot = chart(.bar, ["a"], [[1]], unit: "Go")
        #expect([1234.5, 0, 0.004, -3].map { plain(plot.words($0)) } == ["1 234,5 Go", "0 Go", "0,004 Go", "-3 Go"])
        #expect(plain(plot.brief(12_500)) == "12,5 k Go" && plain(chart(.bar, ["a"], [[1]], unit: "minutes").brief(3)) == "3")
    }
}

extension Double {
    fileprivate func isAlmost(_ other: Double) -> Bool { abs(self - other) < 1e-9 }
}
