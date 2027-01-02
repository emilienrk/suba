import Foundation
import Testing
@testable import SubaCore

@Suite struct ObjectsTests {
    private func decode<Value: Decodable>(_ json: String) throws -> Value { try Wire.decode(from: Data(json.utf8)) }
    private func json(_ value: some Encodable) throws -> String { String(decoding: try Wire.encode(value), as: UTF8.self) }

    @Test func anAnswerFromANewerServer() throws {
        let message: Message = try decode("""
            {"id": "a", "rev": 4, "conversation": "c", "position": 2, "role": "agent", "kind": "dream", "status": "paused",
             "text": "Oui", "created_at": 1766412345.25, "files": [], "backend": "claude", "model": null, "started_at": 1766412300,
             "ended_at": 1766412342.5, "actions": 6, "failure": "sleepy", "error": "", "notice": "", "retry_at": null, "mood": 3,
             "blocks": [{"id": "b", "type": "map", "data": {"at": [1, 2]}, "state": {}, "open": true, "text": "Une carte"}]}
            """)
        #expect(message.kind == .unknown && message.status == .unknown && message.failure == .unknown)
        #expect(message.duration == 42.5 && message.createdAt.timeIntervalSince1970 == 1766412345.25)
        #expect(message.blocks[0].content == .unknown && message.blocks[0].text == "Une carte")
    }

    @Test func modelNames() {
        #expect(Backend.modelName("claude-sonnet-5-6") == "Sonnet 5.6" && Backend.modelName("claude-opus-5-20260101") == "Opus 5")
        #expect(Backend.modelName("claude-haiku-5-5-20260101") == "Haiku 5.5" && Backend.modelName("gpt-6") == "GPT-6")
    }

    @Test func context() throws {
        func context(_ json: String) throws -> Conversation.Context { try decode(json) }
        #expect(try context(#"{"tokens": 84000, "limit": 200000, "estimated": true}"#) == .init(tokens: 84_000, limit: 200_000, estimated: true))
        #expect(try context(#"{"tokens": 84000, "limit": 200000, "estimated": false}"#).share == 0.42)
        #expect(try context(#"{"tokens": 84000, "limit": null, "estimated": false}"#).share == nil)
        #expect(Conversation.Context(tokens: 9000, limit: 8000).share == 1 && Conversation.Context(tokens: 1, limit: 0).share == nil)
    }

    /// A task of an older server, whose runs all share one conversation, does not say it.
    @Test func whereTheRunsOfATaskAre() throws {
        func hasRuns(_ more: JSONObject) throws -> Bool {
            let task: JSONObject = ["id": "t", "rev": 1, "conversation": "c", "name": "Résumé", "schedule": "0 8 * * *", "prompt": "", "command": "",
                                    "once": false, "rings": true, "builtin": false, "last": [:]]
            return try Wire.decode(ScheduledTask.self, from: Wrote.data(task.merging(more) { $1 })).hasRuns
        }
        #expect(try hasRuns(["runs": "apart"]) && !hasRuns(["runs": "apart", "once": true]))
        #expect(try !hasRuns(["runs": "together"]) && !hasRuns(["runs": "following"]) && !hasRuns(["runs": "later"]) && !hasRuns([:]))
        var changes = TaskChanges()
        changes.runs = .together
        #expect(try json(changes) == #"{"runs":"together"}"#)
    }

    /// An older server says nothing of what is over.
    @Test func whatIsLeftOfTheTasks() throws {
        func task(_ id: String, _ more: JSONObject) throws -> ScheduledTask {
            let task: JSONObject = ["id": id, "rev": 1, "conversation": "c", "name": id, "schedule": "2026-12-26 18:00", "prompt": "", "command": "",
                                    "once": true, "rings": true, "builtin": false, "last": [:]]
            return try Wire.decode(ScheduledTask.self, from: Wrote.data(task.merging(more) { $1 }))
        }
        let tasks = try [
            task("late", ["next_run": 1_900_000_000]), task("paused", ["text": "", "own": false, "over": false]),
            task("soon", ["next_run": 1_800_000_000, "text": "Appeler Paul"]),
            task("first", ["over": true, "last": ["started_at": 1_700_000_000]]), task("second", ["over": true, "last": ["started_at": 1_700_000_100]]),
            task("old", ["over": false, "done_at": 1_700_000_200]), task("recent", ["over": false, "done_at": 1_700_000_300]),
            task("server", ["once": false, "builtin": true]), task("daily", ["once": false]),
            task("car", ["schedule": "@ondemand", "once": false, "runs": "apart", "next_run": NSNull()]),
        ]
        #expect(tasks.over.map(\.id) == ["second", "first"] && tasks.upcoming.map(\.id) == ["soon", "late", "paused"])
        #expect(tasks.done.map(\.id) == ["recent", "old"])
        #expect(tasks.recurring.map(\.id) == ["daily", "car", "server"] && tasks.filter(\.isReminder).map(\.id) == ["soon"])
        let car = try #require(tasks.first { $0.isOnDemand })
        #expect(car.id == "car" && car.hasRuns && car.nextRun == nil)
        var changes = TaskChanges()
        changes.own = true
        #expect(try json(changes) == #"{"own":true}"#)
    }

    /// Any message may say that the memory of the agent starts there. An older server says nothing.
    @Test func whereAMemoryStarts() throws {
        func fresh(_ role: String, _ more: JSONObject) throws -> Bool? {
            let message: JSONObject = ["id": "m", "rev": 4, "conversation": "c", "position": 7, "role": role, "kind": "task", "status": "done",
                                       "text": "Trois sujets", "created_at": 1_798_000_000.5, "files": [], "blocks": []]
            return try Wire.decode(Message.self, from: Wrote.data(message.merging(more) { $1 })).fresh
        }
        #expect(try fresh("agent", ["fresh": true]) == true && fresh("user", ["fresh": true]) == true)
        #expect(try fresh("agent", ["fresh": false]) == false && fresh("agent", [:]) == nil)
    }

    @Test func blocks() throws {
        func block(_ type: String, _ data: String, state: String = "{}") throws -> Block {
            try decode("{\"id\": \"b\", \"type\": \"\(type)\", \"data\": \(data), \"state\": \(state), \"open\": true, \"text\": \"\"}")
        }
        let list = try block("checklist", #"{"title": "Avant", "items": ["a", "b"]}"#, state: #"{"done": [1]}"#)
        #expect(list.content == .checklist(.init(title: "Avant", items: ["a", "b"])) && list.answer == .done([1]))
        let form = try block("form", """
            {"title": "", "submit": "", "fields": [{"id": "maxHeart_rate", "label": "FC", "type": "long_text", "options": [],
             "required": false, "value": null}]}
            """, state: #"{"values": {"maxHeart_rate": "180"}}"#)
        guard case .form(let content) = form.content else { return #expect(Bool(false)) }
        #expect(content.fields[0].id == "maxHeart_rate" && content.fields[0].type == .longText)
        #expect(form.answer == .values(["maxHeart_rate": "180"]))
        let chart = try block("chart", #"{"kind": "bar", "x": ["a", "b"], "series": [{"name": "n", "values": [1.5, null]}], "title": "", "unit": "Go"}"#)
        guard case .chart(let bars) = chart.content else { return #expect(Bool(false)) }
        #expect(bars.series[0].values == [1.5, nil] && bars.kind == .bar)
        let phone = try block("phone", #"{"action": "add_reminder", "title": "t", "notes": "", "list": "", "start": "", "end": "", "place": ""}"#,
                              state: #"{"refused": true}"#)
        guard case .phone(let request) = phone.content else { return #expect(Bool(false)) }
        #expect(request.action == .addReminder && phone.answer == .refused)
        let approval = try block("approval", #"{"action": "update", "name": "", "agent": null, "changes": [], "conversations": [], "deletes": false, "why": ""}"#,
                                 state: #"{"approved": true, "done": true}"#)
        guard case .approval(let update) = approval.content else { return #expect(Bool(false)) }
        #expect(update.action == .update && approval.answer == .approved)
        #expect(try block("question", #"{"question": "Quand ?", "options": []}"#, state: #"{"text": "Demain"}"#).answer == .text("Demain"))
        #expect(try block("checklist", #"{"items": 3}"#).content == .unknown)
    }

    @Test func wordsOfTheServer() throws {
        func answered(_ text: String, kind: String, id: String = "b-answer") throws -> String {
            var message = Message(id: id, position: 1, role: .user, status: .done, text: text)
            message.kind = try #require(Message.Kind(rawValue: kind))
            return message.words
        }
        let secret = "(The user gave the secret MAIL_PASSWORD. It is in your environment from now on.)"
        #expect(try answered(secret, kind: "event") == "Secret MAIL_PASSWORD enregistré")
        #expect(try answered("Done. The iPhone answered: {}", kind: "event") == "L’iPhone a répondu")
        #expect(try answered("Form filled in:\n- Nom : Camille", kind: "chat") == "Formulaire rempli :\n- Nom : Camille")
        #expect("The message below was written by the agent Coach, and approved by the user.".inUserWords == "Écrit par Coach, avec ton accord")
        #expect(#"(The user marked the task "Visa "D"" as done, in the app.)"#.inUserWords == #"Fait : Visa "D""#)
        #expect(#"(The user marked the task "Visa" as done, in the app. They want what you keep about it"#.inUserWords == "Fait : Visa")
        #expect(#"(The user took that back, in the app: the task "Visa" is not done.)"#.inUserWords == "Pas fait, finalement : Visa")
        #expect(try answered("The user refused.", kind: "chat", id: "m") == "The user refused.", "the user wrote it")

        func name(_ title: String) -> String { Conversation(id: "c", choice: .init(agent: "a"), title: title, at: .now).name }
        #expect(name("Vocal 2026-12-05 14h07.aac").wholeMatch(of: /Vocal du .*5.* à .*07.*/) != nil)
        #expect(name("Vocal de Camille.aac") == "Vocal de Camille.aac")
    }

    /// The server wants whole numbers, and refuses `1.0`.
    @Test func answersToBlocks() throws {
        #expect(try json(BlockAnswer.option(1).body) == #"{"option":1}"#)
        #expect(try json(BlockAnswer.done([0, 2]).body) == #"{"done":[0,2]}"#)
        #expect(try json(BlockAnswer.values(["maxHeart_rate": 180, "ok": true]).body) == #"{"values":{"maxHeart_rate":180,"ok":true}}"#)
        #expect(BlockAnswer.secret("hunter2").state == ["saved": true])
        #expect(try json(BlockAnswer.approved.body) == #"{"approved":true}"# && json(BlockAnswer.refused.body) == #"{"refused":true}"#)
    }

    /// A model belongs to its CLI, and what was chosen belongs to its agent.
    @Test func whatAChoiceBecomes() {
        var choice = Conversation.Choice(agent: "a", backend: "claude", model: "opus", effort: "high")
        choice.apply(ConversationChanges(backend: "codex"))
        #expect(choice == .init(agent: "a", backend: "codex", effort: "high"))
        choice.apply(ConversationChanges(backend: "claude", model: "sonnet"))
        #expect(choice == .init(agent: "a", backend: "claude", model: "sonnet", effort: "high"))
        var conversation = Conversation(id: "c", choice: choice, title: "", at: .now)
        conversation.apply(ConversationChanges(title: "Un"))
        #expect(conversation.choice == choice)
        conversation.apply(ConversationChanges(backend: .some(nil), model: .some(nil), effort: .some(nil)))
        #expect(conversation.choice == .init(agent: "a"))
        choice.apply(ConversationChanges(agent: "b"))
        #expect(choice == .init(agent: "b"))
    }

    @Test func onlyWhatChangedIsSent() throws {
        #expect(try json(ConversationChanges(pinned: true)) == #"{"pinned":true}"#)
        #expect(try json(ConversationChanges(title: "  Un \n titre ", model: .some(nil))) == #"{"model":null,"title":"Un titre"}"#)
        #expect(try decode(#"{"model": null, "effort": "low"}"#) == ConversationChanges(model: .some(nil), effort: "low"))
        var agent = AgentChanges()
        (agent.folder, agent.mcpServers, agent.effort) = (.some(nil), ["a"], "high")
        #expect(try json(agent) == #"{"effort":"high","folder":null,"mcp_servers":["a"]}"#)
        #expect(try json(OutgoingMessage(id: "m", text: "Salut")) == #"{"id":"m","text":"Salut"}"#)
    }

    @Test func pairingLinks() throws {
        let link = try #require(URL(string: "suba://pair#eyJ1cmwiOiJodHRwczovL2EuYi9-fj8_IiwiY29kZSI6IngiLCJoZWFkZXJzIjp7IkgiOiIxIn19"))
        #expect(PairingLink(link)?.code == "x" && PairingLink(link)?.headers == ["H": "1"])
        for other in ["suba://pair", "suba://pair#!!", "https://pair#e30", "suba://conversation/1"] {
            #expect(PairingLink(URL(string: other)!) == nil)
        }
    }
}
