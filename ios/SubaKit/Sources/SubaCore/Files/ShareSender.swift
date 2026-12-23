import Foundation

/// Sends what comes from the share sheet of another app, from the extension, without the app.
///
/// Everything goes to the inbox first. The app sends it again at its next opening, and the server receives it once: whatever
/// happens here, nothing is lost and nothing comes twice.
public struct ShareSender: Sendable {
    public enum Outcome: Sendable {
        /// The server has the message. Its files may still be on their way: iOS sends them.
        case sent
        /// Without a network: iOS sends it as soon as there is one, or the app does.
        case waiting
    }

    static let session = "suba.share."

    private let api: API
    private let shared: SharedFolder
    private let configuration: @Sendable (_ name: String) -> URLSessionConfiguration

    /// Null: this iPhone is not paired.
    public init?(shared: SharedFolder) {
        guard let credentials = Credentials.load() else { return nil }
        self.init(api: API(credentials), shared: shared, configuration: Self.background)
    }

    /// The same in the app and in the extension: one finds what the other left there.
    static func background(_ name: String) -> URLSessionConfiguration {
        let configuration = PartSender.background(name)
        configuration.sharedContainerIdentifier = SharedFolder.groupName
        return configuration
    }

    init(api: API, shared: SharedFolder, configuration: @escaping @Sendable (_ name: String) -> URLSessionConfiguration) {
        (self.api, self.shared, self.configuration) = (api, shared, configuration)
    }

    /// Where the files of a message are prepared.
    public func folder(of message: String) -> URL { shared.files(of: message) }

    /// The user gave up.
    public func forget(_ message: String) {
        shared.forget(message)
    }

    /// It throws when the message will never leave: there is no room left on the iPhone, or the server refuses it.
    public func send(_ message: OutgoingMessage, with attachments: [Attachment], to conversation: String) async throws -> Outcome {
        var message = message
        if !attachments.isEmpty { message.files = attachments.map(\.file) }
        do {
            try shared.add(.init(conversation: conversation, message: message))
        } catch {
            throw FileProblem(error)
        }
        let path = "/conversations/\(conversation)/messages", body = try Wire.encode(message)
        let sender = PartSender(configuration: configuration(Self.session + message.id))
        struct Answer: Decodable { var uploads: [Upload] }
        let uploads: [Upload]
        do {
            uploads = try Wire.decode(Answer.self, from: await api.call(.post, path, content: body, timeout: 10)).uploads
        } catch where error.isPassing {
            let file = shared.files(of: message.id).appending(path: ".message.json")
            try? FileManager.default.createDirectory(at: shared.files(of: message.id), withIntermediateDirectories: true)
            if (try? body.write(to: file)) != nil, let request = try? await api.backgroundRequest(.post, path) {
                sender.send(.init(message.id, 0), request, from: file)
            }
            return .waiting
        } catch {
            shared.forget(message.id)
            throw error
        }
        guard !attachments.isEmpty else {
            shared.forget(message.id)
            return .sent
        }
        for upload in uploads {
            guard let id = upload.id, let key = upload.key, let attachment = attachments.first(where: { $0.id == id }) else { continue }
            let place = FilePlace(id, in: shared.files(of: message.id))
            for part in upload.missing {
                let start = part * upload.partSize, url = upload.parts > 1 ? place.part(part) : attachment.url
                if upload.parts > 1 {
                    // Without the room for a part, the app sends the rest.
                    guard (try? await Uploads.cut(attachment.url, from: start, size: min(upload.partSize, attachment.file.size - start), into: url)) != nil else { break }
                }
                // The app opened, and took everything over: iOS stops a process that sends a file that is not there.
                guard url.exists else { return .sent }
                sender.send(.init(id, part), api.uploadRequest(file: id, part: part, key: key), from: url)
            }
        }
        // Once iOS has everything: this may take long, and the app gives those that are missing.
        for attachment in attachments {
            guard let preview = attachment.preview.flatMap({ try? Data(contentsOf: $0) }) else { continue }
            guard (try? await api.setPreview(attachment.id, preview)) != nil else { break }
        }
        return .sent
    }
}

extension SharedFolder {
    /// Those of a message that waits in the inbox, each one in a folder of its own.
    func files(of message: String) -> URL {
        url.appending(path: "inbox/Files/\(FilePlace.tidy(message))", directoryHint: .isDirectory)
    }

    func forget(_ message: String) {
        try? FileManager.default.removeItem(at: url.appending(path: "inbox/\(message).json"))
        try? FileManager.default.removeItem(at: files(of: message))
    }

    /// Erases the files of what was never sent: the extension ended while the user was choosing. One that is open keeps its own.
    func sweep(before date: Date = .now - 86_400) {
        let folder = url.appending(path: "inbox/Files", directoryHint: .isDirectory)
        for files in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where !url.appending(path: "inbox/\(files.lastPathComponent).json").exists {
            let changedAt = try? files.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let changedAt, changedAt < date { try? FileManager.default.removeItem(at: files) }
        }
    }
}

extension Client {
    /// What was shared goes to the outbox, with its files, as if it had been written here.
    func adoptShares() {
        guard let shared else { return }
        shared.empty { item in
            let folder = shared.files(of: item.message.id)
            let attachments = (item.message.files ?? []).compactMap { file -> Attachment? in
                let place = FilePlace(file.id, in: folder)
                return place.content.map { Attachment(file: file, url: $0, preview: place.preview.exists ? place.preview : nil) }
            }
            try uploads.keep(attachments)
            try store.send(item.message, to: item.conversation, at: item.createdAt)
            // From here, the rest leaves with the app: the extension stops.
            Task {
                if uploads.isBackground {
                    let sender = PartSender(configuration: ShareSender.background(ShareSender.session + item.message.id))
                    await sender.cancel(nil)
                    sender.close()
                }
                try? FileManager.default.removeItem(at: folder)
            }
        }
        shared.sweep()
    }

    /// iOS started the app because what the extension sent has left, or failed.
    func endShare(_ session: String) async {
        let sender = PartSender(configuration: ShareSender.background(session))
        await withCheckedContinuation { continuation in sender.whenDone { continuation.resume() } }
        sender.close()
        adoptShares()
        await leaveFromBackground()
    }
}
