import Foundation
import GRDB
import Testing
@testable import SubaCore

/// Objects as the server writes them.
enum Wrote {
    static func conversation(_ id: String, rev: Int = 1, _ more: JSONObject = [:]) -> JSONObject {
        ["id": id, "rev": rev, "agent": "assistant", "backend": NSNull(), "model": NSNull(), "effort": NSNull(), "title": "Titre \(id)",
         "origin": "app", "parent": NSNull(), "pinned": false, "locked": false, "archived": false, "created_at": 100.5,
         "active_at": 200.25 + Double(rev), "read_through": 0, "preview": "", "unread": 0].merging(more) { $1 }
    }

    static func message(_ id: String, _ position: Int, in conversation: String = "c", rev: Int = 1, _ more: JSONObject = [:]) -> JSONObject {
        ["id": id, "rev": rev, "conversation": conversation, "position": position, "role": position % 2 == 1 ? "user" : "agent",
         "kind": "chat", "status": "done", "text": "Message \(id)", "created_at": 300.5, "files": [], "blocks": []].merging(more) { $1 }
    }

    static func data(_ object: JSONObject) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    static func everything(rev: Int = 1, epoch: String = "e", _ conversations: [JSONObject]) -> Data {
        data(["epoch": epoch, "rev": rev, "conversations": conversations, "settings": ["archive_after_days": 30], "tasks": [], "devices": [],
              "agents": [["id": "assistant", "rev": 1, "position": 1, "name": "Assistant", "description": "", "avatar": [:], "backend": "claude",
                          "models": [:], "effort": NSNull(), "folder": NSNull(), "voice": NSNull(), "terminal": true, "web": true,
                          "memory": true, "phone": false, "autonomous": false, "secrets": [], "mcp_servers": NSNull()]]])
    }
}

extension Store {
    /// A change, from its objects.
    @discardableResult
    func apply(_ change: JSONObject, _ revision: Int) async throws -> Applied {
        try await apply(change: Wrote.data(change), revision: revision)
    }

    func ids(_ conversation: String = "c") throws -> [String] {
        try thread(conversation).messages.map(\.id)
    }

    /// Asks for a page, as `Sync` does.
    @discardableResult
    func add(_ messages: [JSONObject], to conversation: String = "c") async throws -> Int? {
        try await add(page: Wrote.data(["messages": messages]), to: conversation, since: #require(mark(conversation)))
    }
}

@Suite struct StoreTests {
    private func store(_ conversations: [JSONObject] = [Wrote.conversation("c")]) async throws -> Store {
        let store = try Store()
        try await store.restart(from: Wrote.everything(conversations))
        return store
    }

    // MARK: What comes from the server

    /// An older server does not say the folder of a file.
    @Test func theFolderOfAFile() async throws {
        let store = try await store()
        func file(_ id: String, _ more: JSONObject = [:]) -> JSONObject {
            ["id": id, "kind": "document", "name": "a.txt", "mime": "text/plain", "size": 1, "info": [String: Any](), "complete": true,
             "created_at": 300].merging(more) { $1 }
        }
        let files = [file("a", ["folder": "Frais"]), file("b", ["folder": NSNull()]), file("c")]
        try await store.add([Wrote.message("m", 2, ["files": files])])
        #expect(try store.messages(["m"]).first?.files.map(\.folder) == ["Frais", nil, nil])
    }

    @Test func whatIsDeletedGoesFirst() async throws {
        let store = try await store()
        try await store.add([Wrote.message("a", 1), Wrote.message("b", 2)])
        try await store.apply(["deleted": [["kind": "conversation", "id": "c"], ["kind": "message", "id": "b"]],
                               "conversations": [Wrote.conversation("c", rev: 2)], "messages": [Wrote.message("b", 1, rev: 2)]], 2)
        #expect(try store.ids() == ["b"])
        #expect(try store.place() == .init(epoch: "e", revision: 2))
    }

    @Test func aRunStaysUnbroken() async throws {
        let store = try await store()
        // Nothing is here yet: a message alone would leave a hole behind it.
        #expect(try await store.apply(["messages": [Wrote.message("m9", 9, rev: 2)]], 2).unfilled == ["c"])
        #expect(try store.ids() == [] && store.unfilled(among: 30) == ["c"])
        try await store.add((5...9).map { Wrote.message("m\($0)", $0) })
        // Older than the beginning: it comes with its page.
        try await store.apply(["messages": [Wrote.message("m2", 2, rev: 3), Wrote.message("m10", 10, rev: 3)]], 3)
        #expect(try store.ids() == ["m5", "m6", "m7", "m8", "m9", "m10"])
        try await store.add((1...4).map { Wrote.message("m\($0)", $0) })
        #expect(try store.ids().first == "m1" && store.ids().count == 10 && store.unfilled(among: 30) == [])
    }

    /// All its messages come with it.
    @Test func aNewConversationIsWhole() async throws {
        let store = try await store([])
        let applied = try await store.apply(["conversations": [Wrote.conversation("new", rev: 2)], "messages": [
            Wrote.message("a", 1, in: "new", rev: 2), Wrote.message("b", 2, in: "new", rev: 2, ["status": "running"]),
        ]], 2)
        #expect(applied == .init(settled: ["a"]))
        #expect(try store.thread("new").isFilled && store.ids("new") == ["a", "b"])
        #expect(try store.conversations(.all).map(\.isAtWork) == [true])
    }

    /// It left the server before the last change: it may not know it.
    @Test func aPageThatIsLateIsRefused() async throws {
        let store = try await store(), mark = try #require(try store.mark("c"))
        try await store.apply(["messages": [Wrote.message("a", 1, rev: 2)]], 2)
        #expect(try await store.add(page: Wrote.data(["messages": []]), to: "c", since: mark) == nil)
        #expect(try await store.add([Wrote.message("a", 1, rev: 2)]) == 1)
    }

    @Test func anOlderVersionNeverWins() async throws {
        let store = try await store()
        try await store.add([Wrote.message("a", 1, rev: 5, ["text": "new"])])
        try await store.add([Wrote.message("a", 1, rev: 3, ["text": "old"])])
        #expect(try store.messages(["a"]).map(\.text) == ["new"])
    }

    @Test func startingAgainKeepsWhatTheServerDoesNotHave() async throws {
        let store = try await store([Wrote.conversation("c"), Wrote.conversation("gone")])
        try await store.add([Wrote.message("a", 1)])
        try store.send(OutgoingMessage(id: "m", text: "Premier mot"), to: "mine")
        try store.keep(draft: "à finir", of: "c")
        try await store.restart(from: Wrote.everything(rev: 40, epoch: "other", [Wrote.conversation("c", rev: 12)]))
        #expect(try store.conversations(.all).map(\.id) == ["mine", "c"])
        #expect(try store.thread("mine").pending.map(\.message.text) == ["Premier mot"] && store.thread("mine").isFilled)
        #expect(try store.ids() == ["a"] && !store.thread("c").isFilled)  // to be read until its page comes
        #expect(try store.draft("c") == "à finir")
        try await store.add([Wrote.message("b", 1, rev: 12)])
        #expect(try store.ids() == ["b"])
    }

    @Test func aCopyOfAnotherShapeIsThrownAway() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = try Store(folder: folder)
        try await store.restart(from: Wrote.everything([Wrote.conversation("c")]))
        try store.send(OutgoingMessage(id: "m", text: "Pas encore parti"), to: "c")
        try store.keep(draft: "Brouillon", of: "c")
        try await store.database.write { try $0.execute(sql: "INSERT INTO uploads VALUES ('f', 0, 'part', NULL, 0); PRAGMA user_version = 7") }
        store.close()
        store = try Store(folder: folder)
        #expect(try store.place() == nil && store.catalog().agents.isEmpty)
        #expect(try store.thread("c").pending.map(\.message.text) == ["Pas encore parti"])
        #expect(try store.draft("c") == "Brouillon")
        #expect(try await store.database.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM uploads") } == 1)
        let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func aBrokenFileIsReplaced() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 8_192).write(to: folder.appending(path: "suba.db"))
        #expect(try Store(folder: folder).place() == nil)
    }

    /// Accepted, then erased by another device, before the answer to our request is read: it must not come back.
    @Test func aLateAnswerBringsNothingBack() async throws {
        let store = try await store()
        try await store.add([Wrote.message("a", 1)])
        try store.send(OutgoingMessage(id: "m", text: "Salut"), to: "c")
        let leaving = try #require(try store.next(in: "c"))
        try await store.apply(["messages": [Wrote.message("m", 2, rev: 2)], "conversations": [Wrote.conversation("c", rev: 2)]], 2)
        try await store.apply(["deleted": [["kind": "message", "id": "m"]], "conversations": [Wrote.conversation("c", rev: 3)]], 3)
        try await store.acknowledge(leaving, Wrote.data(Wrote.message("m", 2, rev: 2)))
        #expect(try store.ids() == ["a"] && store.thread("c").pending.isEmpty)
    }

    /// The answer to a message says more than the stream: the copy has to be the same, whichever comes first.
    @Test(arguments: [true, false]) func theCopyIsWhatTheStreamSays(streamFirst: Bool) async throws {
        let store = try await store()
        try await store.add([])
        try store.send(OutgoingMessage(id: "m", text: "Salut"), to: "c")
        let leaving = try #require(try store.next(in: "c")), message = Wrote.message("m", 1, rev: 2)
        let answer = Wrote.data(message.merging(["uploads": []]) { $1 })
        if streamFirst { try await store.apply(["messages": [message], "conversations": [Wrote.conversation("c", rev: 2)]], 2) }
        try await store.acknowledge(leaving, answer)
        let kept = try await store.database.read { try String.fetchOne($0, sql: "SELECT json FROM messages WHERE id = 'm'") }
        #expect(try kept == JSONSerialization.text(message))
    }

    /// The same with the whole conversation, which came and went while the stream was cut.
    @Test func aLateAnswerDoesNotMakeAConversation() async throws {
        let store = try await store([])
        try store.send(OutgoingMessage(id: "m", text: "Salut"), to: "new")
        let leaving = try #require(try store.next(in: "new"))
        try await store.apply(["deleted": [["kind": "conversation", "id": "new"]]], 4)
        try await store.acknowledge(leaving, Wrote.data(Wrote.message("m", 1, in: "new", rev: 2)))
        #expect(try store.conversations(.all).isEmpty && store.next(in: "new") == nil)
    }

    /// All that was here is erased, and older messages are left on the server: they have to be asked for.
    @Test func anEmptiedRunIsFilledAgain() async throws {
        let store = try await store()
        try await store.add([Wrote.message("m5", 5), Wrote.message("m6", 6)])
        let applied = try await store.apply(["deleted": [["kind": "message", "id": "m5"], ["kind": "message", "id": "m6"]],
                                             "conversations": [Wrote.conversation("c", rev: 2)]], 2)
        #expect(applied.unfilled == ["c"] && applied.hasDeleted)
        #expect(try !store.thread("c").isFilled)
    }

    /// Its message stays, and the copies of its content go, even when that message is not here.
    @Test func aDeletedFileLeavesItsMessage() async throws {
        let store = try await store()
        func file(_ id: String, _ more: JSONObject) -> JSONObject {
            ["id": id, "kind": "image", "name": "\(id).png", "mime": "image/png", "size": 1, "info": [:], "complete": true, "created_at": 1]
                .merging(more) { $1 }
        }
        try await store.add([Wrote.message("m5", 5, ["files": [file("a", [:]), file("b", ["deleted": false])]])])
        let applied = try await store.apply(["messages": [
            Wrote.message("m1", 1, rev: 2, ["files": [file("old", ["deleted": true])]]),
            Wrote.message("m5", 5, rev: 2, ["files": [file("a", ["deleted": true]), file("b", ["deleted": false])]]),
        ]], 2)
        #expect(applied.files == ["old", "a"] && !applied.hasDeleted)
        #expect(try store.messages(["m5"]).flatMap(\.files).map(\.isDeleted) == [true, false])
    }

    // MARK: What the user does

    @Test func whatIsDoneShowsAtOnce() async throws {
        let store = try await store([Wrote.conversation("c", rev: 3, ["unread": 2]), Wrote.conversation("d", rev: 9)])
        try store.change(["c"], ConversationChanges(title: "Nouveau", pinned: true))
        try store.markRead("c", through: 4)
        var row = try store.conversations(.all)[0].conversation
        #expect(row.id == "c" && row.title == "Nouveau" && row.unread == 0 && row.pinned)
        // A change that knows nothing of it does not undo it.
        try await store.apply(["conversations": [Wrote.conversation("c", rev: 10, ["preview": "Autre", "unread": 2])]], 10)
        row = try store.conversations(.all)[0].conversation
        #expect(row.title == "Nouveau" && row.preview == "Autre" && row.unread == 0)
        // Neither does the server's answer, until the change that comes with it.
        while let item = try store.next(in: "c") { try await store.acknowledge(item, Data("{}".utf8)) }
        #expect(try store.conversation("c")?.title == "Nouveau")
        let last = Wrote.conversation("c", rev: 11, ["title": "Nouveau", "pinned": true, "read_through": 4])
        try await store.apply(["conversations": [last]], 11)
        #expect(try await store.database.read { try String.fetchOne($0, sql: "SELECT edited FROM conversations WHERE id = 'c'") } == nil)
    }

    @Test func aRefusalUndoesIt() async throws {
        let store = try await store()
        try store.change(["c"], ConversationChanges(archived: true))
        #expect(try store.conversations(.all).isEmpty && store.conversations(.archived).count == 1)
        try await store.refuse(#require(try store.next(in: "c")), nil)
        #expect(try store.conversations(.all).count == 1)
    }

    /// The last answer wins, even over one that is on its way.
    @Test func onlyTheLastAnswerOfABlockIsLeft() async throws {
        let store = try await store()
        try store.answer("b", in: "c", .done([0]))
        let leaving = try #require(try store.next(in: "c"))
        try store.answer("b", in: "c", .done([0, 1]))
        try await store.acknowledge(leaving, Wrote.data(Wrote.message("a", 1)))
        #expect(try store.thread("c").answers == ["b": .init(answer: .done([0, 1]))])
    }

    /// Refused, it says so, until it is sent again or given up.
    @Test func aRefusedAnswerSaysSo() async throws {
        let store = try await store()
        try store.answer("b", in: "c", .option(3))
        let item = try #require(try store.next(in: "c"))
        try await store.refuse(item, "invalid")
        #expect(try store.thread("c").answers == ["b": .init(answer: .option(3), error: "invalid")] && store.next(in: "c") == nil)
        try store.retry(OutboxItem.id(ofBlock: "b"))
        #expect(try store.thread("c").answers == ["b": .init(answer: .option(3))] && store.next(in: "c")?.id == item.id)
        try await store.refuse(item, "invalid")
        // Another answer takes the place of the refused one.
        try store.answer("b", in: "c", .option(1))
        #expect(try store.thread("c").answers == ["b": .init(answer: .option(1))])
        try store.discard(OutboxItem.id(ofBlock: "b"))
        #expect(try store.thread("c").answers.isEmpty && store.next(in: "c") == nil && store.conversation("c") != nil)
    }

    @Test func aMessageIsShownOnce() async throws {
        let store = try await store()
        try await store.add([])
        try store.send(OutgoingMessage(id: "m", text: "Salut"), to: "c")
        #expect(try store.thread("c").pending.count == 1 && store.conversation("c")?.preview == "Salut")
        // The stream may be faster than the answer to our request.
        try await store.apply(["messages": [Wrote.message("m", 1, rev: 2)], "conversations": [Wrote.conversation("c", rev: 2)]], 2)
        #expect(try store.thread("c").pending.isEmpty && store.ids() == ["m"])
        try await store.acknowledge(#require(try store.next(in: "c")), Wrote.data(Wrote.message("m", 1, rev: 2)))
        #expect(try store.next(in: "c") == nil && store.ids() == ["m"])
    }

    @Test func aNewConversationGoesWithItsOnlyMessage() async throws {
        let store = try await store([])
        try store.send(OutgoingMessage(id: "m", text: "Bonjour"), to: "new")
        try await store.refuse(#require(try store.next(in: "new")), "invalid")
        #expect(try store.conversations(.all).map(\.isRefused) == [true] && store.next(in: "new") == nil)
        try store.retry("m")
        #expect(try store.next(in: "new")?.id == "m")
        try store.discard("m")
        #expect(try store.conversations(.all).isEmpty)
    }

    /// Erased from another device while something waited here for it.
    @Test func aMessageOutlivesItsConversation() async throws {
        let store = try await store()
        try await store.add([Wrote.message("a", 1)])
        try store.send(OutgoingMessage(id: "m", text: "Encore là"), to: "c")
        try store.markRead("c", through: 1)
        try await store.apply(["deleted": [["kind": "conversation", "id": "c"]]], 2)
        let thread = try store.thread("c")
        #expect(thread.messages.isEmpty && thread.pending.map(\.message.agent) == ["assistant"] && thread.conversation?.rev == 0)
        try await store.acknowledge(#require(try store.next(in: "c")), Wrote.data(Wrote.message("m", 1, rev: 3)))
        #expect(try store.next(in: "c") == nil && store.ids() == ["m"])
    }

    // MARK: Search

    @Test func search() async throws {
        let store = try await store([
            Wrote.conversation("c", ["title": "Vélo cargo"]), Wrote.conversation("l", ["title": "Vélos cachés", "locked": true]),
        ])
        try await store.add([Wrote.message("a", 1, ["text": "Compare les VÉLOS longtail, stp"]), Wrote.message("b", 2, ["text": "Oui."])])
        try await store.add([Wrote.message("s", 1, in: "l", ["text": "un velo secret"])], to: "l")
        let found = try store.search("velo")
        #expect(Set(found.prefix(2).map(\.id)) == ["c", "l"] && Set(found.suffix(2).map(\.id)) == ["a", "s"])
        #expect(found.first { $0.id == "a" }?.extract.contains("VÉLOS") == true)
        #expect(found.first { $0.id == "s" }?.extract == "")
        #expect(try store.search("long vel").map(\.id) == ["a"])
        #expect(try store.search("\"*(").isEmpty && store.search("velo", agent: "coach").isEmpty)
        let inside = try store.search("velo", in: "l")
        #expect(inside.map(\.id) == ["s"] && inside.first?.extract == "un velo secret")
        try await store.apply(["messages": [Wrote.message("a", 1, rev: 2, ["text": "Autre chose"])]], 2)
        #expect(try store.search("longtail").isEmpty)
        // Of a message and its copies, one is enough, and the original goes first. In a conversation, it is its own.
        try await store.add([Wrote.message("b2", 2, in: "l", ["text": "Oui.", "source": "b"])], to: "l")
        #expect(try store.search("oui").map(\.id) == ["b"] && store.search("oui", in: "l").map(\.id) == ["b2"])
    }
}

@Suite struct RewindTests {
    /// Two questions for one answer, then another turn, and a question that waits.
    private let shown: [Message] = [
        question("q1", 1, "a1"), question("q2", 2, "a1"), Message(id: "a1", position: 3, role: .agent, text: "Oui."),
        question("q3", 4, "a3"), Message(id: "a3", position: 5, role: .agent, text: "Non."), question("q4", 6, nil),
    ]

    private static func question(_ id: String, _ position: Int, _ turn: String?) -> Message {
        var message = Message(id: id, position: position, role: .user, text: "Question \(id)")
        message.turn = turn
        return message
    }

    private func rewind(to id: String, in shown: [Message]? = nil) throws -> Rewind? {
        Rewind(to: try #require(self.shown.first { $0.id == id }), in: shown ?? self.shown)
    }

    @Test func anAnswerStays() throws {
        let rewind = try #require(try rewind(to: "a1"))
        #expect(rewind.first == "q3" && rewind.through == "q4" && rewind.gone == ["q3", "a3", "q4"] && rewind.text == "")
        #expect(try self.rewind(to: "a3", in: shown.dropLast()) == nil)
    }

    @Test func aQuestionGoesToTheField() throws {
        let rewind = try #require(try rewind(to: "q3"))
        #expect(rewind.first == "q3" && rewind.gone == ["q3", "a3", "q4"] && rewind.text == "Question q3")
        #expect(try self.rewind(to: "q4")?.gone == ["q4"])
    }

    /// The server erases an answer with all its questions: what the user wrote before the chosen one is not lost.
    @Test func theQuestionsOfAnAnswerGoTogether() throws {
        let rewind = try #require(try rewind(to: "q2"))
        #expect(rewind.first == "q2" && rewind.gone.count == 6 && rewind.text == "Question q1\n\nQuestion q2")
    }

    @Test func whatANeutralAgentBeginsWithStays() throws {
        var opening = Self.question("o", 1, "a1")
        (opening.text, opening.opening) = ("", true)
        let shown = [opening] + shown.prefix(3).dropFirst()
        let rewind = try #require(try rewind(to: "q2", in: shown))
        #expect(rewind.first == "q2" && rewind.gone == ["q2", "a1"] && rewind.text == "Question q2")
    }

    /// Each run of a task may have its own, and the first one is that of the answer that stays.
    @Test func whatALaterRunBeganWithGoes() throws {
        func opening(_ id: String, _ position: Int) -> Message {
            var message = Self.question(id, position, nil)
            (message.text, message.opening) = ("", true)
            return message
        }
        let first = Message(id: "r1", position: 2, role: .agent, text: "Un.")
        let shown = [opening("o1", 1), first, opening("o2", 3), Message(id: "r2", position: 4, role: .agent, text: "Deux.")]
        let rewind = try #require(Rewind(to: first, in: shown))
        #expect(rewind.first == "r2" && rewind.gone == ["o2", "r2"])
    }
}

@Suite struct TidyingTests {
    @Test func theAutomaticOnesApart() async throws {
        let store = try Store()
        try await store.restart(from: Wrote.everything([
            Wrote.conversation("mine"), Wrote.conversation("task", ["origin": "task"]), Wrote.conversation("hook", ["origin": "webhook:ci"]),
            Wrote.conversation("old", ["origin": "task", "archived": true]),
        ]))
        func ids(_ filter: ConversationFilter) throws -> Set<String> { Set(try store.conversations(filter).map(\.id)) }
        #expect(try ids(.all) == ["mine", "task", "hook"])
        #expect(try ids(.personal) == ["mine"])
        #expect(try ids(.automatic) == ["task", "hook"])
        #expect(try ids(.archived) == ["old"])
    }

    /// Not even in the journal, where the words that were corrected are too.
    @Test func nothingStaysOfADraft() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try Store(folder: folder)
        func isOnDisk(_ word: String) throws -> Bool {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).contains {
                try Data(contentsOf: $0).range(of: Data(word.utf8)) != nil
            }
        }
        try store.keep(draft: "pamplemousse", of: "c")
        try store.keep(draft: "mirabelle", of: "c")
        #expect(try isOnDisk("pamplemousse") && isOnDisk("mirabelle"))
        try store.forget(draft: "c")
        #expect(try !isOnDisk("pamplemousse") && !isOnDisk("mirabelle"))
        #expect(try store.draft("c").isEmpty)
    }

    private func run(_ id: String, _ day: Double, _ more: JSONObject = [:]) -> JSONObject {
        Wrote.conversation(id, ["origin": "task", "task": "t", "created_at": day, "active_at": day].merging(more) { $1 })
    }

    @Test func theRunsOfATaskShareALine() async throws {
        let store = try Store()
        try await store.restart(from: Wrote.everything([
            run("mon", 1, ["unread": 1, "pinned": true]), run("tue", 2, ["unread": 2]), run("wed", 3), run("old", 0, ["unread": 4, "archived": true]),
            Wrote.conversation("hook", ["origin": "webhook:ci", "active_at": 9]), Wrote.conversation("mine", ["active_at": 8]),
        ]))
        let lines = try store.conversations(.automatic)
        #expect(lines.map(\.id) == ["wed", "hook"])
        #expect(lines[0].others == ["tue", "mon"] && lines[0].conversation.unread == 3 && lines[0].conversation.pinned)
        #expect(try store.conversations(.all).map(\.id) == ["wed", "hook", "mine"])
        #expect(try store.conversations(.archived).map(\.id) == ["old"])
    }

    /// Writing in an old run does not move it, nor does pinning it.
    @Test func theRunsOfATask() async throws {
        let store = try Store()
        try await store.restart(from: Wrote.everything([
            run("mon", 1, ["pinned": true, "active_at": 9]), run("tue", 2), run("wed", 3), run("old", 0, ["archived": true]),
            Wrote.conversation("other", ["task": "u"]), Wrote.conversation("mine"),
        ]))
        #expect(try store.conversations(.runs(of: "t")).map(\.id) == ["wed", "tue", "mon", "old"])
        try store.change(["wed"], ConversationChanges(archived: true))
        #expect(try store.conversations(.runs(of: "t")).map(\.id) == ["tue", "mon", "wed", "old"])
        #expect(try store.conversations(.automatic).first?.id == "mon")
    }

    @Test func theTasksToRead() async throws {
        func task(_ id: String, _ conversation: String, runs: Any) -> JSONObject { ["id": id, "conversation": conversation, "runs": runs] }
        let store = try Store()
        try await store.restart(from: Wrote.everything([
            run("mon", 1, ["unread": 1]), run("tue", 2), run("then", 1, ["task": "shares", "unread": 1]), run("now", 2, ["task": "shares"]),
            run("gone", 1, ["task": "quiet", "unread": 1, "archived": true]), Wrote.conversation("before", ["unread": 1]),
        ]))
        try await store.apply(["tasks": [
            task("t", "tue", runs: "apart"), task("shares", "now", runs: "together"), task("quiet", "gone", runs: "apart"),
            task("old server", "before", runs: NSNull()),
        ]], 2)
        let unread = try await store.database.read(Store.unreadTasks)
        #expect(unread == ["t", "old server"])
    }

    /// A message that was refused, or that waits, must not make it again.
    @Test func nothingBringsBackADeletedConversation() async throws {
        let store = try Store()
        try await store.restart(from: Wrote.everything([Wrote.conversation("c"), Wrote.conversation("other")]))
        try store.send(OutgoingMessage(id: "waits", text: "pamplemousse"), to: "c")
        try store.send(OutgoingMessage(id: "new", text: "pamplemousse"), to: "unknown")
        try store.keep(draft: "pamplemousse", of: "c")
        try store.forget(["c", "unknown"])
        try await store.apply(["deleted": [["kind": "conversation", "id": "c"]]], 2)
        #expect(try store.conversations(.all).map(\.id) == ["other"])
        #expect(try store.waitingConversations().isEmpty)
        #expect(try store.draft("c").isEmpty)
        #expect(try store.search("pamplemousse").isEmpty)
    }
}
