import Foundation

extension Client {
    /// Takes back a message whose files have not all left. The server has to be there, if it already knows it.
    public func takeBack(_ message: String) async throws {
        let files = try store.files(of: message)
        if try store.outboxItem(message) == nil { try await api.deleteMessage(message) }
        discard(message)
        await uploads.forget(files)
    }

    /// Something that failed: once more.
    public func retryUploads() {
        Task { [uploads] in await uploads.send() }
    }
}

// MARK: Incognito

/// The files of an incognito conversation: in a temporary folder, sent by a session that ends with the app, and never written
/// in the database.
@MainActor
struct Hideout {
    let files: Files
    let uploads: Uploads
    let folder: URL

    static let all = URL.temporaryDirectory.appending(path: "Incognito", directoryHint: .isDirectory)

    init(_ conversation: String, _ api: API) {
        folder = Self.all.appending(path: FilePlace.tidy(conversation), directoryHint: .isDirectory)
        let leaving = folder.appending(path: "Outgoing", directoryHint: .isDirectory), transfers = Transfers()
        files = Files(api: api, folder: folder.appending(path: "Files", directoryHint: .isDirectory), outgoing: leaving, transfers: transfers)
        uploads = Uploads(api: api, store: nil, library: files, transfers: transfers, folder: leaving, configuration: API.configuration)
        Task { [uploads] in await uploads.open() }
    }

    func close() async {
        await uploads.close()
        try? FileManager.default.removeItem(at: folder)
    }

    /// At launch: the app may have been killed before the end of one.
    static func eraseAll() {
        try? FileManager.default.removeItem(at: all)
    }
}

extension Client {
    private func hideout(_ conversation: String) -> Hideout {
        if let known = hideouts[conversation] { return known }
        let new = Hideout(conversation, api)
        hideouts[conversation] = new
        return new
    }

    public func incognitoFiles(_ conversation: String) -> Files {
        hideout(conversation).files
    }

    /// Where what is being attached to an incognito conversation waits.
    public func incognitoDrafts(_ conversation: String) -> AttachmentDrafts {
        AttachmentDrafts(folder: hideout(conversation).folder.appending(path: "Drafts", directoryHint: .isDirectory))
    }

    /// At once, or not at all. The files follow.
    public func sendIncognito(_ message: OutgoingMessage, with attachments: [Attachment] = [], to conversation: String) async throws {
        // Closed in the meantime, the server would take this for the first message of a conversation like the others.
        guard let choice = shownIncognito[conversation] else { throw CancellationError() }
        try await enterIncognito(conversation, choice)
        var message = message
        let uploads = hideout(conversation).uploads
        if !attachments.isEmpty {
            message.files = attachments.map(\.file)
            try uploads.keep(attachments)
        }
        _ = try await api.sendIncognito(message, to: conversation, onlyThere: true)
        Task { await uploads.accept(attachments.map(\.id)) }
    }

    /// At its end, or when it becomes a conversation like the others.
    public func forgetIncognitoFiles(_ conversation: String) async {
        await hideouts.removeValue(forKey: conversation)?.close()
    }
}
