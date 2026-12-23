import SubaCore
import SubaUI
import SwiftUI
import UniformTypeIdentifiers

/// What another app gives, and where it goes.
@MainActor @Observable
final class ShareModel {
    enum Destination: Hashable {
        /// In a new conversation.
        case agent(String)
        case conversation(String)
    }

    enum State: Equatable {
        case writing, sending, sent
        /// Without a network: it leaves later, by itself.
        case waiting
        case refused(String)
    }

    struct Item: Identifiable {
        enum State {
            /// Between 0 and 1.
            case preparing(Double)
            case ready(Attachment)
            case failed(FileProblem)
        }

        let id = UUID()
        var name: String
        var state = State.preparing(0)
    }

    let snapshot: SharedFolder.Snapshot
    var destination: Destination
    var words = ""
    /// Texts and links: not the user's words.
    private(set) var text: String?
    private(set) var items: [Item] = []
    private(set) var state = State.writing

    private let sender: ShareSender
    private let message = newID(), conversation = newID()
    @ObservationIgnored private var reading: Task<Void, Never>?

    /// Null: this iPhone is not paired, or the app has not been opened since.
    init?() {
        guard let folder = SharedFolder.group, let snapshot = folder.snapshot(), let agent = snapshot.agents.first,
              let sender = ShareSender(shared: folder) else { return nil }
        (self.snapshot, self.sender, destination) = (snapshot, sender, .agent(agent.id))
    }

    private var ready: [Attachment] {
        items.compactMap { if case .ready(let attachment) = $0.state { attachment } else { nil } }
    }

    var canSend: Bool { state == .writing && (text != nil || !items.isEmpty) && ready.count == items.count }

    // MARK: Coming

    func read(_ inputs: [NSExtensionItem]) {
        reading = Task {
            var texts: [String] = [], files: [(id: UUID, provider: NSItemProvider, type: UTType)] = []
            func add(_ text: String?) {
                // An app often gives the same words twice.
                guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                      !texts.contains(where: { $0.contains(text) }) else { return }
                texts.append(text)
            }
            for input in inputs {
                add(input.attributedContentText?.string)
                for provider in input.attachments ?? [] {
                    if let type = Self.file(provider) {
                        let item = Item(name: provider.suggestedName ?? type.localizedDescription ?? "")
                        items.append(item)
                        files.append((item.id, provider, type))
                    } else if provider.canLoadObject(ofClass: URL.self) {
                        add(await withCheckedContinuation { next in
                            _ = provider.loadObject(ofClass: URL.self) { url, _ in next.resume(returning: url?.absoluteString) }
                        })
                    } else if provider.canLoadObject(ofClass: String.self) {
                        add(await withCheckedContinuation { next in
                            _ = provider.loadObject(ofClass: String.self) { text, _ in next.resume(returning: text) }
                        })
                    }
                }
            }
            if !texts.isEmpty { text = texts.joined(separator: "\n") }
            guard text != nil || !items.isEmpty else {
                state = .refused(String(localized: "Suba ne sait pas lire ce que cette app partage."))
                return
            }
            // One at a time: iOS gives little memory to an extension.
            for file in files where !Task.isCancelled { await prepare(file.id, file.provider, file.type) }
        }
    }

    /// Null for a text or a link.
    private static func file(_ provider: NSItemProvider) -> UTType? {
        let types = provider.registeredContentTypes
        if let media = types.first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }) { return media }
        if !types.contains(.fileURL), types.contains(where: { $0.conforms(to: .plainText) || $0.conforms(to: .url) }) { return nil }
        return types.first { !$0.conforms(to: .url) && ($0.conforms(to: .data) || $0.conforms(to: .package)) }
    }

    private func prepare(_ id: UUID, _ provider: NSItemProvider, _ type: UTType) async {
        // Chosen as a file, a photo leaves as it is.
        let isExact = provider.registeredContentTypes.contains(.fileURL), folder = sender.folder(of: message)
        do {
            let picked = try await PickedFile.load(provider, type)
            defer { picked.discard() }
            let attachment = try await Preparation.prepare(
                picked.url, isExact: isExact, original: SharedFolder.sendsOriginals, in: folder
            ) { fraction in
                Task { @MainActor in self.change(id) { if case .preparing = $0.state { $0.state = .preparing(fraction) } } }
            }
            change(id) { ($0.name, $0.state) = (attachment.file.name, .ready(attachment)) }
        } catch {
            change(id) { $0.state = .failed(error as? FileProblem ?? .unreadable) }
        }
    }

    private func change(_ id: UUID, _ change: (inout Item) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }) { change(&items[index]) }
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
    }

    // MARK: Leaving

    func send() async {
        guard canSend else { return }
        state = .sending
        var message = OutgoingMessage(id: message, text: words.trimmingCharacters(in: .whitespacesAndNewlines), shared: text)
        let conversation: String
        switch destination {
        case .agent(let agent): (conversation, message.agent) = (self.conversation, agent)
        case .conversation(let known):
            conversation = known
            message.agent = snapshot.conversations.first { $0.id == known }?.agent
        }
        do {
            state = switch try await sender.send(message, with: ready, to: conversation) {
            case .sent: .sent
            case .waiting: .waiting
            }
        } catch {
            state = .refused(Self.words(error))
        }
    }

    /// Never once it is being sent: iOS and the app have their part of it.
    func giveUp() {
        guard state == .writing else { return }
        reading?.cancel()
        sender.forget(message)
    }

    private static func words(_ error: any Error) -> String {
        guard let error = error as? APIError else { return FileProblem(error).words }
        return switch error.code {
        case .unknownDevice: String(localized: "Cet iPhone n’est plus relié à ton serveur. Ouvre Suba pour le relier.")
        case .tooLarge: String(localized: "C’est trop long pour le serveur.")
        case .noSpace: String(localized: "Le serveur n’a plus de place.")
        default: String(localized: "Le serveur a refusé : \(error.message)")
        }
    }
}
