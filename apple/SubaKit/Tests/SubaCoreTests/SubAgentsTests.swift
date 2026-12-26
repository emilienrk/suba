import Foundation
import Testing
@testable import SubaCore

@Suite struct SubAgentsTests {
    private static func question(open: Bool) -> [JSONObject] {
        [["id": "b", "type": "question", "data": ["question": "Lequel ?", "options": [String]()], "state": [String: Any](), "open": open, "text": ""]]
    }

    /// A chief with two sub-agents: `one` works, and `two` is over.
    private func store(_ more: JSONObject = [:]) async throws -> Store {
        let store = try Store()
        func sub(_ id: String, _ at: Double, _ more: JSONObject = [:]) -> JSONObject {
            Wrote.conversation(id, ["origin": "agent", "chief": "c", "launched_by": "a", "created_at": at, "unread": 1].merging(more) { $1 })
        }
        try await store.restart(from: Wrote.everything([Wrote.conversation("other")]))
        try await store.apply([
            "conversations": [Wrote.conversation("c", rev: 2), sub("two", 2, ["archived": true]), sub("one", 1)],
            "messages": [
                Wrote.message("m", 1), Wrote.message("a", 2),
                Wrote.message("r", 3, ["kind": "event", "status": "waiting", "sender": "two", "text": "pamplemousse"]),
                Wrote.message("q1", 1, in: "one", ["sender": "c", "text": "pamplemousse"]),
                Wrote.message("a1", 2, in: "one", ["status": "running", "text": ""].merging(more) { $1 }),
                Wrote.message("q2", 1, in: "two", ["sender": "c"]), Wrote.message("a2", 2, in: "two"),
            ],
        ], 2)
        return store
    }

    @Test func theyAreOnlyUnderTheirChief() async throws {
        let store = try await store()
        for filter in [ConversationFilter.all, .personal, .agent("assistant")] { #expect(try store.conversations(filter).map(\.id) == ["c", "other"]) }
        #expect(try store.conversations(.automatic).isEmpty && store.conversations(.archived).isEmpty && store.unread() == 0)
        let found = try store.subAgents(of: "c")
        #expect(found.map(\.id) == ["one", "two"] && found.map(\.isAtWork) == [true, false] && found.map(\.answer?.id) == ["a1", "a2"])
        #expect(found.allSatisfy { $0.conversation.launchedBy == "a" && !$0.isAsking })
        #expect(try store.conversations(.all).map(\.crew) == [.atWork, .idle])
    }

    @Test func aQuestionShowsFromTheChief() async throws {
        let store = try await store(["blocks": Self.question(open: true)])
        #expect(try store.subAgents(of: "c")[0].isAsking && store.conversations(.all)[0].crew == .asking)
        try await store.apply(["messages": [Wrote.message("a1", 2, in: "one", rev: 3, ["status": "running", "blocks": Self.question(open: false)])]], 3)
        #expect(try !store.subAgents(of: "c")[0].isAsking && store.conversations(.all)[0].crew == .atWork)
        try await store.apply(["messages": [Wrote.message("a1", 2, in: "one", rev: 4)]], 4)
        #expect(try store.conversations(.all)[0].crew == .idle && !store.subAgents(of: "c")[0].isAtWork)
    }

    /// A mission is found where it was given, and what its chief was told of it is not.
    @Test func whatTheChiefIsToldIsNotFound() async throws {
        #expect(try await store().search("pamplemousse").map(\.message) == ["q1"])
    }

    @Test func goingBackLeavesWhatWaits() async throws {
        let store = try await store(), shown = try store.messages(["m", "a", "r"])
        #expect(Rewind(to: shown[1], in: shown) == nil)  // nothing that the user sees comes after it
        let whole = try #require(Rewind(to: shown[0], in: shown))
        #expect(whole.gone == ["m", "a", "r"] && whole.text == "Message m")
        let mission = try store.messages(["q1", "a1"])
        #expect(Rewind(to: mission[0], in: mission) == nil)
    }

    /// Those of a server that does not know them.
    @Test func anOlderServer() async throws {
        let store = try Store()
        try await store.restart(from: Wrote.everything([Wrote.conversation("c")]))
        try await store.add([Wrote.message("m", 1)])
        #expect(try store.conversation("c")?.chief == nil && store.messages(["m"])[0].sender == nil && store.subAgents(of: "c").isEmpty)
        #expect(try store.conversations(.all).map(\.crew) == [.idle])
    }
}
