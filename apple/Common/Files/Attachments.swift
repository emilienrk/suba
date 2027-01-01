import Observation
import PhotosUI
import SubaCore
import SubaUI
import SwiftUI
import UniformTypeIdentifiers

/// What waits above the field of a conversation: files, and where the user is. It survives the app, but for what is still
/// being prepared, and leaves with `send`.
@MainActor @Observable
final class Attachments {
    struct Item: Identifiable, Equatable {
        enum State: Equatable {
            /// Between 0 and 1.
            case preparing(Double)
            case ready(AttachmentDrafts.Draft)
            case failed(FileProblem)
        }

        let id: UUID
        var name: String
        var state: State
        var preview: URL?
    }

    private(set) var items: [Item] = []
    /// In words, for `shared`.
    private(set) var place: String?
    /// Being looked for.
    private(set) var isLocating = false
    /// Refused once, iOS does not ask any more: the user has to know where to change that.
    var isLocationRefused = false
    var isLocationUnknown = false

    let conversation: String
    let isIncognito: Bool
    let client: Client
    @ObservationIgnored let drafts: AttachmentDrafts
    @ObservationIgnored private var works: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var locating: Task<Void, Never>?

    init(conversation: String, client: Client, isIncognito: Bool = false) {
        (self.conversation, self.client, self.isIncognito) = (conversation, client, isIncognito)
        drafts = isIncognito ? client.incognitoDrafts(conversation) : client.attachmentDrafts(conversation)
        items = drafts.waiting().map { Self.item($0) }
    }

    var isEmpty: Bool { items.isEmpty && place == nil }
    /// Nothing is being prepared, and nothing failed.
    var isReady: Bool {
        !isLocating && items.allSatisfy { if case .ready = $0.state { true } else { false } }
    }

    /// Something is still to come.
    var isPreparing: Bool {
        isLocating || items.contains { if case .preparing = $0.state { true } else { false } }
    }

    /// Those of an incognito conversation that became one like the others: its files have moved, and the place is only here.
    func kept() -> Attachments { reopened(in: conversation, isIncognito: false) }

    /// The same, in a conversation that takes the place of this one.
    func moved(to other: String, isIncognito: Bool) throws -> Attachments {
        try drafts.move(to: isIncognito ? client.incognitoDrafts(other) : client.attachmentDrafts(other))
        return reopened(in: other, isIncognito: isIncognito)
    }

    private func reopened(in conversation: String, isIncognito: Bool) -> Attachments {
        let kept = Attachments(conversation: conversation, client: client, isIncognito: isIncognito)
        kept.place = place
        return kept
    }

    private static func item(_ draft: AttachmentDrafts.Draft, id: UUID = UUID()) -> Item {
        switch draft {
        case .ready(let attachment): Item(id: id, name: attachment.file.name, state: .ready(draft), preview: attachment.preview)
        case .known(let file): Item(id: id, name: file.name, state: .ready(draft))
        }
    }

    // MARK: Leaving

    /// Gives `message` what waits here, and sends it. It throws when it could not even be written on the iPhone: everything is
    /// then still here.
    func send(_ message: OutgoingMessage) throws {
        let (message, files) = filled(message)
        try client.send(message, with: files, to: conversation)
        clear()
    }

    /// At once, or not at all.
    func sendIncognito(_ message: OutgoingMessage) async throws {
        let (message, files) = filled(message)
        try await client.sendIncognito(message, with: files, to: conversation)
        clear()
    }

    private func filled(_ message: OutgoingMessage) -> (OutgoingMessage, [Attachment]) {
        var message = message, files: [Attachment] = [], known: [String] = []
        for case .ready(let draft) in items.map(\.state) {
            switch draft {
            case .ready(let attachment): files.append(attachment)
            case .known(let file): known.append(file.id)
            }
        }
        if !known.isEmpty { message.attach = known }
        if let place { message.shared = [message.shared, place].compactMap(\.self).joined(separator: "\n\n") }
        return (message, files)
    }

    private func clear() {
        (items, place) = ([], nil)
        drafts.removeAll()
    }

    /// The conversation is over. What was still coming goes too, once it has come: nothing stops it on the way.
    func abandon() async {
        let left = works.values
        for work in left { work.cancel() }
        items = []
        for work in left { await work.value }
        drafts.removeAll()
    }

    func remove(_ item: Item) {
        works.removeValue(forKey: item.id)?.cancel()
        items.removeAll { $0.id == item.id }
        if case .ready(let draft) = item.state { drafts.remove(draft.id) }
    }

    func removePlace() {
        locating?.cancel()
        (isLocating, place) = (false, nil)
    }

    // MARK: Coming

    /// `load` gives the file, wherever it comes from, and `progress` goes from 0 to 1.
    func add(_ name: String, _ load: @escaping (_ progress: @escaping @Sendable (Double) -> Void) async throws -> Attachment) {
        let item = Item(id: UUID(), name: name, state: .preparing(0))
        items.append(item)
        works[item.id] = Task {
            var state: Item.State, ready: Attachment?
            do {
                let attachment = try await load { fraction in Task { @MainActor in self.move(item.id, to: fraction) } }
                try drafts.keep(.ready(attachment))
                (state, ready) = (.ready(.ready(attachment)), attachment)
            } catch {
                state = .failed(error as? FileProblem ?? .unreadable)
            }
            works[item.id] = nil
            guard !Task.isCancelled, let index = items.firstIndex(where: { $0.id == item.id }) else {
                if let ready { drafts.remove(ready.id) }
                return
            }
            items[index].state = state
            if let ready { (items[index].name, items[index].preview) = (ready.file.name, ready.preview) }
        }
    }

    private func move(_ id: UUID, to fraction: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }), case .preparing = items[index].state else { return }
        items[index].state = .preparing(fraction)
    }

    private var sendsOriginals: Bool { SharedFolder.sendsOriginals }

    /// Those of iCloud are downloaded first.
    func add(_ photos: [PhotosPickerItem]) {
        for photo in photos {
            let isVideo = photo.supportedContentTypes.contains { $0.conforms(to: .movie) }
            add((isVideo ? File.Kind.video : .image).name) { [self] progress in
                try await prepare(PickedFile.load(photo) { progress($0 / 2) }) { progress(0.5 + $0 / 2) }
            }
        }
    }

    /// Of the camera: a file of ours, which goes once it is prepared.
    func add(taken url: URL) {
        add(url.lastPathComponent) { [drafts, sendsOriginals] progress in
            defer { try? FileManager.default.removeItem(at: url) }
            return try await Preparation.prepare(url, original: sendsOriginals, in: drafts.folder, progress: progress)
        }
    }

    /// Chosen as files, in the app Files.
    func add(chosen urls: [URL]) {
        for url in urls {
            add(url.lastPathComponent) { [drafts] progress in
                try await PickedFile.reading(url) { try await Preparation.prepare($0, isExact: true, in: drafts.folder, progress: progress) }
            }
        }
    }

    /// The pictures and the videos of the clipboard, or of another app. They show at once: the message must not leave without them.
    func add(_ providers: [NSItemProvider]) {
        for provider in providers {
            guard let type = [UTType.movie, .image].first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) else { continue }
            add((type == .movie ? File.Kind.video : .image).name) { [self] progress in try await prepare(PickedFile.load(provider, type), progress) }
        }
    }

    private func prepare(_ picked: PickedFile, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Attachment {
        defer { picked.discard() }
        return try await Preparation.prepare(picked.url, original: sendsOriginals, in: drafts.folder, progress: progress)
    }

    /// Something that is already on the server, such as a page to change.
    func add(_ file: File) {
        guard !items.contains(where: { $0.state == .ready(.known(file)) }), (try? drafts.keep(.known(file))) != nil else { return }
        items.append(Self.item(.known(file)))
    }

    /// Those of a message that is about to be taken back. They show with `add`.
    func copies(of files: [File], in library: Files) async throws -> [AttachmentDrafts.Draft] {
        var copies: [AttachmentDrafts.Draft] = []
        do {
            for file in files where !file.isDeleted {
                copies.append(try drafts.copy(file, from: await library.whole(file), preview: try? await library.preview(file)))
            }
            return copies
        } catch {
            for copy in copies { drafts.remove(copy.id) }
            throw error
        }
    }

    func add(_ copies: [AttachmentDrafts.Draft]) { items += copies.map { Self.item($0) } }

    func remove(_ copies: [AttachmentDrafts.Draft]) {
        for item in items { if case .ready(let draft) = item.state, copies.contains(draft) { remove(item) } }
    }

    /// `find` says where the user is, in words.
    func addPlace(_ find: @escaping () async throws -> String) {
        guard !isLocating else { return }
        isLocating = true
        locating = Task {
            var words: String?, problem: (any Error)?
            do { words = try await find() } catch { problem = error }
            guard !Task.isCancelled else { return }
            (isLocating, place) = (false, words)
            guard let problem else { return }
            if case PlaceProblem.refused = problem { isLocationRefused = true } else { isLocationUnknown = true }
        }
    }
}

enum PlaceProblem: Error { case refused, unknown }
