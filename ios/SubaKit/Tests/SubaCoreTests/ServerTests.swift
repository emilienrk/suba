import Foundation
import GRDB
import SubaTesting
import Synchronization
import Testing
@testable import SubaCore

/// Against the real server and its fake agents.
@MainActor @Suite(.serialized) struct ServerTests {
    private static let repository = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }

    private func launch() async throws -> LaunchedServer {
        try await LaunchedServer(repository: Self.repository.appending(path: "server"))
    }

    private func pair(_ server: TrialServer, port: UInt16? = nil) async throws -> Credentials {
        try await API.pair(#require(PairingLink(server.link(port: port))), name: "Test")
    }

    private func client(_ credentials: Credentials, folder: URL) throws -> Client {
        try Client(api: API(credentials, shelf: .none), store: Store(folder: folder), folder: folder, shared: nil, background: .default)
    }

    private func until(_ what: Comment, seconds: Double = 20, _ condition: () async throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while try await !condition() {
            try #require(ContinuousClock.now < end, what)
            try await Task.sleep(for: .milliseconds(30))
        }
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
    @Test func randomCuts() async throws {
        let launched = try await launch(), server = launched.server, proxy = try await Proxy(to: server.port)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try client(await pair(server, port: proxy.port), folder: folder)
        let other = API(try await pair(server), shelf: .none)
        proxy.cutConnections(after: 6_000)
        client.resume()

        let mine = newID()
        var shared = (0..<4).map { _ in newID() }, written: [String] = []
        let end = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < end {
            let conversation = shared.randomElement()!
            switch Int.random(in: 0..<20) {
            case 0..<4:
                written.append("SAY mine \(written.count)")
                try client.send(OutgoingMessage(text: written.last!), to: mine)
            case 4..<6:
                try client.send(OutgoingMessage(text: "SAY from here"), to: conversation)
            case 6..<9:
                _ = try? await other.sendIncognito(OutgoingMessage(text: "SAY from there"), to: conversation)
            case 9..<11:
                let list = #"TOOL show {"type": "checklist", "title": "t", "items": ["a", "b", "c"]}"#
                _ = try? await other.sendIncognito(OutgoingMessage(text: list), to: conversation)
            case 11..<13:
                let thread = try client.store.thread(conversation)
                for block in try client.store.messages(thread.messages.map(\.id)).flatMap(\.blocks) where Bool.random() {
                    client.answer(block.id, in: conversation, .done([Int.random(in: 0..<3)]))
                }
            case 13: client.change([conversation], ConversationChanges(title: "Titre \(Int.random(in: 0..<99))", pinned: Bool.random()))
            case 14:
                if let last = try client.store.thread(conversation).messages.last { client.markRead(conversation, through: last.position) }
            case 15:
                let messages = try client.store.thread(conversation).messages
                if messages.count > 4 { try? await other.goBack(to: messages[messages.count - 3].id, through: messages[messages.count - 1].id) }
            case 16:
                try? await other.deleteConversations([conversation])
                shared = shared.filter { $0 != conversation } + [newID()]
            case 17: proxy.cut()
            case 18:
                proxy.close()
                try await Task.sleep(for: .milliseconds(.random(in: 100...900)))
                try await proxy.open()
            default: try await Task.sleep(for: .milliseconds(.random(in: 50...600)))
            }
            try await Task.sleep(for: .milliseconds(.random(in: 5...120)))
        }
        proxy.cutConnections(after: nil)
        proxy.cut()

        let database = try DatabaseQueue(path: server.database.path(percentEncoded: false))
        try await until("everything has left and arrived", seconds: 60) {
            let (busy, revision) = try await database.read { db in
                (try Int.fetchOne(db, sql: "SELECT count(*) FROM messages WHERE status IN ('waiting', 'queued', 'running')")!,
                 try Int.fetchOne(db, sql: "SELECT rev FROM clock")!)
            }
            return try busy == 0 && client.store.waitingConversations().isEmpty && client.store.place()?.revision == revision
                && client.store.unfilled(among: 100).isEmpty
        }
        try await compare(client, with: other)
        let received = try await database.read { db in
            try String.fetchAll(db, sql: "SELECT text FROM messages WHERE conversation_id = ? AND role = 'user' ORDER BY position",
                                arguments: [mine])
        }
        #expect(received == written && !written.isEmpty)
        #expect(proxy.accepted > 20)
        await client.close()
    }

    private func compare(_ client: Client, with api: API) async throws {
        let store = client.store
        func objects(_ sql: String) async throws -> [String: NSDictionary] {
            let rows = try await store.database.read { try String.fetchAll($0, sql: sql) }
            return try index(rows.map { try JSONSerialization.object(Data($0.utf8)) })
        }
        func index(_ objects: [JSONObject]) -> [String: NSDictionary] {
            Dictionary(uniqueKeysWithValues: objects.map { object in
                var object = object
                object["seen_at"] = nil  // it moves without a word at each token
                return (object["id"] as! String, object as NSDictionary)
            })
        }
        let everything = try JSONSerialization.object(await api.bootstrap())
        for table in ["agents", "tasks", "devices", "conversations"] {
            let expected = index(everything[table] as! [JSONObject]), found = try await objects("SELECT json FROM \(table)")
            #expect(found == expected, "\(table)")
        }
        let edited = try await store.database.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM conversations WHERE edited IS NOT NULL") }
        #expect(edited == 0)

        for conversation in (everything["conversations"] as! [JSONObject]).map({ $0["id"] as! String }) {
            var all: [JSONObject] = [], before: Int?
            repeat {
                let page = try JSONSerialization.object(await api.messages(conversation, before: before))["messages"] as! [JSONObject]
                all = page + all
                before = page.isEmpty ? nil : page[0]["position"] as? Int
            } while before != nil
            func here() async throws -> [String: NSDictionary] {
                try await objects("SELECT json FROM messages WHERE conversation_id = '\(conversation)'")
            }
            // The last ones, without a hole. Going up then brings all the others.
            let found = try await here()
            #expect(!found.isEmpty && found == index(all.suffix(found.count)), "the end of \(conversation)")
            while try await client.sync.loadOlder(conversation) {}
            #expect(try await here() == index(all), "the whole of \(conversation)")
        }
    }

    /// The connection says nothing any more, without being cut.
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
