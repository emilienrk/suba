import Foundation
import SubaTesting
import Testing
@testable import SubaCore

/// What the widget shows of what waits for the user.
@Suite struct GlanceTests {
    private static let sent = #"""
        {"questions": {"count": 3, "first": [
            {"conversation": "velos", "title": "Compare les vélos", "agent": "veille", "message": "a1", "block": "b1", "type": "question",
             "text": "Je relance quand ?", "options": ["Maintenant", "Cette nuit"]},
            {"conversation": "menage", "title": "Ménage", "agent": "assistant", "message": "a2", "block": "b2", "type": "approval"}]},
         "work": {"count": 1, "first": [{"conversation": "photos", "title": "Photos", "agent": "assistant", "at": 1798131600.5}]},
         "unread": {"count": 2, "first": [
            {"conversation": "menage", "title": "Ménage", "agent": "assistant", "at": 1798131500},
            {"conversation": "factures", "title": "Factures", "agent": "assistant", "at": 1798131400}]}}
        """#

    private func question(_ options: [String]?, _ type: Glance.Question.Kind = .question, in conversation: String = "c") -> Glance.Question {
        .init(conversation: conversation, title: "", agent: "assistant", message: "a", block: "b", type: type, text: "Quand ?", options: options)
    }

    private func subject(_ conversation: String) -> Glance.Subject {
        .init(conversation: conversation, title: conversation, agent: "assistant", at: Date(timeIntervalSince1970: 100))
    }

    @Test func whatTheServerSends() throws {
        let glance: Glance = try Wire.decode(from: Data(Self.sent.utf8))
        #expect(glance.questions.count == 3 && glance.questions.first.map(\.type) == [.question, .approval])
        #expect(glance.work.first.first?.at == Date(timeIntervalSince1970: 1_798_131_600.5) && !glance.isQuiet)
        #expect(glance.lines(9).map(\.conversation) == ["velos", "menage", "photos", "factures"])  // each one once
        #expect(glance.lines(2).map(\.conversation) == ["velos", "menage"])
        let hidden: Glance = try Wire.decode(from: Data(
            #"{"questions": {"count": 1, "first": []}, "work": {"count": 0, "first": []}, "unread": {"count": 2, "first": []}}"#.utf8))
        #expect(hidden.lines(9).isEmpty && !hidden.isQuiet && hidden.questions.count == 1)
        let newer: Glance.Question = try Wire.decode(from: Data(
            #"{"conversation": "c", "title": "", "agent": "a", "message": "m", "block": "b", "type": "poll", "text": "?", "options": ["a"]}"#.utf8))
        #expect(newer.type == .unknown && newer.choices.isEmpty && newer.hasMore)
    }

    /// Nobody chooses what they cannot read whole.
    @Test func whatCanBeChosenFromTheWidget() {
        #expect(question(["Oui", "Non", "Plus tard"]).choices == ["Oui", "Non", "Plus tard"] && !question(["Oui", "Non", "Plus tard"]).hasMore)
        #expect(question(["a", "b", "c", "d"]).choices == ["a", "b"] && question(["a", "b", "c", "d"]).hasMore)
        let long = String(repeating: "x", count: 30)
        #expect(question([long, "Non"]).choices == [long, "Non"])
        #expect(question([long, "Non", "Plus tard"]).choices.isEmpty && question([long, "Non", "Plus tard"]).hasMore)
        #expect(question([String(repeating: "x", count: 119) + "…"]).choices.isEmpty)  // the server cut it
        #expect(question([]).choices.isEmpty && question([]).hasMore)
        for type in [Glance.Question.Kind.approval, .phone] {
            #expect(question(["Oui"], type).choices.isEmpty && question(nil, type).hasMore)
        }
    }

    @Test func whereATouchLeads() {
        let list = URL(string: "suba://discussions")
        #expect(Glance(questions: .init([question([])]), work: .init([subject("a")])).link.absoluteString == "suba://conversation/c")
        #expect(Glance(questions: .init([question([]), question([])])).link == list)
        #expect(Glance(questions: .init([], count: 1), work: .init([subject("a")])).link == list)  // the one that is locked
        #expect(Glance(unread: .init([subject("a")])).link.absoluteString == "suba://conversation/a")
        #expect(Glance(work: .init([subject("a")]), unread: .init([subject("b")])).link == list)
        #expect(Glance().link == list)
    }

    /// What was locked, answered, read or put away here does not come back for lack of a connection.
    @Test func whatIsNotTrueAnyMore() async throws {
        let store = try Store()
        func asks(_ open: Bool) -> JSONObject {
            ["blocks": [["id": "b", "type": "question", "data": ["question": "Quand ?", "options": []], "state": [:], "open": open, "text": ""]]]
        }
        try await store.restart(from: Wrote.everything(["c", "a", "u"].map { Wrote.conversation($0, ["unread": 1]) } + [Wrote.conversation("sub", ["chief": "a"])]))
        try await store.add([Wrote.message("a", 2, asks(true))])
        let glance = Glance(questions: .init([question(["Oui"])], count: 2), work: .init([subject("a"), subject("sub")]), unread: .init([subject("u"), subject("new")]))
        func left(knowsAll: Bool = false) throws -> Glance { try store.tidied(glance, for: "phone", knowsAll: knowsAll) }
        #expect(try left() == glance)
        #expect(try left(knowsAll: true).unread == .init([subject("u")]))  // the other one was deleted

        try store.change(["a"], ConversationChanges(locked: true))
        #expect(try left().work == .init([], count: 2))  // its sub-agent is locked with it
        try store.markRead("u", through: 9)
        #expect(try left().unread == .init([subject("new")]))
        try store.answer("b", in: "c", .option(0))
        #expect(try left().questions == .init([], count: 1))
        try store.discard(OutboxItem.id(ofBlock: "b"))
        #expect(try left().questions == glance.questions)
        try await store.apply(["messages": [Wrote.message("a", 2, rev: 3, asks(false))]], 3)  // answered on the Mac
        #expect(try left().questions == .init([], count: 1))

        try await store.apply(["devices": [["id": "phone", "rev": 4, "name": "", "created_at": 1, "seen_at": 1, "push": true, "notify": ["hide": true]]]], 4)
        #expect(try left() == Glance(questions: .init([], count: 1), work: .init([], count: 2), unread: .init([], count: 1)))
    }
}

/// Against the real server.
@Suite struct GlanceServerTests {
    @Test func theWidgetReadsTheServer() async throws {
        let folder = URL.temporaryDirectory.appending(path: newID())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), shared = SharedFolder(folder), proxy = try await Proxy(to: launched.server.port)
        let api = API(try await pair(launched.server, port: proxy.port), shelf: .none)
        let push = DeviceChanges.Push(token: "abc", environment: .development)
        #expect(await Glance.read(api, shared, push: push).glance == Glance())
        _ = try await api.sendIncognito(OutgoingMessage(text: #"TOOL ask_user {"question": "Quand ?", "options": ["Ce soir", "Jamais"]}"#), to: "c")
        try await until("the question") { await Glance.read(api, shared, push: nil).glance?.questions.count == 1 }
        let asked = try #require(await Glance.read(api, shared, push: push).glance)
        let question = try #require(asked.questions.first.first)
        #expect(question.choices == ["Ce soir", "Jamais"] && question.text == "Quand ?" && question.conversation == "c")

        // Without a connection, it is what it last said.
        proxy.close()
        let old = await Glance.read(api, shared, push: push)
        #expect(old.problem == .unreachable && old.glance == asked && old.at < .now)
        #expect(await Glance.read(api, nil, push: push).glance == nil)
        shared.keep(.init(glance: asked, at: .now, device: "another"))
        #expect(await Glance.read(api, shared, push: push).glance == nil)
        try await proxy.open()
        _ = try await api.answer(question.block, .option(0))
        #expect(await Glance.read(api, shared, push: push).glance?.questions.count == 0)

        try await api.removeDevice(api.pairing.device)
        #expect(await Glance.read(api, shared, push: push).problem == .unpaired)
        shared.keep(.init(glance: asked, at: .now, device: ""))
        #expect(await Glance.read(nil, shared, push: nil).problem == .unpaired)
        #expect(shared.glance() == nil)
    }
}
