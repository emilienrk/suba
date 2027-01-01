import Foundation
import GRDB

/// The work under way in a conversation, for its Live Activity.
public struct Turn: Equatable, Sendable {
    /// Null when it was deleted.
    public var conversation: Conversation?
    /// The last one, over or not.
    public var answer: Message?
    /// The last message of the user, when no answer has taken it yet.
    public var waiting: String?
    /// The server has that message.
    public var hasLeft: Bool

    public var isAtWork: Bool { waiting != nil || answer?.isUnderWay == true }
    /// A message of the turn that the server knows.
    public var known: String? { answer?.isUnderWay == true ? answer?.id : hasLeft ? waiting : nil }

    init(conversation: Conversation?, last: [Message], leaving: String?) {
        self.conversation = conversation
        answer = last.last { $0.role == .agent }
        let queued = last.last { $0.role == .user && [.waiting, .queued].contains($0.status) }?.id
        (waiting, hasLeft) = (queued ?? leaving, queued != nil)
    }

    /// Of an incognito conversation, which is not in the database.
    public init(_ room: Live.Room) {
        self.init(conversation: room.conversation, last: room.messages, leaving: nil)
    }
}

/// An open block of the type `phone`, and where it is.
public struct AskedOfPhone: Equatable, Sendable, Identifiable {
    public var block: Block
    public var request: Block.PhoneRequest
    public var message: String
    public var conversation: String

    public var id: String { block.id }
}

extension Store {
    public func turn(_ conversation: String) throws -> Turn {
        try database.read { try Self.turn($0, conversation) }
    }

    /// The same, at each change.
    public func turns(_ conversation: String) -> some AsyncSequence<Turn, any Error> & Sendable {
        ValueObservation.tracking { try Self.turn($0, conversation) }.removeDuplicates().values(in: database)
    }

    private static func turn(_ db: Database, _ id: String) throws -> Turn {
        // What is not over is at the end: no need to read a conversation of two thousand messages.
        let last = try String.fetchAll(db, sql: "SELECT json FROM messages WHERE conversation_id = ? ORDER BY position DESC LIMIT 30",
                                       arguments: [id]).reversed().map { try Wire.decode(Message.self, from: Data($0.utf8)) }
        let leaving = try String.fetchOne(db, sql: """
            SELECT id FROM outbox WHERE conversation_id = ? AND kind = 'message' AND error IS NULL AND id NOT IN (SELECT id FROM messages)
            ORDER BY n DESC LIMIT 1
            """, arguments: [id])
        return Turn(conversation: try conversation(db, id), last: last, leaving: leaving)
    }

    /// For the badge of the app: the conversations with something new, counted like the server does. All the runs of a task
    /// count for one, and the sub-agents for none.
    public func unread() throws -> Int {
        try database.read { try Self.unread($0) }
    }

    /// The same, at each change. Those of the tasks and webhooks only when `isAutomatic`.
    public func followingUnread(isAutomatic: Bool? = nil) -> some AsyncSequence<Int, any Error> & Sendable {
        ValueObservation.tracking { try Self.unread($0, isAutomatic: isAutomatic) }.removeDuplicates().values(in: database)
    }

    private static func unread(_ db: Database, isAutomatic: Bool? = nil) throws -> Int {
        try Int.fetchOne(db, sql: """
            SELECT count(DISTINCT coalesce(task, id)) FROM conversations WHERE NOT archived AND chief IS NULL
                AND coalesce(edited, json) ->> '$.unread' > 0 AND (?1 IS NULL OR (origin != 'app') = ?1)
            """, arguments: [isAutomatic]) ?? 0
    }

    /// Among these, the notifications that have nothing left to say: what they announce was read, answered, put away or deleted, here
    /// or on another device. One whose message is not here yet still has.
    public func settled(among notices: [Notice]) throws -> [Notice] {
        try database.read { db in
            let here = try Int.fetchOne(db, sql: "SELECT rev FROM sync") ?? 0
            return try notices.filter { notice in
                // An answer that ran again has the same name: this copy may still have the former one, which was read.
                if let revision = notice.revision, here < revision { return false }
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT m.json, m.position, coalesce(c.edited, c.json) ->> '$.read_through' AS read, c.archived
                    FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE m.id = ?
                    """, arguments: [notice.message]) else { return try Self.isDeleted(db, notice) }
                let message = try Wire.decode(Message.self, from: Data((row["json"] as String).utf8))
                if let block = notice.block { return message.blocks.first { $0.id == block }?.open != true }
                let position: Int = row["position"], read: Int = row["read"]
                return !message.isUnderWay && (position <= read || row["archived"])
            }
        }
    }

    /// Its message is not here, although this copy is at least as recent as the notification.
    private static func isDeleted(_ db: Database, _ notice: Notice) throws -> Bool {
        guard notice.revision != nil, let position = notice.position else { return false }
        guard let isFilled = try Bool.fetchOne(db, sql: "SELECT filled FROM conversations WHERE id = ?", arguments: [notice.conversation]) else { return true }
        // Without its last messages, the conversation says nothing of this one. Nor when it only has those after it.
        let first = try Int.fetchOne(db, sql: "SELECT min(position) FROM messages WHERE conversation_id = ?", arguments: [notice.conversation])
        return isFilled && first.map { $0 < position } ?? true
    }

    /// This copy has all that the server had written at this revision.
    public func knows(_ revision: Int) -> Bool {
        (try? place()).flatMap(\.self).map { $0.revision >= revision } ?? false
    }

    /// What the agents ask of this iPhone and that nobody has answered, the oldest first. At once, then at each change. Not
    /// what was copied with a conversation: nothing may begin there by itself.
    public func phoneRequests() -> some AsyncSequence<[AskedOfPhone], any Error> & Sendable {
        ValueObservation.tracking(Self.phoneRequests).removeDuplicates().values(in: database)
    }

    @Sendable private static func phoneRequests(_ db: Database) throws -> [AskedOfPhone] {
        let answered = try Set(String.fetchAll(db, sql: "SELECT id FROM outbox WHERE kind = 'block'"))
        return try Row.fetchAll(db, sql: """
            SELECT conversation_id, json FROM messages WHERE instr(json ->> '$.blocks', '"open":true') > 0
            AND json ->> '$.source' IS NULL ORDER BY n
            """).flatMap { row -> [AskedOfPhone] in
            guard let message: Message = try? Wire.decode(from: Data((row["json"] as String).utf8)) else { return [] }
            return message.blocks.compactMap { block in
                guard block.open, !answered.contains(OutboxItem.id(ofBlock: block.id)), case .phone(let request) = block.content else { return nil }
                return AskedOfPhone(block: block, request: request, message: message.id, conversation: row["conversation_id"])
            }
        }
    }

    /// Null while it is not here.
    public func position(of message: String) throws -> Int? {
        try database.read { try Int.fetchOne($0, sql: "SELECT position FROM messages WHERE id = ?", arguments: [message]) }
    }

    /// What the outbox says of something that was put in it.
    public func fate(of item: String) -> Replies.Fate {
        guard let errors = try? database.read({ db in
            try Row.fetchAll(db, sql: "SELECT error FROM outbox WHERE id = ?", arguments: [item]).map { $0["error"] as String? }
        }) else { return .waiting(item) }
        return errors.first.map { $0 == nil ? .waiting(item) : .refused(item) } ?? .sent
    }

    /// Once at first, then after each change, whatever it is.
    public func changes() -> AsyncStream<Void> {
        let (changes, change) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let observation = DatabaseRegionObservation(tracking: .fullDatabase).start(
            in: database, onError: { _ in change.finish() }, onChange: { _ in change.yield() })
        change.onTermination = { _ in observation.cancel() }
        change.yield()
        return changes
    }

    /// True as soon as `condition` is, false when it takes too long.
    public func reaches(_ limit: Duration, _ condition: @escaping @Sendable (Store) -> Bool) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in self.changes() where condition(self) { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return condition(self)
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }
}
