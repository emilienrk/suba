import Foundation
import SubaTesting
import Testing
@testable import SubaCore

/// What a shortcut asks, against the real server and its fake agents.
@MainActor @Suite(.serialized) struct RequestsTests {
    private func start(_ scene: Scene) throws -> (Client, Requests) {
        let (client, replies) = try scene.start()
        return (client, Requests(client, replies))
    }

    private func ask(_ text: String, id: String = newID(), agent: String? = "assistant") -> OutgoingMessage {
        var message = OutgoingMessage(id: id, text: text)
        message.agent = agent
        return message
    }

    /// Waits for an answer that is being written, in this conversation.
    private func atWork(_ client: Client, _ conversation: String) async throws {
        try #require(await client.store.reaches(.seconds(20)) { (try? $0.turn(conversation))?.answer?.status == .running }, "at work")
    }

    private func unread(_ scene: Scene, _ conversation: String) async throws -> Int {
        struct Everything: Decodable { var conversations: [Conversation] }
        return try await Wire.decode(Everything.self, from: scene.other.bootstrap()).conversations.first { $0.id == conversation }?.unread ?? -1
    }

    private func task(_ scene: Scene, _ client: Client, _ values: JSON) async throws -> String {
        let text = "TOOL task \(String(decoding: try Wire.encode(values), as: UTF8.self))", name = values["name"]?.string
        _ = try await scene.other.sendIncognito(OutgoingMessage(text: text), to: newID())
        try #require(await client.store.reaches(.seconds(20)) { (try? $0.catalog())?.tasks.contains { $0.name == name } == true }, "the task")
        return try #require(try client.store.catalog().tasks.first { $0.name == name }).id
    }

    @Test func anAnswerThenTheNextOne() async throws {
        let scene = try await Scene(), (client, requests) = try start(scene)
        #expect(try await requests.ask(ask("SAY **deux** mails, voir `inbox`", id: "u1"), in: "c", waits: true) == "deux mails, voir inbox")
        #expect(try await unread(scene, "c") == 0 && client.awaited.isEmpty)
        // iOS runs the same action again.
        #expect(try await requests.ask(ask("SAY **deux** mails, voir `inbox`", id: "u1"), in: "c", waits: true) == "deux mails, voir inbox")
        #expect(try await scene.received("c").count == 1)
        // The user was writing there.
        try client.store.keep(draft: "et aussi", of: "c")
        #expect(try await requests.ask(ask("SAY la suite", agent: nil), in: "c", waits: true) == "la suite")
        #expect(try await scene.received("c").count == 2 && client.store.draft("c") == "et aussi")
        #expect(try await requests.ask(ask("SAY pour plus tard"), in: "d", waits: false) == nil)
        try await until("the answer that nobody waited for") { try await unread(scene, "d") == 1 }
        await client.close()
    }

    /// The network goes away for a while: nothing is lost, nor sent twice.
    @Test func aBadNetwork() async throws {
        let scene = try await Scene(), (client, requests) = try start(scene)
        let asking = Task { try await requests.ask(ask("HOLD net\nSAY enfin"), in: "c", waits: true) }
        try await atWork(client, "c")
        scene.proxy.close()
        try scene.launched.server.release("net")
        try await until("the end, without the iPhone") { try await unread(scene, "c") == 1 }
        try await scene.proxy.open()
        #expect(try await asking.value == "enfin")
        #expect(try await scene.received("c").count == 1)
        try await until("it is read") { try await unread(scene, "c") == 0 }

        scene.proxy.close()
        let hasty = Requests(client, Replies(client, folder: scene.folder), patience: .milliseconds(300))
        await #expect(throws: NoAnswer.notSent) { try await hasty.ask(ask("SAY en retard", id: "late"), in: "d", waits: true) }
        #expect(client.store.fate(of: "late") == .waiting("late"))
        await client.close()
    }

    /// Nobody has the text: it stays unread, so the notification comes.
    @Test func noAnswer() async throws {
        let scene = try await Scene(), (client, requests) = try start(scene), server = scene.launched.server
        let question = #"TOOL ask_user {"question": "Je relance ?", "options": ["Oui", "Non"]}"#
        await #expect(throws: NoAnswer.asks) { try await requests.ask(ask(question), in: "question", waits: true) }
        #expect(client.awaited.isEmpty)

        let stopped = Task { try await requests.ask(ask("HOLD stopped"), in: "stopped", waits: true) }
        try await atWork(client, "stopped")
        #expect(client.awaited.values.contains("stopped"))
        try await scene.other.stop("stopped")
        await #expect { try await stopped.value } throws: { ($0 as? NoAnswer)?.words(client) == "Arrêté." }

        let cancelled = Task { try await requests.ask(ask("HOLD cancelled"), in: "cancelled", waits: true) }
        try await atWork(client, "cancelled")
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try client.awaited.isEmpty && client.store.turn("cancelled").answer?.status == .running)
        try server.release("cancelled")
        try await until("it goes on") { try await unread(scene, "cancelled") == 1 }

        try server.set(mode: "quota")
        await #expect { try await requests.ask(ask("SAY non"), in: "quota", waits: true) } throws: {
            ($0 as? NoAnswer)?.words(client).hasPrefix("Limite de Claude atteinte") == true
        }
        await client.close()
    }

    /// The user had asked something else there, and has to hear of it.
    @Test func behindAnotherAnswer() async throws {
        let scene = try await Scene(), (client, requests) = try start(scene), server = scene.launched.server
        _ = try await scene.other.sendIncognito(OutgoingMessage(text: "HOLD other\nSAY autre chose"), to: "c")
        try await atWork(client, "c")
        let asking = Task { try await requests.ask(ask("HOLD ours\nSAY la mienne", agent: nil), in: "c", waits: true) }
        try await until("it waits") { try await scene.received("c").count == 2 }
        #expect(client.awaited.isEmpty)
        try server.release("other")
        try await until("its turn") { client.awaited.values.contains("c") }
        try server.release("ours")
        #expect(try await asking.value == "la mienne")
        #expect(try await unread(scene, "c") == 2)

        let question = "HOLD before\nTOOL ask_user {\"question\": \"Je relance ?\", \"options\": []}"
        _ = try await scene.other.sendIncognito(OutgoingMessage(text: question), to: "d")
        try await atWork(client, "d")
        let blocked = Task { try await requests.ask(ask("SAY et moi", agent: nil), in: "d", waits: true) }
        try await until("it waits") { try await scene.received("d").count == 2 }
        try server.release("before")
        await #expect(throws: NoAnswer.asks) { try await blocked.value }
        // Sent now, it would be taken for the answer to the question.
        await #expect(throws: NoAnswer.asks) { try await requests.ask(ask("SAY encore moi", agent: nil), in: "d", waits: false) }
        #expect(try await scene.received("d").count == 2)
        await client.close()
    }

    @Test func aLockedConversation() async throws {
        let scene = try await Scene(), (client, requests) = try start(scene)
        #expect(try await requests.ask(ask("SAY secret"), in: "c", waits: true) == "secret")
        // Locked on another device, which this iPhone may not know yet.
        try await scene.other.changeConversations(["c"], ConversationChanges(locked: true))
        await #expect(throws: NoAnswer.locked) { try await requests.ask(ask("SAY encore", agent: nil), in: "c", waits: true) }
        await #expect(throws: NoAnswer.locked) { try await requests.lastAnswer(of: .conversation("c")) }
        await #expect(throws: NoAnswer.nothing) { try await requests.lastAnswer(of: .agent("assistant")) }
        #expect(try await scene.received("c").count == 1)
        _ = try await requests.ask(ask("SAY à effacer"), in: "gone", waits: true)
        try await scene.other.deleteConversations(["gone"])
        for conversation in ["gone", "nowhere"] {
            await #expect(throws: NoAnswer.gone) { try await requests.ask(ask("SAY encore", agent: nil), in: conversation, waits: true) }
        }

        let asking = Task { try await requests.ask(ask("HOLD lock\nSAY secret"), in: "d", waits: true) }
        try await atWork(client, "d")
        try await scene.other.changeConversations(["d"], ConversationChanges(locked: true))
        try scene.launched.server.release("lock")
        await #expect(throws: NoAnswer.locked) { try await asking.value }
        #expect(try await unread(scene, "d") == 1)
        // Nor does a device that was removed read what it still has.
        try await scene.other.removeDevice(client.api.pairing.device)
        await #expect { try await requests.lastAnswer(of: .conversation("d")) } throws: { ($0 as? APIError)?.code == .unknownDevice }
        await client.close()
    }

    @Test func theLastAnswer() async throws {
        let scene = try await Scene(), (client, requests) = try start(scene)
        await #expect(throws: NoAnswer.nothing) { try await requests.lastAnswer(of: .agent("assistant")) }
        #expect(try await requests.ask(ask("SAY un"), in: "c", waits: true) == "un")
        #expect(try await requests.ask(ask("SAY deux"), in: "d", waits: true) == "deux")
        // Written while this iPhone was away, and only looked at.
        await client.pause()
        _ = try await scene.other.sendIncognito(OutgoingMessage(text: "SAY trois"), to: "c")
        try await until("the answer") { try await unread(scene, "c") == 1 }
        client.resume()
        #expect(try await requests.lastAnswer(of: .agent("assistant")) == "trois")
        #expect(try await requests.lastAnswer(of: .conversation("d")) == "deux")
        #expect(try await unread(scene, "c") == 1)
        scene.proxy.close()
        #expect(try await requests.lastAnswer(of: .conversation("c")) == "trois")
        await client.close()
    }

    @Test func aTask() async throws {
        let scene = try await Scene(), (client, requests) = try start(scene), server = scene.launched.server
        let news = try await task(scene, client, ["action": "create", "name": "News", "schedule": "0 8 * * *", "prompt": "HOLD news\nSAY # Trois sujets"])
        await #expect(throws: NoAnswer.nothing) { try await requests.lastAnswer(of: .task(news)) }
        let first = Task { try await requests.run(news, waits: true) }
        try await until("it runs") { try client.store.task(news)?.last.result == .running && !client.awaited.isEmpty }
        await #expect(throws: NoAnswer.works) { try await requests.lastAnswer(of: .task(news)) }
        // The same action again, or the hour of the task: one run for both.
        let second = Task { try await requests.run(news, waits: true) }
        try await until("both wait") { client.awaited.count == 2 }
        try server.release("news")
        #expect(try await first.value == "Trois sujets")
        #expect(try await second.value == "Trois sujets")
        let runs = try client.store.conversations(.runs(of: news))
        #expect(runs.count == 1 && runs[0].conversation.unread == 0 && client.awaited.isEmpty)
        #expect(try await requests.lastAnswer(of: .task(news)) == "Trois sujets")
        #expect(try await requests.lastAnswer(of: .agent("assistant")) == "Trois sujets")
        #expect(try await requests.run(news, waits: false) == nil)

        let asking = try await task(scene, client, ["action": "create", "name": "Asking", "schedule": "0 8 * * *",
                                                    "prompt": #"TOOL ask_user {"question": "Je relance ?", "options": ["Oui", "Non"]}"#])
        await #expect(throws: NoAnswer.asks) { try await requests.run(asking, waits: true) }
        try await scene.other.stop(#require(try client.store.task(asking)?.conversation))  // the next one waits for its end

        for (name, kind, text) in [("Silent", "prompt", "SAY [SILENT]"), ("Quiet", "command", "true")] {
            let silent = try await task(scene, client, ["action": "create", "name": .string(name), "schedule": "0 8 * * *", kind: .string(text)])
            #expect(try await requests.run(silent, waits: true) == nil)
        }
        let broken = try await task(scene, client, ["action": "create", "name": "Broken", "schedule": "0 8 * * *", "command": "exit 3"])
        await #expect { try await requests.run(broken, waits: true) } throws: { ($0 as? NoAnswer)?.words(client) == "L’agent n’a pas pu répondre." }
        let reminder = try await task(scene, client, ["action": "create", "name": "Eau", "schedule": "0 8 * * *", "text": "Bois de l’eau"])
        #expect(try await requests.run(reminder, waits: true) == "Bois de l’eau")
        #expect(try await requests.lastAnswer(of: .agent("assistant")) != "Bois de l’eau")  // nobody wrote it
        let shared = try #require(try client.store.task(reminder)?.conversation)
        try await scene.other.changeConversations([shared], ConversationChanges(locked: true))
        await #expect(throws: NoAnswer.locked) { try await requests.run(reminder, waits: true) }
        #expect(try await requests.run(reminder, waits: false) == nil)
        await #expect(throws: NoAnswer.gone) { try await requests.run("nowhere", waits: true) }
        scene.proxy.close()
        await #expect(throws: URLError.self) { try await requests.run(news, waits: true) }
        await client.close()
    }
}
