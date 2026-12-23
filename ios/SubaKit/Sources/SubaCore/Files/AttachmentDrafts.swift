import Foundation

/// What waits above the field of a conversation. On the disk, like the text of the field: the app may be killed before it is
/// sent.
public struct AttachmentDrafts: Sendable {
    public enum Draft: Identifiable, Equatable, Sendable {
        case ready(Attachment)
        /// It is on the server: a message only names it.
        case known(File)

        public var id: String {
            switch self {
            case .ready(let attachment): attachment.id
            case .known(let file): file.id
            }
        }
    }

    /// `Preparation` works there too.
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    private struct Note: Codable {
        var addedAt = Date.now
        var new: NewFile?
        var known: File?
    }

    private func note(_ place: FilePlace) -> URL { place.folder.appending(path: ".note.json") }

    public func keep(_ draft: Draft) throws {
        let place = FilePlace(draft.id, in: folder), note: Note
        switch draft {
        case .ready(let attachment): note = Note(new: attachment.file)
        case .known(let file): note = Note(known: file)
        }
        try place.make()
        try JSONEncoder().encode(note).write(to: self.note(place), options: .atomic)
    }

    /// In the order they came. What was still being prepared is lost.
    public func waiting() -> [Draft] {
        let places = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return places.compactMap { name -> (Date, Draft)? in
            let place = FilePlace(name, in: folder)
            guard let data = try? Data(contentsOf: note(place)), let note = try? JSONDecoder().decode(Note.self, from: data) else {
                place.remove()
                return nil
            }
            if let file = note.known { return (note.addedAt, .known(file)) }
            guard let file = note.new, let url = place.content else { return nil }
            return (note.addedAt, .ready(Attachment(file: file, url: url, preview: place.preview.exists ? place.preview : nil)))
        }
        .sorted { $0.0 < $1.0 }.map(\.1)
    }

    public func remove(_ id: String) {
        FilePlace(id, in: folder).remove()
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}

extension Client {
    /// For a new conversation too, before its first message.
    public func attachmentDrafts(_ conversation: String) -> AttachmentDrafts {
        AttachmentDrafts(folder: drafts.appending(path: FilePlace.tidy(conversation), directoryHint: .isDirectory))
    }

    private var drafts: URL { (folder ?? .temporaryDirectory).appending(path: "Attachments", directoryHint: .isDirectory) }
}
