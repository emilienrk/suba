import Foundation

/// What the Action button dictates, out of any conversation. It is on the disk as it is said, until its message is in the
/// outbox: the death of the app loses nothing.
public struct SpokenDraft: Codable, Equatable, Sendable {
    /// Chosen at the start: sent twice, it is still one message in one conversation.
    public let conversation: String
    public let message: String
    /// Null: the default one.
    public let agent: String?
    public let startedAt: Date
    public var text = ""
    /// This iPhone cannot write the language: what is said is a voice note, in `Recordings`, under the same conversation.
    public var isVoice: Bool {
        get { voice ?? false }
        set { voice = newValue }
    }
    /// Absent from what an older version of the app has kept.
    private var voice: Bool?
    /// The user has said to send it. Nothing asks again, even if the app died just after.
    public var isLeaving = false

    public init(agent: String?, startedAt: Date = .now) {
        (conversation, message) = (newID(), newID())
        (self.agent, self.startedAt) = (agent, startedAt)
    }

    // MARK: On the disk

    private static func file(in folder: URL) -> URL { folder.appending(path: "dictation.json") }

    /// What the app had not sent when it died. Null when nothing had been heard yet. Of a voice note, only the
    /// recording says it.
    public static func left(in folder: URL) -> SpokenDraft? {
        guard let data = try? Data(contentsOf: file(in: folder)), let draft = try? JSONDecoder().decode(SpokenDraft.self, from: data) else {
            return nil
        }
        return draft.text.isEmpty && !draft.isVoice ? nil : draft
    }

    /// The iPhone may be locked.
    public func keep(in folder: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.file(in: folder), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func forget(in folder: URL) {
        try? FileManager.default.removeItem(at: file(in: folder))
    }
}

extension Client {
    /// It leaves the disk once it is in the outbox, in this order, and its voice note before it: one that is left is one to send.
    /// Nothing is sent when nothing was heard.
    public func send(_ draft: SpokenDraft, with note: VoiceNote? = nil, from folder: URL) throws {
        if !draft.text.isEmpty || note != nil {
            var message = OutgoingMessage(id: draft.message, text: draft.text)
            message.agent = draft.agent ?? agents.first?.id
            try send(message, with: note.map { [Attachment(file: $0.file, url: $0.url)] } ?? [], to: draft.conversation)
            note?.discard()
        }
        SpokenDraft.forget(in: folder)
    }
}

extension String {
    /// Its last words, in `most` characters. A Live Activity only holds 4 KB.
    public func ending(atMost most: Int) -> String {
        guard count > most else { return self }
        let end = suffix(most - 1)
        return "…" + (end.firstIndex(of: " ").map { end[end.index(after: $0)...] } ?? end)
    }
}
