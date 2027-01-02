import Foundation
import GRDB

/// A conversation that works for another one, its chief, as the chief shows it.
public struct SubAgent: Identifiable, Equatable, Sendable {
    public var conversation: Conversation
    /// The last one. Null: it waits for its turn, or its messages are not here yet.
    public var answer: Message?
    /// It answers, or something waits for it to.
    public var isAtWork: Bool

    public var id: String { conversation.id }

    public var isAsking: Bool { answer?.isAsking == true }

    fileprivate static let questions = ["question", "phone", "approval"]

    /// The same, for the message `m`.
    static let asks = """
        EXISTS (SELECT 1 FROM json_each(m.json, '$.blocks') b WHERE b.value ->> '$.open'
            AND b.value ->> '$.type' IN (\(questions.map { "'\($0)'" }.joined(separator: ", "))))
        """
}

extension Message {
    /// Its agent waits for the user. After ten minutes it goes on without the answer, and the question stays.
    var isAsking: Bool { blocks.contains { $0.open && SubAgent.questions.contains($0.type) } }
}

extension Store {
    /// Those of a conversation, in the order that they were made.
    public func subAgents(of chief: String) throws -> [SubAgent] {
        try database.read { try Self.subAgents($0, chief) }
    }

    /// The same, at each change.
    public func followingSubAgents(of chief: String) -> some AsyncSequence<[SubAgent], any Error> & Sendable {
        ValueObservation.tracking { try Self.subAgents($0, chief) }.removeDuplicates().values(in: database)
    }

    private static func subAgents(_ db: Database, _ chief: String) throws -> [SubAgent] {
        try Row.fetchAll(db, sql: """
            SELECT coalesce(edited, json) AS json,
                (SELECT json FROM messages WHERE conversation_id = c.id AND json ->> '$.role' = 'agent' ORDER BY position DESC LIMIT 1) AS answer,
                EXISTS (SELECT 1 FROM messages WHERE conversation_id = c.id AND json ->> '$.status' IN ('queued', 'running')) AS works
            FROM conversations c WHERE chief = ? ORDER BY json ->> '$.created_at'
            """, arguments: [chief]).compactMap { row in
            guard let conversation: Conversation = try? Wire.decode(from: Data((row["json"] as String).utf8)) else { return nil }
            let answer = (row["answer"] as String?).flatMap { try? Wire.decode(Message.self, from: Data($0.utf8)) }
            return SubAgent(conversation: conversation, answer: answer, isAtWork: row["works"])
        }
    }
}
