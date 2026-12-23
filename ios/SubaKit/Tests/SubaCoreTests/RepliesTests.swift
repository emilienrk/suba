import Foundation
import GRDB
import SubaTesting
import Testing
@testable import SubaCore

/// Against the real server and its fake agents.
@MainActor @Suite(.serialized) struct RepliesTests {
    /// A server, an iPhone whose network can be cut, and another device.
    private struct Scene {
        let launched: LaunchedServer
        let proxy: Proxy
        let credentials: Credentials
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let other: API

        @MainActor init() async throws {
            let repository = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
            launched = try await LaunchedServer(repository: repository.appending(path: "server"))
            proxy = try await Proxy(to: launched.server.port)
            credentials = try await API.pair(#require(PairingLink(launched.server.link(port: proxy.port))), name: "iPhone")
            other = API(try await API.pair(#require(PairingLink(launched.server.link())), name: "Mac"), shelf: .none)
        }

        /// The app, started again if it was before.
        @MainActor func start() throws -> (Client, Replies) {
            let client = try Client(api: API(credentials, shelf: .none), store: Store(folder: folder), folder: folder, shared: nil,
                                    background: .default)
            client.resume()
            return (client, Replies(client, folder: folder))
        }

        func received(_ conversation: String) async throws -> [String] {
            let database = try DatabaseQueue(path: launched.server.database.path(percentEncoded: false))
            return try await database.read {
                try String.fetchAll($0, sql: "SELECT text FROM messages WHERE role = 'user' AND conversation_id = ? ORDER BY position",
                                    arguments: [conversation])
            }
        }
    }

    private static let question = #"TOOL ask_user {"question": "Je relance ?", "options": ["Maintenant", "Cette nuit"]}"#

    private func reaches(_ client: Client, _ what: Comment, _ condition: @escaping @Sendable (Store) -> Bool) async throws {
        try #require(await client.store.reaches(.seconds(20), condition), what)
    }

    /// The question of a conversation: its message and its block.
    private func asked(_ client: Client, _ conversation: String) async throws -> (message: String, block: String) {
        try await reaches(client, "the question") { (try? $0.turn(conversation))?.answer?.blocks.first?.open == true }
        let answer = try #require(try client.store.turn(conversation).answer)
        return (answer.id, answer.blocks[0].id)
    }

    @Test func aButtonThenTooLate() async throws {
        let scene = try await Scene(), (client, replies) = try scene.start()
        _ = try await scene.other.sendIncognito(OutgoingMessage(text: Self.question), to: "c")
        let (message, block) = try await asked(client, "c")
        #expect(await replies.answer(.option(1), to: block, of: message, in: "c") == .sent)
        try await reaches(client, "the end") { (try? $0.turn("c"))?.answer?.status == .done }
        #expect(try client.store.turn("c").answer?.text == "Cette nuit")
        #expect(await replies.answer(.option(0), to: block, of: message, in: "c") == .closed)
        #expect(try await scene.received("c").count == 1)

        // Words that come too late still reach the agent, once.
        #expect(await replies.answer(.text("SAY finalement non"), to: block, of: message, in: "c") == .sent)
        #expect(replies.later == .init())
        try await reaches(client, "the answer to these words") { (try? $0.turn("c"))?.answer?.text == "finalement non" }
        #expect(try await scene.received("c") == [Self.question, "SAY finalement non"])
        await client.close()
    }

    /// The network is off, the app is stopped, and another device answers meanwhile.
    @Test func wordsWrittenOffline() async throws {
        let scene = try await Scene()
        var (client, replies) = try scene.start()
        _ = try await scene.other.sendIncognito(OutgoingMessage(text: Self.question), to: "c")
        let (message, block) = try await asked(client, "c")
        scene.proxy.close()
        #expect(await replies.answer(.text("SAY plus tard"), to: block, of: message, in: "c") == .waiting("block-\(block)"))
        #expect(await replies.send("SAY bonjour", to: "new", agent: nil, id: "hello") == .waiting("hello"))
        await client.pause()  // as `wake` does at its end, before iOS stops the app
        await client.close()
        _ = try await scene.other.answer(block, .option(0))

        try await scene.proxy.open()
        (client, replies) = try scene.start()
        #expect(replies.later.texts[block]?.text == "SAY plus tard")
        let follower = Task { [client, replies] in for await _ in client.store.changes() { replies.settle() } }
        try await reaches(client, "both answers") { store in
            [("c", "plus tard"), ("new", "bonjour")].allSatisfy { (try? store.turn($0.0))?.answer?.text == $0.1 }
        }
        #expect(try await scene.received("c") == [Self.question, "SAY plus tard"])
        #expect(try await scene.received("new") == ["SAY bonjour"])
        #expect(replies.later == .init())
        follower.cancel()
        await client.close()
    }

    /// The notification came first: this iPhone does not have the message yet.
    @Test func readBeforeItIsHere() async throws {
        let scene = try await Scene(), (client, replies) = try scene.start()
        try await reaches(client, "the first connection") { (try? $0.place()) != .some(nil) }
        await client.pause()
        _ = try await scene.other.sendIncognito(OutgoingMessage(text: "SAY bonjour"), to: "c")
        let database = try DatabaseQueue(path: scene.launched.server.database.path(percentEncoded: false))
        var message: String?
        for _ in 0..<200 where message == nil {
            try await Task.sleep(for: .milliseconds(30))
            message = try await database.read { try String.fetchOne($0, sql: "SELECT id FROM messages WHERE role = 'agent' AND status = 'done'") }
        }
        let answer = try #require(message)
        async let reading: Void = replies.markRead(answer, in: "c")
        try await Task.sleep(for: .milliseconds(100))
        #expect(replies.later.reads == [answer: "c"])
        client.resume()
        await reading
        #expect(try client.store.unread() == 0 && client.store.fate(of: "read-c") == .sent && replies.later == .init())
        await client.close()
    }

    /// A notification of more than 4096 bytes never arrives, so its words are cut: what is done comes from the server.
    @Test func theWholeRequest() async throws {
        let scene = try await Scene(), (client, replies) = try scene.start(), notes = String(repeating: "ordre du jour, ", count: 300)
        var changes = AgentChanges()
        changes.phone = true
        try await scene.other.changeAgent("assistant", changes)
        let asked = #"TOOL iphone {"action": "add_event", "title": "Réunion", "start": "2026-12-24T18:00", "notes": "\#(notes)"}"#
        _ = try await scene.other.sendIncognito(OutgoingMessage(text: asked), to: "c")
        let (message, block) = try await self.asked(client, "c")
        #expect(try await replies.request(block, of: message, in: "c").notes == notes)
        #expect(try await replies.request(block, of: "not here yet", in: "c").notes == notes)
        _ = try await client.api.answer(block, .refused)
        await #expect { try await replies.request(block, of: message, in: "c") } throws: { ($0 as? APIError)?.code == .conflict }
        scene.proxy.close()
        await #expect(throws: URLError.self) { try await replies.request(block, of: message, in: "c") }
        await client.close()
    }

    @Test func stopTheRightOne() async throws {
        let scene = try await Scene(), (client, replies) = try scene.start()
        for conversation in ["one", "two"] { try client.send(OutgoingMessage(text: "HOLD \(conversation)"), to: conversation) }
        try await reaches(client, "both at work") { store in ["one", "two"].allSatisfy { (try? store.turn($0))?.answer?.status == .running } }
        #expect(try await replies.stop("one")?.status == .stopped)
        #expect(try client.store.turn("two").answer?.status == .running)
        try scene.launched.server.release("two")
        try await reaches(client, "the other one ends") { (try? $0.turn("two"))?.answer?.status == .done }
        await client.close()
    }
}
