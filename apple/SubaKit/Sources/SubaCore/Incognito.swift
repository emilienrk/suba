import Foundation

/// An incognito conversation lives on the server, and in `live`. Its id is all that the iPhone writes, until the server has
/// forgotten it: an app that is killed would otherwise leave it there for as long as another device is connected.
extension Client {
    /// As on the server, which counts from the end of the last stream.
    static let incognitoLasts: Duration = .seconds(15 * 60)

    /// The conversation shows.
    public func openIncognito(_ id: String, _ choice: Conversation.Choice) async throws {
        shownIncognito[id] = choice
        try remember(unclosed.union([id]))
        try await enterIncognito(id, choice)
    }

    /// Does nothing when the server has it already. The first `choice` goes with it: the user may have changed it since.
    func enterIncognito(_ id: String, _ choice: Conversation.Choice) async throws {
        try await api.openIncognito(id, agent: choice.agent)
        guard live.rooms[id] == nil, choice != .init(agent: choice.agent) else { return }
        try await api.changeConversations([id], ConversationChanges(
            backend: choice.backend.map { $0 }, model: choice.model.map { $0 }, effort: choice.effort.map { $0 }))
    }

    /// Until it is closed or kept, whether the server has it yet or not.
    public func isShown(incognito id: String) -> Bool { shownIncognito[id] != nil }

    /// Nothing is left here at once, nor on the server as soon as it answers.
    public func closeIncognito(_ id: String) async {
        shownIncognito[id] = nil
        live.forget(room: id)
        await forgetIncognitoFiles(id)
        await closeLeftIncognito()
    }

    /// The app ends.
    public func closeEveryIncognito() async {
        for id in shownIncognito.keys { await closeIncognito(id) }
    }

    /// Makes it a conversation like the others, with what was being written in it.
    public func keepIncognito(_ id: String, draft: String) async throws {
        let first = live.rooms[id]?.messages.first { $0.role == .user }
        try await api.keepIncognito(id)
        shownIncognito[id] = nil
        try? remember(unclosed.subtracting([id]))
        try? store.keep(draft: draft, of: id)
        try? incognitoDrafts(id).move(to: attachmentDrafts(id))
        _ = await store.reaches(.seconds(3)) { (try? $0.conversation(id)) != nil }
        // The server gives an incognito one no title. This is the one that it gives to the others.
        if let first, try store.conversation(id)?.title.isEmpty == true {
            change([id], ConversationChanges(title: first.text.isEmpty ? first.files.first?.name : first.text))
        }
        await forgetIncognitoFiles(id)
    }

    /// Those that the user left without a network, and that of an app that was killed.
    func closeLeftIncognito() async {
        for id in unclosed where shownIncognito[id] == nil {
            guard (try? await api.closeIncognito(id)) != nil else { continue }  // at the next connection
            try? remember(unclosed.subtracting([id]))
        }
    }

    /// The app comes back: it was away for too long.
    func closeOldIncognito(since left: ContinuousClock.Instant) {
        guard ContinuousClock.now - left > Self.incognitoLasts else { return }
        for id in shownIncognito.keys { Task { await closeIncognito(id) } }
    }

    private var ids: URL? { folder?.appending(path: "incognito.json") }

    private var unclosed: Set<String> {
        guard let ids, let data = try? Data(contentsOf: ids) else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    private func remember(_ unclosed: Set<String>) throws {
        guard let ids else { return }
        if unclosed.isEmpty { try? FileManager.default.removeItem(at: ids) } else { try JSONEncoder().encode(unclosed).write(to: ids, options: .atomic) }
    }
}

extension Live.Room {
    /// As if it came from the database.
    public var thread: MessageThread {
        MessageThread(
            conversation: conversation, isFilled: true, messages: messages.map { .init(id: $0.id, position: $0.position, rev: $0.rev) },
            pending: [], answers: [:])
    }
}
