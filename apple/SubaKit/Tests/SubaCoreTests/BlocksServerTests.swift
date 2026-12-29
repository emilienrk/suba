import Foundation
import SubaTesting
import Testing
@testable import SubaCore

/// The blocks of the real server, and the answers that these views send.
@Suite struct BlocksServerTests {
    /// A conversation where the fake agent shows what it is told to.
    private struct Talk {
        let api: API
        let conversation = newID()

        func shows(_ tool: String, _ data: JSON) async throws -> (Message, Block) {
            try await rest()
            let text = "TOOL \(tool) \(String(decoding: try Wire.encode(data), as: UTF8.self))", before = try await last()?.1.id
            _ = try await api.sendIncognito(OutgoingMessage(text: text), to: conversation)
            return try await until("\(tool) \(data)") { try await last().flatMap { $0.1.id == before ? nil : $0 } }
        }

        /// None before the first one is sent: the server does not know the conversation yet.
        func messages() async throws -> [Message] {
            struct Answer: Decodable { var messages: [Message] }
            do {
                return try Wire.decode(Answer.self, from: await api.messages(conversation)).messages
            } catch let error as APIError where error.code == .notFound {
                return []
            }
        }

        func last() async throws -> (Message, Block)? {
            try await messages().reversed().lazy.compactMap { one in one.blocks.last.map { (one, $0) } }.first
        }

        /// The agent is done: a message sent before would only join the last one.
        func rest() async throws {
            _ = try await until("the end of the work") {
                try await messages().allSatisfy { ![.waiting, .queued, .running].contains($0.status) } ? true : nil
            }
        }

        private func until<Value>(_ what: String, _ find: () async throws -> Value?) async throws -> Value {
            let end = ContinuousClock.now + .seconds(20)
            while true {
                if let found = try await find() { return found }
                try #require(ContinuousClock.now < end, "\(what)")
                try await Task.sleep(for: .milliseconds(30))
            }
        }

        func answer(_ block: Block, _ answer: BlockAnswer) async throws -> Block {
            let message = try await api.answer(block.id, answer)
            try await rest()
            return try #require(message.blocks.first { $0.id == block.id })
        }
    }

    @Test func fileAndMultilineSecrets() async throws {
        let launched = try await launch()
        let talk = Talk(api: API(try await pair(launched.server), shelf: .none))
        try await talk.api.setSecret("PEM", value: "private line\nsecond line\n", kind: .text)
        let (_, block) = try await talk.shows("show", ["type": "secret", "name": "CONFIG", "kind": "file"])
        guard case .secret(let request) = block.content else { return #expect(Bool(false)) }
        #expect(request.kind == .file)
        let data = Data([0, 1, 255]).base64EncodedString()
        let saved = try await talk.answer(block, .secret(data))
        #expect(saved.state == ["saved": true] && !saved.open)
        let names = try await talk.api.secrets()
        #expect(names.first { $0.name == "CONFIG" }?.kind == .file)
        #expect(names.first { $0.name == "PEM" }?.kind == .text)
        try await talk.api.deleteSecret("CONFIG")
        try await talk.api.deleteSecret("PEM")
    }

    @Test func everyBlockAndItsAnswer() async throws {
        let launched = try await launch()
        let talk = Talk(api: API(try await pair(launched.server), shelf: .none))

        let (_, list) = try await talk.shows("show", ["type": "checklist", "title": "Avant", "items": ["a", "b", "c"]])
        var draft = ChecklistDraft(list)
        _ = draft.toggle(2)
        let checked = try await talk.answer(list, draft.toggle(0))
        draft.receive(checked)
        #expect(checked.open && draft.done == [0, 2] && checked == list.answered(.done([0, 2])).with(text: checked.text))

        let (_, buttons) = try await talk.shows("show", ["type": "buttons", "options": ["Maintenant", "Cette nuit"]])
        let chosen = try await talk.answer(buttons, .option(1))
        #expect(buttons.content == .buttons(.init(options: ["Maintenant", "Cette nuit"])) && !chosen.open && chosen.answer == .option(1))

        let (_, form) = try await talk.shows("show", ["type": "form", "title": "Voyage", "fields": [
            ["id": "whoGoes", "label": "Qui", "required": true], ["id": "why", "label": "Pourquoi", "type": "long_text"],
            ["id": "n", "label": "Combien", "type": "number", "value": 2], ["id": "day", "label": "Jour", "type": "date", "value": "2026-12-24"],
            ["id": "at", "label": "Heure", "type": "time", "value": "18:30"], ["id": "size", "label": "Taille", "type": "choice", "options": ["S", "M"]],
            ["id": "extras", "label": "Options", "type": "choices", "options": ["a", "b"], "value": ["b"]],
            ["id": "ok", "label": "D'accord", "type": "toggle"],
        ]])
        guard case .form(let content) = form.content else { return #expect(Bool(false)) }
        var filled = FormDraft(content)
        #expect(filled.answer == nil && filled.problem(of: content.fields[0]) == .missing)
        filled[content.fields[0]] = "Alex"
        let sent = try #require(filled.answer), closed = try await talk.answer(form, sent)
        #expect(!closed.open && closed.answer == sent)
        #expect(sent == .values(["whoGoes": "Alex", "n": 2, "day": "2026-12-24", "at": "18:30", "extras": ["b"], "ok": false]))

        let (_, secret) = try await talk.shows("show", ["type": "secret", "name": "NAS_PASSWORD", "why": "Pour le disque"])
        let kept = try await talk.answer(secret, .secret("hunter2-hunter2"))
        #expect(!kept.open && kept.answer == .secret("") && kept.state == BlockAnswer.secret("x").state)

        for (answer, words) in [(BlockAnswer.option(0), "Oui"), (.text("Plutôt demain"), "Plutôt demain")] {
            let (_, question) = try await talk.shows("ask_user", ["question": "On y va ?", "options": ["Oui", "Non"]])
            let answered = try await talk.answer(question, answer)
            #expect(answered.answer == answer && !answered.open && answered.text.contains("→ \(words)"))
        }
        struct Agents: Decodable { var agents: [Agent] }
        var right = AgentChanges()
        right.phone = true
        try await talk.api.changeAgent(#require(Wire.decode(Agents.self, from: await talk.api.bootstrap()).agents.first).id, right)
        for answer in [BlockAnswer.result(["list": "Sport"]), .refused, .notAllowed] {
            let (_, phone) = try await talk.shows("iphone", ["action": "add_reminder", "title": "Jambes", "start": "2026-12-23T18:00"])
            guard case .phone(let request) = phone.content else { return #expect(Bool(false)) }
            #expect(request.starts == Moment("2026-12-23T18:00") && request.list.isEmpty)
            #expect(try await talk.answer(phone, answer).answer == answer)
        }
    }

    /// The agent asks, the server writes, and only the button does it.
    @Test func whatAnAgentDoesToSuba() async throws {
        let launched = try await launch()
        let talk = Talk(api: API(try await pair(launched.server), shelf: .none))
        var right = AgentChanges()
        right.suba = true
        #expect(try await talk.api.changeAgent("assistant", right).suba == true)
        let (_, refused) = try await talk.shows("agents", ["action": "create", "name": "Coach", "why": "Pour le sport"])
        guard case .approval(let creation) = refused.content else { return #expect(Bool(false)) }
        #expect(creation.action == .createAgent && creation.name == "Coach" && creation.why == "Pour le sport" && !creation.deletes)
        #expect(creation.lines.map(\.label) == ["Moteur", "Droits"])
        #expect(try await talk.answer(refused, .refused).answer == .refused)
        let (_, asked) = try await talk.shows("agents", ["action": "create", "name": "Coach", "terminal": true])
        let given = try await talk.answer(asked, .approved)
        #expect(!given.open && given.answer == .approved)
        let done = try #require(try await talk.last()?.1)
        #expect(creation.outcome(done.state) == ("Fait.", false))
        let coach = try await talk.api.agent("coach")
        #expect(coach.name == "Coach" && coach.terminal && coach.suba == false)
        await #expect(throws: APIError.self) { try await talk.api.answer(asked.id, .approved) }

        let (_, deletion) = try await talk.shows("agents", ["action": "delete", "id": "coach"])
        guard case .approval(let gone) = deletion.content else { return #expect(Bool(false)) }
        #expect(gone.deletes && gone.consequence.hasSuffix("passent à Assistant."))
        _ = try await talk.answer(deletion, .approved)
        await #expect(throws: APIError.self) { try await talk.api.agent("coach") }
    }

    @Test func whatOnlyHasToBeLookedAt() async throws {
        let launched = try await launch()
        let talk = Talk(api: API(try await pair(launched.server), shelf: .none))
        let picture = launched.server.folder.appending(path: "a.png")
        try Data("png".utf8).write(to: picture)
        let (message, album) = try await talk.shows("show", ["type": "album", "files": [.string(picture.path())], "caption": "Vacances"])
        guard case .album(let content) = album.content else { return #expect(Bool(false)) }
        #expect(content.files == message.files.map(\.id) && content.caption == "Vacances" && message.files[0].kind == .image)

        for kind in ["bar", "line", "area", "point", "pie"] {
            let (_, chart) = try await talk.shows("show", ["type": "chart", "kind": .string(kind), "unit": "Go", "x": ["2026-12-21", "2026-12-22"],
                                                           "series": [["name": "Disque", "values": [1, .number(2.5)]]]])
            guard case .chart(let content) = chart.content else { return #expect(Bool(false)) }
            let plot = ChartPlot(content)
            #expect(plot.kind.rawValue == kind && plot.isDated && plot.series[0].values == [1, 2.5])
        }

        // What an agent's `send` leaves: as many messages as files.
        for _ in 0..<3 {
            try await talk.rest()  // the block of the chart came before the end of its turn
            _ = try await talk.api.sendIncognito(OutgoingMessage(text: "TOOL send {\"file\": \"\(picture.path())\"}"), to: talk.conversation)
        }
        try await talk.rest()
        let sent = try await talk.messages()
        #expect(sent.filter(\.isOnlyPictures).count == 3 && Album.groups(sent).flatMap { $0 } == sent,
                "\(sent.map { "\($0.role) \($0.status) \($0.files.count) \($0.text.prefix(40))" })")
    }
}

extension Block {
    /// The words are the server's.
    fileprivate func with(text: String) -> Block {
        var block = self
        block.text = text
        return block
    }
}
