import Foundation
import GRDB
import SubaTesting
import Synchronization
import Testing
@testable import SubaCore

/// Against the real server and its fake agents.
@MainActor @Suite(.serialized) struct ServerTests {
    private func client(_ credentials: Credentials, folder: URL) throws -> Client {
        try Client(api: API(credentials, shelf: .none), store: Store(folder: folder), folder: folder, shared: nil, background: .default)
    }

    @Test func reach() async throws {
        let launched = try await launch(), proxy = try await Proxy(to: launched.server.port)
        let url = try #require(URL(string: "http://127.0.0.1:\(proxy.port)"))
        func reaches() async -> Reach? {
            for await reach in Reach.following(url) { return reach }
            return nil
        }
        #expect(await reaches() == .answers)
        proxy.close()  // its port closes an instant later
        try await until("the port is closed") { await reaches() == .silent }
    }

    @Test func fiveMessagesWrittenOffline() async throws {
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), conversation = newID()
        defer { try? FileManager.default.removeItem(at: folder) }
        let credentials = try await pair(server, port: proxy.port)
        var client = try client(credentials, folder: folder)
        client.resume()
        try await until("the first connection") { client.isConnected }
        proxy.close()
        let texts = (1...5).map { "SAY message \($0)" }
        for text in texts { try client.send(OutgoingMessage(text: text), to: conversation) }
        await client.close()

        client = try self.client(credentials, folder: folder)
        #expect(try client.store.thread(conversation).pending.map(\.message.text) == texts)
        client.resume()
        try await proxy.open()
        try await until("the five messages leave", seconds: 45) { try client.store.waitingConversations().isEmpty }
        let database = try DatabaseQueue(path: server.database.path(percentEncoded: false))
        let received = try await database.read {
            try String.fetchAll($0, sql: "SELECT text FROM messages WHERE role = 'user' ORDER BY position")
        }
        #expect(received == texts)
        await client.close()
    }

    /// It begins by itself, without a network too, and nothing of its prompt comes to the app.
    @Test func aNeutralAgentBegins() async throws {
        let launched = try await launch(), proxy = try await Proxy(to: launched.server.port)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), conversation = newID()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try client(await pair(launched.server, port: proxy.port), folder: folder)
        client.resume()
        try await until("the first connection") { client.isConnected }
        var changes = AgentChanges()
        (changes.name, changes.neutral, changes.position, changes.instructions) = ("Rimes", true, 0, "Réponds en vers.\nSAY prêt")
        let agent = try await client.api.addAgent(changes)
        try await until("the agent") { client.agents.count == 2 }
        // Last, whatever place was asked for. What does not wait for `agents` has them in the same order.
        #expect(client.agents.map(\.id) == ["assistant", agent.id] && client.usualAgents.map(\.id) == ["assistant"])
        #expect(try client.store.catalog().agents.map(\.id) == ["assistant", agent.id])

        proxy.close()
        try client.send(OutgoingMessage(openingWith: agent), to: conversation)
        #expect(try client.store.thread(conversation).conversation?.title == "Rimes")
        #expect(try client.store.thread(conversation).pending.map(\.message.opening) == [true])
        try await proxy.open()
        func messages() throws -> [Message] { try client.store.messages(client.store.thread(conversation).messages.map(\.id)) }
        try await until("the answer", seconds: 45) { try messages().count == 2 && messages().last?.status == .done }
        let found = try messages()
        #expect(found.map(\.text) == ["", "prêt"] && found.map(\.isHidden) == [true, false])
        #expect(try client.store.thread(conversation).conversation?.preview == "prêt")
        await client.close()
    }

    /// What is written while an agent works, with or without a network, waits for the end, unless the user wants it now.
    @Test func whatWaitsForTheEndOfAnAnswer() async throws {
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), conversation = newID()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try client(await pair(server, port: proxy.port), folder: folder)
        func messages() throws -> [Message] { try client.store.messages(client.store.thread(conversation).messages.map(\.id)) }
        client.resume()
        try client.send(OutgoingMessage(text: "HOLD it"), to: conversation)
        try await until("the agent works") { try messages().last?.status == .running }
        proxy.close()
        for name in ["un", "deux", "trois"] { try client.send(OutgoingMessage(id: name, text: "SAY \(name)"), to: conversation) }
        try await proxy.open()
        try await until("all three wait", seconds: 45) { try messages().filter { $0.held == true && $0.status == .queued && $0.isUntouched }.count == 3 }
        #expect(try messages().map(\.id).suffix(3) == ["un", "deux", "trois"])
        try await client.takeBack("deux")
        try await client.api.join("un")
        try await until("the first one joins, and the last one waits") {
            let messages = try messages()
            return messages.map(\.id).suffix(3) == ["un", messages.first { $0.role == .agent }?.id, "trois"] && messages.last?.held == true
        }
        try server.release("it")
        try await until("the next turn") { try messages().last?.text == "trois" && messages().last?.status == .done }
        #expect(try messages().count == 5 && !messages().contains { $0.held == true || $0.isUntouched })
        try await client.api.join("trois")  // too late, and nothing goes wrong
        await #expect(throws: APIError.self) { try await client.api.deleteMessage("trois") }
        await client.close()
    }

    @Test func theSubAgentsOfAConversation() async throws {
        let launched = try await launch(), server = launched.server
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), chief = newID()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try client(await pair(server), folder: folder)
        client.resume()
        var right = AgentChanges()
        right.delegate = true
        #expect(try await client.api.changeAgent("assistant", right).delegate == true)
        let missions = ["un", "deux"].map { #"TOOL delegate {"action": "start", "title": "\#($0)", "text": "HOLD \#($0)"}"# }
        try client.send(OutgoingMessage(text: (missions + ["SAY lancés"]).joined(separator: "\n")), to: chief)
        try await until("both are at work") { try client.store.subAgents(of: chief).filter { $0.answer?.status == .running }.count == 2 }
        let answer = try #require(try client.store.messages(client.store.thread(chief).messages.map(\.id)).first { $0.role == .agent })
        let agents = try client.store.subAgents(of: chief)
        #expect(agents.map(\.conversation.title) == ["un", "deux"] && agents.allSatisfy { $0.conversation.launchedBy == answer.id })
        #expect(try client.store.conversations(.all).map(\.id) == [chief])
        for name in ["un", "deux"] { try server.release(name) }
        try await until("their chief goes on") {
            let messages = try client.store.messages(client.store.thread(chief).messages.map(\.id))
            return messages.count { $0.role == .agent && $0.status == .done } == 2 && messages.count(where: \.isReport) == 2
        }
        #expect(try !client.store.subAgents(of: chief).contains(where: \.isAtWork))
        await client.close()
    }

    @Test func aRestoredServerAndARemovedDevice() async throws {
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), (kept, lost) = (newID(), newID())
        let client = try client(await pair(server, port: proxy.port), folder: folder)
        client.resume()
        for conversation in [kept, lost] { try client.send(OutgoingMessage(text: "SAY bonjour"), to: conversation) }
        try await until("both answers") {
            try [kept, lost].allSatisfy { id in
                let messages = try client.store.messages(client.store.thread(id).messages.map(\.id))
                return messages.contains { $0.role == .agent && $0.status == .done }
            }
        }

        let database = try DatabaseQueue(path: server.database.path(percentEncoded: false))
        try await database.write { db in
            try db.execute(sql: "DELETE FROM conversations WHERE id = ?", arguments: [lost])
            try db.execute(sql: "UPDATE settings SET value = '\"restored\"' WHERE key = 'epoch'")
        }
        proxy.cut()
        try await until("the new epoch") { try client.store.place()?.epoch == "restored" }
        try await until("its messages again") { try client.store.thread(kept).isFilled }
        #expect(try client.store.conversations(.all).map(\.id) == [kept] && client.store.thread(kept).messages.count == 2)

        try await API(pair(server), shelf: .none).removeDevice(client.api.pairing.device)
        try await until("the removal") { client.isRemoved }
        await client.erase()
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
    }

    /// Two devices write, answer, tidy and erase for half a minute, while the network of this one keeps breaking. At the end,
    /// its copy is the server's, object by object.
    ///
    /// `SUBA_SEED` plays the same actions and the same cuts again. The two sides still run at their own pace.
    @Test func randomCuts() async throws {
        let seed = ProcessInfo.processInfo.environment["SUBA_SEED"].flatMap(UInt64.init) ?? .random(in: 1...999_999)
        var chance = Chance(seed: seed), journal: [String] = []
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try client(await pair(server, port: proxy.port), folder: folder)
        let other = API(try await pair(server), shelf: .none)
        proxy.cutConnections(after: 6_000, seed: seed)
        proxy.slowConnections(upTo: 400, seed: seed)
        client.resume()

        let mine = "mine-\(seed)"
        var made = 4, shared = (0..<4).map { "shared-\($0)" }, written: [String] = []
        let start = ContinuousClock.now
        func note(_ what: String) { journal.append("\((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds]))) \(what)") }
        while ContinuousClock.now < start + .seconds(30) {
            let conversation = shared.randomElement(using: &chance)!
            switch Int.random(in: 0..<24, using: &chance) {
            case 0..<4:
                written.append("SAY mine \(written.count)")
                try client.send(OutgoingMessage(text: written.last!), to: mine)
            case 4..<6:
                let message = OutgoingMessage(text: "SAY from here")
                note("\(conversation): here says \(message.id)")
                try client.send(message, to: conversation)
            case 6..<9:
                let message = OutgoingMessage(text: "SAY from there")
                note("\(conversation): there says \(message.id)")
                _ = try? await other.sendIncognito(message, to: conversation)
            case 9..<11:
                let message = OutgoingMessage(text: #"TOOL show {"type": "checklist", "title": "t", "items": ["a", "b", "c"]}"#)
                note("\(conversation): there asks for a list, \(message.id)")
                _ = try? await other.sendIncognito(message, to: conversation)
            case 11..<13:
                let thread = try client.store.thread(conversation)
                for block in try client.store.messages(thread.messages.map(\.id)).flatMap(\.blocks) where Bool.random(using: &chance) {
                    note("\(conversation): here checks \(block.id)")
                    try client.answer(block.id, in: conversation, .done([Int.random(in: 0..<3, using: &chance)]))
                }
            case 13:
                let title = "Titre \(Int.random(in: 0..<99, using: &chance))"
                client.change([conversation], ConversationChanges(title: title, pinned: Bool.random(using: &chance)))
            case 14:
                if let last = try client.store.thread(conversation).messages.last { client.markRead(conversation, through: last.position) }
            case 15, 20, 21:
                // Now and then, all that is here.
                let messages = try client.store.thread(conversation).messages
                guard messages.count > 1, let last = messages.last else { break }
                let first = messages[messages.count - Int.random(in: 1...min(messages.count, 6), using: &chance)]
                let isDone = (try? await other.goBack(to: first.id, through: last.id)) != nil
                note("\(conversation): there goes back from \(first.position) to \(last.position), \(isDone ? "done" : "refused")")
            case 16, 22:
                note("\(conversation): there erases it")
                try? await other.deleteConversations([conversation])
                shared = shared.filter { $0 != conversation } + ["shared-\(made)"]
                made += 1
            case 17:
                note("cut")
                proxy.cut()
            case 18:
                note("closed for a while")
                proxy.close()
                try await Task.sleep(for: .milliseconds(.random(in: 100...900, using: &chance)))
                try await proxy.open()
            default: try await Task.sleep(for: .milliseconds(.random(in: 50...600, using: &chance)))
            }
            try await Task.sleep(for: .milliseconds(.random(in: 5...120, using: &chance)))
        }
        note("the network is good again")
        proxy.cutConnections(after: nil)
        proxy.slowConnections(upTo: 1, seed: seed)
        proxy.cut()

        let database = try DatabaseQueue(path: server.database.path(percentEncoded: false))
        try await until("everything has left and arrived, with the seed \(seed)", seconds: 60) {
            let (busy, revision) = try await database.read { db in
                (try Int.fetchOne(db, sql: "SELECT count(*) FROM messages WHERE status IN ('waiting', 'queued', 'running')")!,
                 try Int.fetchOne(db, sql: "SELECT rev FROM clock")!)
            }
            return try busy == 0 && client.store.waitingConversations().isEmpty && client.store.place()?.revision == revision
                && client.store.unfilled(among: 100).isEmpty
        }
        let differences = try await differences(client, other)
        let received = try await database.read { db in
            try String.fetchAll(db, sql: "SELECT text FROM messages WHERE conversation_id = ? AND role = 'user' ORDER BY position",
                                arguments: [mine])
        }
        if !differences.isEmpty || received != written {
            let revision = try await database.read { try Int.fetchOne($0, sql: "SELECT rev FROM clock")! }
            print("SUBA_SEED=\(seed), here at \(String(describing: try client.store.place())), there at \(revision)")
            print((differences + ["-- what was done"] + journal).joined(separator: "\n"))
        }
        #expect(differences.isEmpty, "with the seed \(seed): \(differences.first ?? "")")
        #expect(received == written && !written.isEmpty, "with the seed \(seed)")
        #expect(proxy.accepted > 20)
        await client.close()
    }

    /// SplitMix64: the same numbers for the same seed.
    private struct Chance: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xbf58_476d_1ce4_e5b9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94d0_49bb_1331_11eb
            return mixed ^ (mixed >> 31)
        }
    }

    /// In words, each object that is not the same here and on the server.
    private func differences(_ client: Client, _ api: API) async throws -> [String] {
        let store = client.store
        var found: [String] = []
        func objects(_ sql: String) async throws -> [String: JSONObject] {
            let rows = try await store.database.read { try String.fetchAll($0, sql: sql) }
            return try index(rows.map { try JSONSerialization.object(Data($0.utf8)) })
        }
        func index(_ objects: [JSONObject]) -> [String: JSONObject] {
            Dictionary(uniqueKeysWithValues: objects.map { object in
                var object = object
                object["seen_at"] = nil  // it moves without a word at each token
                return (object["id"] as! String, object)
            })
        }
        func words(_ object: JSONObject) -> String {
            ["id", "rev", "position", "status", "text", "blocks"].compactMap { key in object[key].map { "\(key) \($0)" } }.joined(separator: ", ")
        }
        func compare(_ what: String, _ here: [String: JSONObject], _ there: [String: JSONObject]) {
            for id in Set(here.keys).union(there.keys).sorted() {
                switch (here[id], there[id]) {
                case (let one?, nil): found.append("\(what), only here: \(words(one))")
                case (nil, let other?): found.append("\(what), only there: \(words(other))")
                case (let one?, let other?) where one as NSDictionary != other as NSDictionary:
                    found.append("\(what), here: \(words(one))\n    there: \(words(other))")
                default: break
                }
            }
        }
        let everything = try JSONSerialization.object(await api.bootstrap())
        for table in ["agents", "tasks", "devices", "conversations"] {
            compare(table, try await objects("SELECT json FROM \(table)"), index(everything[table] as! [JSONObject]))
        }
        for id in try await store.database.read({ try String.fetchAll($0, sql: "SELECT id FROM conversations WHERE edited IS NOT NULL") }) {
            found.append("\(id) is still edited here")
        }
        for conversation in (everything["conversations"] as! [JSONObject]).map({ $0["id"] as! String }) {
            var all: [JSONObject] = [], before: Int?
            repeat {
                let page = try JSONSerialization.object(await api.messages(conversation, before: before))["messages"] as! [JSONObject]
                all = page + all
                before = page.isEmpty ? nil : page[0]["position"] as? Int
            } while before != nil
            func here() async throws -> [String: JSONObject] {
                try await objects("SELECT json FROM messages WHERE conversation_id = '\(conversation)'")
            }
            // The last ones, without a hole. Going up then brings all the others.
            let end = try await here()
            if end.isEmpty, !all.isEmpty { found.append("\(conversation) is empty here, and has \(all.count) messages there") }
            compare("the end of \(conversation)", end, index(all.suffix(end.count)))
            while try await client.sync.loadOlder(conversation) {}
            compare("the whole of \(conversation)", try await here(), index(all))
        }
        return found
    }

    /// The connection says nothing any more, without being cut.
    @Test func goingBackAndGoingOnElsewhere() async throws {
        let launched = try await launch(), server = launched.server, folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try client(try await pair(server), folder: folder), other = API(try await pair(server)), conversation = newID()
        client.resume()
        func messages() throws -> [Message] { try client.store.messages(client.store.thread(conversation).messages.map(\.id)) }
        for (index, word) in ["alpha", "bravo", "charlie"].enumerated() {
            try client.send(OutgoingMessage(text: "SAY \(word)"), to: conversation)
            try await until("the answer \(word)") { try messages().filter { $0.role == .agent && $0.status == .done }.count == index + 1 }
        }
        let shown = try messages()

        // Elsewhere: the first conversation does not change.
        let new = try await client.branch(from: shown[2], in: conversation)
        #expect(try client.store.draft(new) == "SAY bravo")
        try await until("the new conversation") { try client.store.thread(new).messages.count == 2 }
        #expect(try client.store.draft(new) == "SAY bravo" && client.store.conversation(new)?.parent == shown[1].id && messages().count == 6)
        let empty = try await client.branch(from: shown[0], in: conversation)
        #expect(try client.store.draft(empty) == "SAY alpha" && client.store.conversation(empty) == nil)

        // Something came from elsewhere since: nothing is erased.
        let late = try #require(Rewind(to: shown[1], in: shown))
        _ = try await other.sendIncognito(OutgoingMessage(text: "SAY delta"), to: conversation)
        await #expect { try await client.goBack(late) } throws: { ($0 as? APIError)?.code == .conflict }
        try await until("the last answer") { try messages().count == 8 && messages().last?.status == .done }

        let rewind = try #require(Rewind(to: shown[1], in: messages())), kept = Set(shown.prefix(2).map(\.id))
        #expect(rewind.gone.count == 6)
        try await client.goBack(rewind)
        try await until("the end is gone") { try Set(messages().map(\.id)) == kept }
        #expect(try client.store.search("charlie").isEmpty && client.store.search("delta").isEmpty && !client.store.search("alpha").isEmpty)
        for (word, isThere) in ["alpha": true, "charlie": false, "delta": false] { #expect(try await other.search(word).isEmpty != isThere) }
        let page = try JSONSerialization.object(await other.messages(conversation))["messages"] as? [JSONObject]
        #expect(Set(page?.compactMap { $0["id"] as? String } ?? []) == kept)
        await client.close()
    }

    @Test func aDeadConnection() async throws {
        let launched = try await launch(), proxy = try await Proxy(to: launched.server.port)
        let api = API(try await pair(launched.server, port: proxy.port), shelf: .none)
        let client = try Client(api: api, store: Store(), folder: nil, shared: nil, background: .default, silence: 2)
        client.resume()
        try await until("the first connection") { client.isConnected }
        proxy.stall(true)
        try await until("the silence is noticed", seconds: 8) { !client.isConnected }
        try await until("it is said after three seconds", seconds: 8) { client.isOffline }
        proxy.stall(false)
        proxy.cut()
        try await until("it is back", seconds: 40) { client.isConnected && !client.isOffline }
        await client.close()
    }

    /// The app leaves the screen: another session sends what is left, one after the other.
    @Test func whatIsLeftGoesInTheBackground() async throws {
        let launched = try await launch(), server = launched.server, conversation = newID()
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try client(await pair(server), folder: folder)
        client.resume()
        try await until("the first connection") { client.isConnected }
        await client.pause()
        let texts = (1...3).map { "SAY message \($0)" }
        for text in texts { try client.store.send(OutgoingMessage(text: text), to: conversation) }
        client.resume()
        await client.pause()
        try await until("they leave") { try client.store.waitingConversations().isEmpty }
        let database = try DatabaseQueue(path: server.database.path(percentEncoded: false))
        let received = try await database.read { try String.fetchAll($0, sql: "SELECT text FROM messages WHERE role = 'user' ORDER BY position") }
        #expect(received == texts)
        await client.close()
    }

    /// What the background session sent is confirmed when the app is back, and the user has already changed it.
    @Test func aLateDeliveryErasesNothing() async throws {
        let store = try Store(), api = API(Credentials(pairing: Pairing(url: URL(string: "http://127.0.0.1:9")!, headers: [:], device: "d"),
                                                       key: DeviceKey()), shelf: .none)
        let outbox = Outbox(api: api, store: store, courier: Courier(configuration: .ephemeral, folder: .temporaryDirectory))
        try store.answer("b", in: "c", .done([0]))
        await outbox.open()
        try store.answer("b", in: "c", .done([0, 1]))
        await outbox.delivered("block-b", .success(Data("{}".utf8)))
        #expect(try store.outboxItem("block-b")?.body == #"{"done":[0,1]}"#)
        await outbox.handOver()
    }

    /// The device is removed, or unpaired, while something waits to leave. Nothing may use the session after that: it would
    /// stop the app at once.
    @Test func closingWhileAMessageWaits() async throws {
        let launched = try await launch(), proxy = try await Proxy(to: launched.server.port), credentials = try await pair(launched.server, port: proxy.port)
        for isStalled in [false, true] {  // no network at all, then a request that never gets its answer
            if isStalled { try await proxy.open() } else { proxy.close() }
            proxy.stall(isStalled)
            for wait in [0, 5, 40, 1_100] {
                let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), client = try client(credentials, folder: folder)
                client.resume()
                for conversation in ["a", "b", "c"] { try client.send(OutgoingMessage(text: "SAY \(conversation)"), to: conversation) }
                try await Task.sleep(for: .milliseconds(wait))
                client.markRead("a", through: 1)
                let start = ContinuousClock.now
                await client.erase()
                #expect(ContinuousClock.now - start < .seconds(2))
                // What was under way at that moment.
                try? client.send(OutgoingMessage(text: "trop tard"), to: "a")
                await client.pause()
                #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
            }
        }
        try await Task.sleep(for: .milliseconds(2_500))  // longer than the first pauses of the outbox
    }

    /// It comes and goes faster than it connects.
    @Test func anAppThatLeavesAtOnce() async throws {
        let launched = try await launch(), proxy = try await Proxy(to: launched.server.port)
        let client = try Client(api: API(await pair(launched.server, port: proxy.port), shelf: .none), store: Store(), folder: nil,
                                shared: nil, background: .default)
        for _ in 0..<5 {
            client.resume()
            await client.pause()
        }
        try await Task.sleep(for: .milliseconds(300))  // a token that was asked for still comes
        let before = proxy.accepted
        try await Task.sleep(for: .milliseconds(1_500))  // longer than the first waits of a loop that would go on
        #expect(proxy.accepted == before && !client.isConnected)
        client.resume()
        try await until("it is back") { client.isConnected }
        await client.close()
    }

    @Test func pairingProblems() async throws {
        let launched = try await launch(), server = launched.server
        func problem(_ link: URL) async throws -> (any Error)? {
            let link = try #require(PairingLink(link))
            do { _ = try await API.pair(link, name: "Test") } catch { return error }
            return nil
        }
        let used = try server.link()
        _ = try await API.pair(#require(PairingLink(used)), name: "Test")
        #expect((try await problem(used) as? APIError)?.code == .expired)
        #expect(try await problem(TrialServer.link(url: "http://127.0.0.1:9", code: "x")) is URLError)
    }
}

@Suite struct AccessTests {
    /// The iPhone's date is wrong: the server's own is used instead, and the date of a signature only goes up.
    @Test func aWrongClock() async throws {
        let access = Access(Credentials(pairing: Pairing(url: URL(string: "http://a")!, headers: [:], device: "d"), key: DeviceKey()), shelf: .none)
        let now: Int64 = 5_000_000_000_000, last = Mutex<Int64?>(nil)
        for _ in 0..<2 {
            let token = try await access.token(insteadOf: last.withLock { $0 }.map { "t\($0)" }) { body in
                let at = Int64(try Wire.decode([String: JSON].self, from: body)["at"]!.number!)
                guard abs(at - now) < 300_000, at > last.withLock({ $0 }) ?? 0 else {
                    throw APIError(code: .clock, message: "", status: 400, now: now)
                }
                last.withLock { $0 = at }
                return Data("{\"token\": \"t\(at)\"}".utf8)
            }
            #expect(token == last.withLock { $0 }.map { "t\($0)" })
        }
    }
}
