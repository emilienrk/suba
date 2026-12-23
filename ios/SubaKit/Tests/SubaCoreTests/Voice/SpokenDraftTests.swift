import Foundation
import Testing
@testable import SubaCore

@Suite @MainActor struct SpokenDraftTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test func theAppDiesWhileItListens() throws {
        var draft = SpokenDraft(agent: "coach")
        try draft.keep(in: folder)
        #expect(SpokenDraft.left(in: folder) == nil, "nothing was said yet")
        draft.text = "Rappelle-moi de racheter"
        try draft.keep(in: folder)
        draft.text += " du café"
        try draft.keep(in: folder)
        #expect(SpokenDraft.left(in: folder) == draft)
        draft.isLeaving = true
        try draft.keep(in: folder)
        #expect(SpokenDraft.left(in: folder)?.isLeaving == true)
        SpokenDraft.forget(in: folder)
        #expect(SpokenDraft.left(in: folder) == nil)
    }

    /// The app may die between the outbox and the disk: it sends the same one again.
    @Test func sentTwiceItIsOneMessage() throws {
        let client = try Client(trial: Store())
        var draft = SpokenDraft(agent: "coach")
        draft.text = "Rachète du café"
        for _ in 0..<2 {
            try draft.keep(in: folder)
            try client.send(draft, from: folder)
            #expect(SpokenDraft.left(in: folder) == nil)
        }
        #expect(try client.store.waitingConversations() == [draft.conversation])
        let item = try #require(try client.store.next(in: draft.conversation))
        #expect(item.id == draft.message)
        try client.store.discard(draft.message)
        #expect(try client.store.next(in: draft.conversation) == nil)
    }

    @Test func nothingWasHeard() throws {
        let client = try Client(trial: Store())
        try client.send(SpokenDraft(agent: nil), from: folder)
        #expect(try client.store.waitingConversations().isEmpty)
    }

    @Test func theLastWords() {
        #expect("Rachète du café".ending(atMost: 15) == "Rachète du café")
        #expect("Rachète du café".ending(atMost: 10) == "…du café")
        #expect("Anticonstitutionnellement".ending(atMost: 5) == "…ment")
    }
}
