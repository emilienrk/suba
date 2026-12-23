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

    /// Written by a version that only knew words.
    @Test func anOlderDraft() throws {
        let old = #"{"conversation":"c","message":"m","startedAt":0,"text":"Rachète du café","isLeaving":false}"#
        try Data(old.utf8).write(to: folder.appending(path: "dictation.json"))
        let draft = try #require(SpokenDraft.left(in: folder))
        #expect(draft.text == "Rachète du café" && !draft.isVoice)
    }

    /// The app may die after the outbox and before the end: the note is gone, and the same message is there once.
    @Test func aVoiceNote() throws {
        let client = try Client(trial: Store())
        var draft = SpokenDraft(agent: "coach")
        draft.isVoice = true
        try draft.keep(in: folder)
        #expect(SpokenDraft.left(in: folder) == draft, "its recording says whether there is something")
        let place = folder.appending(path: "note"), url = place.appending(path: "note.aac")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data("un vocal".utf8).write(to: url)
        let note = VoiceNote(conversation: draft.conversation, url: url, file: NewFile(
            id: newID(), name: "Vocal.aac", size: 8, kind: .voice, mime: "audio/aac", info: File.Info(seconds: 1)))
        try client.send(draft, with: note, from: folder)
        #expect(SpokenDraft.left(in: folder) == nil)
        #expect(!FileManager.default.fileExists(atPath: place.path(percentEncoded: false)))
        let item = try #require(try client.store.next(in: draft.conversation))
        #expect(item.id == draft.message)
        try draft.keep(in: folder)
        try client.send(draft, from: folder)
        #expect(SpokenDraft.left(in: folder) == nil)
        try client.store.discard(draft.message)
        #expect(try client.store.next(in: draft.conversation) == nil)
    }

    @Test func theLastWords() {
        #expect("Rachète du café".ending(atMost: 15) == "Rachète du café")
        #expect("Rachète du café".ending(atMost: 10) == "…du café")
        #expect("Anticonstitutionnellement".ending(atMost: 5) == "…ment")
    }
}
