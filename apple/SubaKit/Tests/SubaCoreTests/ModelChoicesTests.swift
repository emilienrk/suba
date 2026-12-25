@testable import SubaCore
import Testing

struct ModelChoicesTests {
    private func engine(_ name: String = "opencode", _ models: String...) -> Backend {
        Backend(name: name, label: name, installed: true, version: "", problem: .none, models: models.map { .init(id: $0, label: $0) },
                efforts: [], withholds: [], accounts: [])
    }

    @Test func pinnedOnesComeFirstAndHiddenOnesGo() throws {
        let engine = engine("opencode", "default", "a", "b", "c", "d")
        var choices = ModelChoices()
        #expect(choices.others(of: engine).map(\.id) == ["a", "b", "c", "d"])
        choices.pin("c", of: engine)
        choices.hide("a", of: engine)
        #expect(choices.pinned(of: engine).map(\.id) == ["c"] && choices.others(of: engine).map(\.id) == ["b", "d"])
        #expect(choices.others(of: engine, chosen: "a").map(\.id) == ["a", "b", "d"], "the one that answers never goes away")
        #expect(choices.others(of: self.engine("claude", "a")).map(\.id) == ["a"], "each engine has its own")
        // It is one or the other.
        choices.pin("a", of: engine)
        #expect(choices.pinned(of: engine).map(\.id) == ["a", "c"] && choices.hidden(of: engine).isEmpty)
        choices.hide("c", of: engine)
        #expect(choices.pinned(of: engine).map(\.id) == ["a"] && choices.hidden(of: engine).map(\.id) == ["c"])
        #expect(ModelChoices(rawValue: choices.rawValue) == choices)
    }

    @Test func aNewModelShows() {
        var choices = ModelChoices()
        choices.pin("a", of: engine("opencode", "a", "b", "c"))
        choices.hideOthers(of: engine("opencode", "a", "b", "c"))
        let later = engine("opencode", "a", "b", "c", "new")
        #expect(choices.others(of: later).map(\.id) == ["new"] && choices.hidden(of: later).map(\.id) == ["b", "c"])
        choices.showAll(of: later)
        #expect(choices.others(of: later).map(\.id) == ["b", "c", "new"] && choices.pinned(of: later).map(\.id) == ["a"])
        #expect(ModelChoices(rawValue: "not json") == nil)
    }
}
