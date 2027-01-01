import Foundation

/// Where a conversation starts again from: right after an answer, or right before a message of the user.
public struct Rewind: Equatable, Sendable {
    /// What the server is asked for: from the first message to erase, up to the last one that was on the screen.
    public let first, through: String
    /// All that it will erase.
    public let gone: Set<String>
    /// The questions that go up to the chosen one, for the field. Empty for an answer, which stays.
    public let text: String

    /// `shown` are the messages of the server, by position. Null when there is nothing to erase.
    public init?(to message: Message, in shown: [Message]) {
        guard message.sender == nil else { return nil }  // a mission: the user did not write it
        let isQuestion = message.role == .user
        guard let last = shown.last, let first = isQuestion ? message : shown.first(where: { $0.position > message.position && !$0.isHidden }) else { return nil }
        // Like the server's: an answer goes with all its questions, even those before the first message.
        let turns = Set(shown.filter { $0.position >= first.position }.map { $0.turn ?? $0.id })
        var erased = Set(shown.filter { $0.opening != true && ($0.position >= first.position || turns.contains($0.turn ?? $0.id)) }.map(\.id))
        // What a neutral agent begins with stays. But the runs of a task may each have their own: a later one goes with all that came after it.
        let openings = shown.filter { $0.opening == true }
        for (number, opening) in openings.enumerated().dropFirst() {
            let end = number + 1 < openings.count ? openings[number + 1].position : .max
            let its = shown.filter { $0.position > opening.position && $0.position < end }.map(\.id)
            if !its.isEmpty, erased.isSuperset(of: its) { erased.insert(opening.id) }
        }
        let gone = shown.filter { erased.contains($0.id) }
        guard isQuestion || !gone.contains(where: { $0.id == message.id }) else { return nil }
        (self.first, through, self.gone) = (first.id, last.id, Set(gone.map(\.id)))
        text = isQuestion ? gone.filter { $0.role == .user && $0.sender == nil && $0.position <= message.position && !$0.text.isEmpty }
            .map(\.text).joined(separator: "\n\n") : ""
    }
}

extension Client {
    /// Nothing brings back what it erases. `conflict`: more has come than what was on the screen.
    public func goBack(_ rewind: Rewind) async throws {
        do {
            try await api.goBack(to: rewind.first, through: rewind.through)
        } catch let error as APIError where error.code == .conflict {
            await sync.reconnect()  // it should have said so
            throw error
        }
    }

    /// A new conversation, from this answer or from the one before this message, whose words wait in its field. Without an
    /// answer before, it is empty, and the server hears of it with its first message.
    public func branch(from message: Message, in conversation: String) async throws -> String {
        let new = newID()
        var answer = message.role == .agent ? message.id : try store.answer(before: message.position, in: conversation)
        while answer == nil, try await sync.loadOlder(conversation) {
            answer = try store.answer(before: message.position, in: conversation)
        }
        if message.role == .user { try store.keep(draft: message.text, of: new) }
        if let answer {
            do {
                try await api.branch(answer, into: new)
            } catch {
                try? store.keep(draft: "", of: new)
                throw error
            }
        }
        return new
    }
}
