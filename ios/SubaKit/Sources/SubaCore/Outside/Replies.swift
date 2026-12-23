import Foundation

/// What the user does without opening the app: from a notification, or from a Live Activity. It goes through the outbox like
/// what is done on the screen, so nothing is lost if iOS stops the app halfway. `Fate` says how it went, for the user has no
/// screen to see it on.
@MainActor
public final class Replies {
    public enum Fate: Equatable, Sendable {
        case sent
        /// No connection. It stays in the outbox under this id, and iOS sends it later, even if the app is not opened again.
        case waiting(String)
        /// The server does not want it. The conversation shows it, with a way to try again.
        case refused(String)
        /// The question had been answered before, or the agent does not wait for it any more.
        case closed
    }

    /// What can only be settled once the server has said more. It outlives the app.
    struct Later: Codable, Equatable {
        struct Written: Codable, Equatable {
            var text: String
            var message: String
            var conversation: String
        }

        /// What was written in answer to a question, by block. The outbox forgets an answer that came too late, as it should for
        /// a button, but these are the user's words: they leave again as a message.
        var texts: [String: Written] = [:]
        /// Messages to mark as read, with their conversation, once they are here to say how far.
        var reads: [String: String] = [:]
    }

    /// iOS leaves some thirty seconds to an app that it wakes.
    static let patience: Duration = .seconds(10)

    private let client: Client
    private let file: URL
    private(set) var later: Later

    /// `folder` is the one of the client, which it erases.
    public init(_ client: Client, folder: URL) {
        self.client = client
        file = folder.appending(path: "later.json")
        later = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Later.self, from: $0) } ?? Later()
    }

    private func keep(_ change: (inout Later) -> Void) {
        let before = later
        change(&later)
        guard later != before, let data = try? JSONEncoder().encode(later) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: What the user does

    /// `agent` is for a conversation that this iPhone does not have yet.
    public func send(_ text: String, to conversation: String, agent: String?, id: String = newID()) async -> Fate {
        var message = OutgoingMessage(id: id, text: text)
        message.agent = agent
        guard (try? client.send(message, to: conversation)) != nil else { return .refused(id) }
        return await fate(of: id)
    }

    public func answer(_ answer: BlockAnswer, to block: String, of message: String, in conversation: String) async -> Fate {
        if case .text(let text) = answer { keep { $0.texts[block] = .init(text: text, message: message, conversation: conversation) } }
        guard (try? client.answer(block, in: conversation, answer)) != nil else { return .refused(OutboxItem.id(ofBlock: block)) }
        let fate = await fate(of: OutboxItem.id(ofBlock: block))
        guard fate == .sent else { return fate }
        // It has left, or it came too late: the block tells.
        @Sendable func kept(_ store: Store) -> BlockAnswer?? {
            guard let block = try? store.messages([message]).first?.blocks.first(where: { $0.id == block }), !block.open else { return nil }
            return .some(block.answer)
        }
        _ = await client.store.reaches(.seconds(3)) { kept($0) != nil }
        let known = kept(client.store)
        settle()
        guard let known, known != answer else { return .sent }
        return if case .text = answer { await self.fate(of: Self.late(block)) } else { .closed }
    }

    /// Up to this message, which may not be here yet. Returns once the server knows, or when it takes too long.
    public func markRead(_ message: String, in conversation: String) async {
        keep { $0.reads[message] = conversation }
        guard await client.store.reaches(Self.patience, { (try? $0.position(of: message)) != nil }) else { return }
        settle()
        _ = await fate(of: "read-\(conversation)")
    }

    /// What the iPhone is asked for, read again from the server before anything is done: the words of a notification may be cut.
    /// Throws when the server does not answer, and `conflict` when it does not wait for it any more.
    public func request(_ block: String, of message: String, in conversation: String) async throws -> Block.PhoneRequest {
        struct Page: Decodable { var messages: [Message] }
        let messages = if let position = try? client.store.position(of: message) {
            try await client.api.messages(conversation, around: position)
        } else {  // not here yet: then it is among the last ones
            try Wire.decode(Page.self, from: await client.api.messages(conversation)).messages
        }
        guard let block = messages.flatMap(\.blocks).first(where: { $0.id == block }), block.open, case .phone(let request) = block.content else {
            throw APIError(code: .conflict, message: "this block is closed", status: 409)
        }
        return request
    }

    /// Stops the work, and returns the answer as it was left. Throws when the server does not say that it is done.
    public func stop(_ conversation: String) async throws -> Message? {
        try await client.api.stop(conversation)
        _ = await client.store.reaches(.seconds(3)) { (try? $0.turn(conversation))?.isAtWork == false }
        return try? client.store.turn(conversation).answer
    }

    // MARK: What becomes of it

    private func fate(of item: String) async -> Fate {
        _ = await client.store.reaches(Self.patience) { $0.fate(of: item) != .waiting(item) }
        return client.store.fate(of: item)
    }

    private static func late(_ block: String) -> String { "\(block)-late" }

    /// To call at each change of the database.
    public func settle() {
        for (message, conversation) in later.reads {
            guard let position = try? client.store.position(of: message) else { continue }
            client.markRead(conversation, through: position)
            keep { $0.reads[message] = nil }
        }
        for (block, written) in later.texts {
            guard let found = try? client.store.messages([written.message]).first?.blocks.first(where: { $0.id == block }), !found.open,
                  client.store.fate(of: OutboxItem.id(ofBlock: block)) == .sent else { continue }
            // Always the same id: should the app stop before the next line, the server receives it once.
            if found.answer != .text(written.text) {
                guard (try? client.send(OutgoingMessage(id: Self.late(block), text: written.text), to: written.conversation)) != nil else { continue }
            }
            keep { $0.texts[block] = nil }
        }
    }
}
