import Foundation
import GRDB

/// A line of the list of conversations.
public struct ConversationRow: Identifiable, Equatable, Sendable {
    public var conversation: Conversation
    /// An agent is writing in it, as far as this iPhone knows.
    public var isAtWork: Bool
    /// The server refused something that was written in it.
    public var isRefused: Bool
    /// The other runs of the same task, that this line stands for: what is unread in them is counted in `conversation`.
    public var others: [String] = []
    /// What its sub-agents do.
    public var crew = Crew.idle

    public enum Crew: Equatable, Sendable {
        case idle, atWork
        /// One of them waits for the user.
        case asking
    }

    public var id: String { conversation.id }
}

public enum ConversationFilter: Hashable, Sendable {
    case all
    /// Without those that a task or a webhook made, which are then in `automatic`.
    case personal, automatic
    case agent(String)
    case archived
    /// All those of a task, archived or not.
    case runs(of: String)

    fileprivate var isAutomatic: Bool? {
        switch self {
        case .personal: false
        case .automatic: true
        default: nil
        }
    }
}

/// A conversation as the database has it: what its list has to show, without the text of the messages.
public struct MessageThread: Equatable, Sendable {
    /// Enough to know whether a message changed.
    public struct Header: Equatable, Sendable {
        public var id: String
        public var position: Int
        public var rev: Int
    }

    /// A message that waits in the outbox.
    public struct Pending: Equatable, Sendable {
        public var message: OutgoingMessage
        public var createdAt: Date
        /// Why the server refused it.
        public var error: String?
    }

    /// Null: nothing was ever written in it, or it was deleted.
    public var conversation: Conversation?
    /// Its last messages are here. Otherwise they have to be asked for, and those that are here may be old.
    public var isFilled: Bool
    /// By position.
    public var messages: [Header]
    /// In the order they were written.
    public var pending: [Pending]
    /// An answer to a block that the server does not have.
    public struct Answer: Equatable, Sendable {
        public var answer: BlockAnswer?
        /// Why the server refused it. Null: it is on its way.
        public var error: String?
    }

    /// By block. `Client.retry(block:)` and `discard(block:)` are for those that were refused.
    public var answers: [String: Answer]
}

extension Store {
    // MARK: Small tables

    public struct Catalog: Equatable, Sendable {
        /// The first one is the default agent.
        public var agents: [Agent] = []
        public var tasks: [ScheduledTask] = []
        public var devices: [Device] = []
        /// Null until the server gave them.
        public var settings: ServerSettings?
    }

    public func catalog() throws -> Catalog {
        try database.read(Self.catalog)
    }

    func task(_ id: String) throws -> ScheduledTask? {
        try database.read { try Self.objects($0, "SELECT json FROM tasks WHERE id = ?", [id]).first }
    }

    /// All its runs are in a conversation that is locked, and has its name.
    public func isLocked(_ task: ScheduledTask) throws -> Bool {
        try !task.hasRuns && task.conversation.flatMap(conversation)?.locked == true
    }

    func catalogs() -> AsyncValueObservation<Catalog> {
        ValueObservation.tracking(Self.catalog).removeDuplicates().values(in: database)
    }

    @Sendable private static func catalog(_ db: Database) throws -> Catalog {
        Catalog(
            agents: Agent.ordered(try objects(db, "SELECT json FROM agents ORDER BY position")),
            tasks: try objects(db, "SELECT json FROM tasks ORDER BY json ->> '$.name' COLLATE NOCASE"),
            devices: try objects(db, "SELECT json FROM devices ORDER BY json ->> '$.created_at'"),
            settings: try objects(db, "SELECT settings FROM sync").first)
    }

    /// One that cannot be read is left out, rather than all of them.
    private static func objects<Object: Decodable>(_ db: Database, _ sql: String, _ arguments: StatementArguments = []) throws -> [Object] {
        try String.fetchAll(db, sql: sql, arguments: arguments).compactMap { try? Wire.decode(from: Data($0.utf8)) }
    }

    // MARK: Conversations

    static func conversation(_ db: Database, _ id: String) throws -> Conversation? {
        try objects(db, "SELECT coalesce(edited, json) FROM conversations WHERE id = ?", [id]).first
    }

    public func conversation(_ id: String) throws -> Conversation? {
        try database.read { try Self.conversation($0, id) }
    }

    func conversationIDs() throws -> [String] {
        try database.read { try String.fetchAll($0, sql: "SELECT id FROM conversations") }
    }

    /// The conversation of a message that is here.
    public func conversation(of message: String) throws -> String? {
        try database.read { db in
            try String.fetchOne(db, sql: "SELECT conversation_id FROM messages WHERE id = ?", arguments: [message])
        }
    }

    /// The pinned ones first, then the latest, with one line for all the runs of a task. Except in `runs`: the latest run first,
    /// then those that are archived. Never the sub-agents: see `subAgents(of:)`.
    public func conversations(_ filter: ConversationFilter) throws -> [ConversationRow] {
        try database.read { try Self.conversations($0, filter) }
    }

    public func following(_ filter: ConversationFilter) -> some AsyncSequence<[ConversationRow], any Error> & Sendable {
        ValueObservation.tracking { try Self.conversations($0, filter) }.removeDuplicates().values(in: database)
    }

    private static func conversations(_ db: Database, _ filter: ConversationFilter) throws -> [ConversationRow] {
        let agent = if case .agent(let id) = filter { id } else { String?.none }
        let task = if case .runs(let id) = filter { id } else { String?.none }
        let rows = try Row.fetchAll(db, sql: """
            SELECT coalesce(edited, json) AS json,
                EXISTS (SELECT 1 FROM messages WHERE conversation_id = c.id AND json ->> '$.status' = 'running') AS works,
                EXISTS (SELECT 1 FROM outbox WHERE conversation_id = c.id AND error IS NOT NULL) AS refused,
                (SELECT max(\(SubAgent.asks)) FROM conversations s JOIN messages m ON m.conversation_id = s.id
                    WHERE s.chief = c.id AND m.json ->> '$.status' = 'running') AS crew
            FROM conversations c WHERE chief IS NULL AND (?4 IS NULL AND archived = ?1 OR task = ?4) AND (?2 IS NULL OR agent_id = ?2)
                AND (?3 IS NULL OR (origin != 'app') = ?3)
            ORDER BY \(task == nil ? "pinned DESC, active_at DESC" : "archived, json ->> '$.created_at' DESC")
            """, arguments: [filter == .archived, agent, filter.isAutomatic, task]).compactMap { row -> ConversationRow? in
            guard let conversation: Conversation = try? Wire.decode(from: Data((row["json"] as String).utf8)) else { return nil }
            let asks: Bool? = row["crew"]
            return ConversationRow(conversation: conversation, isAtWork: row["works"], isRefused: row["refused"],
                                   crew: asks.map { $0 ? .asking : .atWork } ?? .idle)
        }
        return filter == .archived || task != nil ? rows : oneByTask(rows)
    }

    /// The latest run stands for the others, even when one of them is pinned.
    private static func oneByTask(_ rows: [ConversationRow]) -> [ConversationRow] {
        guard rows.contains(where: { $0.conversation.task != nil }) else { return rows }
        var lines: [ConversationRow] = [], places: [String: Int] = [:]
        for row in rows.sorted(by: { $0.conversation.activeAt > $1.conversation.activeAt }) {
            if let task = row.conversation.task, let place = places[task] {
                lines[place].others.append(row.id)
                lines[place].conversation.unread += row.conversation.unread
                lines[place].conversation.pinned = lines[place].conversation.pinned || row.conversation.pinned
            } else {
                if let task = row.conversation.task { places[task] = lines.count }
                lines.append(row)
            }
        }
        return lines.filter(\.conversation.pinned) + lines.filter { !$0.conversation.pinned }
    }

    /// The tasks with a result that was not read, where touching them leads.
    public func unreadTasks() -> some AsyncSequence<Set<String>, any Error> & Sendable {
        ValueObservation.tracking { try Self.unreadTasks($0) }.removeDuplicates().values(in: database)
    }

    static func unreadTasks(_ db: Database) throws -> Set<String> {
        try String.fetchSet(db, sql: """
            SELECT t.id FROM tasks t JOIN conversations c ON c.id = t.json ->> '$.conversation' OR (c.task = t.id AND t.json ->> '$.runs' = 'apart')
            WHERE NOT c.archived AND coalesce(c.edited, c.json) ->> '$.unread' > 0
            """)
    }

    // MARK: Messages

    public func thread(_ conversation: String) throws -> MessageThread {
        try database.read { try Self.thread($0, conversation) }
    }

    /// The same, at each change.
    public func following(_ conversation: String) -> some AsyncSequence<MessageThread, any Error> & Sendable {
        ValueObservation.tracking { try Self.thread($0, conversation) }.removeDuplicates().values(in: database)
    }

    private static func thread(_ db: Database, _ id: String) throws -> MessageThread {
        let headers = try Row.fetchAll(
            db, sql: "SELECT id, position, rev FROM messages WHERE conversation_id = ? ORDER BY position", arguments: [id]
        ).map { MessageThread.Header(id: $0["id"], position: $0["position"], rev: $0["rev"]) }
        var pending: [MessageThread.Pending] = [], answers: [String: MessageThread.Answer] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT id, kind, body, error, created_at FROM outbox WHERE conversation_id = ? AND kind IN ('message', 'block')
            AND id NOT IN (SELECT id FROM messages WHERE conversation_id = ?1) ORDER BY n
            """, arguments: [id]) {
            let body = Data((row["body"] as String).utf8)
            if row["kind"] == OutboxItem.Kind.message.rawValue {
                pending.append(MessageThread.Pending(
                    message: try Wire.decode(from: body), createdAt: Date(timeIntervalSince1970: row["created_at"]), error: row["error"]))
            } else {
                answers[String((row["id"] as String).dropFirst("block-".count))] = .init(
                    answer: BlockAnswer(state: try Wire.decode(from: body)), error: row["error"])
            }
        }
        return MessageThread(
            conversation: try conversation(db, id),
            isFilled: try Bool.fetchOne(db, sql: "SELECT filled FROM conversations WHERE id = ?", arguments: [id]) ?? true,
            messages: headers, pending: pending, answers: answers)
    }

    /// Whole messages, by position.
    public func messages(_ ids: [String]) throws -> [Message] {
        guard !ids.isEmpty else { return [] }
        return try database.read { db in
            try Self.objects(db, "SELECT json FROM messages WHERE id IN (\(databaseQuestionMarks(count: ids.count))) ORDER BY position",
                             StatementArguments(ids))
        }
    }

    /// The last one before this position. Null: none is here.
    func answer(before position: Int, in conversation: String) throws -> String? {
        try database.read { db in
            try String.fetchOne(db, sql: """
                SELECT id FROM messages WHERE conversation_id = ? AND position < ? AND json ->> '$.role' = 'agent'
                ORDER BY position DESC LIMIT 1
                """, arguments: [conversation, position])
        }
    }

    // MARK: Drafts

    public func draft(_ conversation: String) throws -> String {
        try database.read { db in
            try String.fetchOne(db, sql: "SELECT text FROM drafts WHERE conversation_id = ?", arguments: [conversation]) ?? ""
        }
    }

    public func keep(draft text: String, of conversation: String) throws {
        try database.write { db in
            if text.isEmpty {
                try db.execute(sql: "DELETE FROM drafts WHERE conversation_id = ?", arguments: [conversation])
            } else {
                try db.execute(sql: "INSERT OR REPLACE INTO drafts (conversation_id, text) VALUES (?, ?)", arguments: [conversation, text])
            }
        }
    }

    /// Nothing of it stays on the disk, nor of what was there before the last words.
    public func forget(draft conversation: String) throws {
        try keep(draft: "", of: conversation)
        try emptyJournal()
    }

    // MARK: Search

    /// The same search as the server's, among what is here: titles first, then messages, the latest first. Each word is the
    /// beginning of one. In a `conversation`, which is open, only its messages, and what they say even if it is locked.
    public func search(_ text: String, agent: String? = nil, in conversation: String? = nil, limit: Int = 50) throws -> [Found] {
        let words = text.precomposedStringWithCanonicalMapping.matches(of: /\w+/).map(\.output)
        guard !words.isEmpty else { return [] }
        let query = words.map { "\"\($0)\"*" }.joined(separator: " ")
        return try database.read { db in
            let titles = conversation != nil ? [] : try Row.fetchAll(db, sql: """
                SELECT c.id, c.title, c.active_at AS at, c.locked, NULL AS message, '' AS extract, 0 AS n, NULL AS source
                FROM titles_fts JOIN conversations c ON c.n = titles_fts.rowid
                WHERE titles_fts MATCH ?1 AND (?2 IS NULL OR c.agent_id = ?2) ORDER BY c.active_at DESC LIMIT ?3
                """, arguments: [query, agent, limit])
            let messages = try Row.fetchAll(db, sql: """
                SELECT c.id, c.title, m.json ->> '$.created_at' AS at, c.locked, m.id AS message, m.n, m.json ->> '$.source' AS source,
                    iif(c.locked AND ?4 IS NULL, '', snippet(messages_fts, 0, '', '', '…', 24)) AS extract
                FROM messages_fts JOIN messages m ON m.n = messages_fts.rowid JOIN conversations c ON c.id = m.conversation_id
                WHERE messages_fts MATCH ?1 AND (?2 IS NULL OR c.agent_id = ?2) AND (?4 IS NULL OR c.id = ?4)
                    AND (m.json ->> '$.sender' IS NULL OR m.json ->> '$.kind' != 'event')
                ORDER BY at DESC, c.locked, source IS NOT NULL LIMIT ?3
                """, arguments: [query, agent, limit - titles.count, conversation])
            var known: Set<String> = []  // of a message and its copies, one is enough
            return (titles + messages).map { row in
                Found(conversation: row["id"], title: (row["title"] as String).inUserWords, at: Date(timeIntervalSince1970: row["at"] ?? 0), locked: row["locked"],
                      message: row["message"], extract: row["extract"], n: row["n"], source: row["source"])
            }.filter { known.insert($0.original).inserted }
        }
    }
}

extension Store {
    // MARK: For the extensions

    func snapshots() -> AsyncValueObservation<SharedFolder.Snapshot> {
        ValueObservation.tracking { db in
            let agents: [Agent] = try Self.objects(db, "SELECT json FROM agents ORDER BY position")
            let recent = try Row.fetchAll(db, sql: """
                SELECT id, title, agent_id FROM conversations WHERE NOT locked AND NOT archived AND chief IS NULL
                ORDER BY active_at DESC LIMIT 10
                """)
            return SharedFolder.Snapshot(
                agents: Agent.ordered(agents).map { .init(id: $0.id, name: $0.name, description: $0.description, avatar: $0.avatar, backend: $0.backend) },
                conversations: recent.map { .init(id: $0["id"], title: ($0["title"] as String).inUserWords, agent: $0["agent_id"]) })
        }.removeDuplicates().values(in: database)
    }
}
