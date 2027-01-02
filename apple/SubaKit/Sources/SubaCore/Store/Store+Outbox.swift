import Foundation
import GRDB

/// Something that the user did, and that the server does not have yet.
struct OutboxItem: Equatable, Sendable {
    enum Kind: String, Sendable { case message, block, conversation, read }

    var n: Int64
    var id: String
    var conversation: String?
    var kind: Kind
    var body: String
    /// The last revision that its conversation had seen when this was read.
    var touched = 0

    /// A block has one answer at a time.
    static func id(ofBlock block: String) -> String { "block-\(block)" }
}

extension Store {
    // MARK: What the user does

    /// It is on the screen at once, and leaves when it can. The first message of a conversation makes it, here as there.
    public func send(_ message: OutgoingMessage, to conversation: String, at date: Date = .now, isTyped: Bool = true) throws {
        try database.write { db in
            var message = message
            // For the server too, in case it does not know the conversation, or not any more.
            if message.agent == nil {
                message.agent = try String.fetchOne(db, sql: "SELECT agent_id FROM conversations WHERE id = ?",
                                                    arguments: [conversation])
            }
            try Self.enqueue(db, .message, id: message.id, conversation, message, at: date)
            try Self.keepUploads(db, message.files ?? [])
            try Self.adoptOrphans(db)
            try Self.edit(db, conversation)
            // A voice note leaves what is being written beside it.
            if isTyped, !message.text.isEmpty {
                try db.execute(sql: "DELETE FROM drafts WHERE conversation_id = ?", arguments: [conversation])
            }
        }
    }

    public func change(_ conversations: [String], _ changes: ConversationChanges) throws {
        try database.write { db in
            for conversation in conversations {
                try Self.enqueue(db, .conversation, id: newID(), conversation, changes)
                try Self.edit(db, conversation)
            }
        }
    }

    /// Does nothing when it is already read up to there.
    public func markRead(_ conversation: String, through position: Int) throws {
        try database.write { db in
            guard let known = try Self.conversation(db, conversation), known.readThrough < position else { return }
            try Self.enqueue(db, .read, id: "read-\(conversation)", conversation, ["position": position])
            try Self.edit(db, conversation)
        }
    }

    /// The last answer replaces one that has not left yet. A secret never goes through here.
    public func answer(_ block: String, in conversation: String, _ answer: BlockAnswer) throws {
        if case .secret = answer { preconditionFailure("the value of a secret is never written on the iPhone") }
        try database.write { db in
            try Self.enqueue(db, .block, id: OutboxItem.id(ofBlock: block), conversation, answer.body)
        }
    }

    /// For what the server refused.
    public func retry(_ id: String) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE outbox SET error = NULL WHERE id = ?", arguments: [id])
        }
    }

    /// Gives up. A conversation that had nothing else goes with it.
    public func discard(_ id: String) throws {
        try database.write { db in
            let conversation = try String.fetchOne(db, sql: "SELECT conversation_id FROM outbox WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [id])
            guard let conversation else { return }
            try Self.forgetIfUnknown(db, conversation)
            try Self.edit(db, conversation)
        }
    }

    /// They were deleted on the server. What waited to leave goes with them, or it would make them again.
    func forget(_ conversations: [String]) throws {
        let ids = StatementArguments(conversations), marks = databaseQuestionMarks(count: conversations.count)
        try database.write { db in
            for table in ["outbox", "drafts"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE conversation_id IN (\(marks))", arguments: ids)
            }
            try db.execute(sql: "DELETE FROM conversations WHERE id IN (\(marks))", arguments: ids)
        }
    }

    private static func enqueue(
        _ db: Database, _ kind: OutboxItem.Kind, id: String, _ conversation: String, _ body: some Encodable, at date: Date = .now
    ) throws {
        try db.execute(sql: """
            INSERT INTO outbox (id, conversation_id, kind, body, created_at) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT (id) DO UPDATE SET body = excluded.body, error = NULL
            """, arguments: [id, conversation, kind.rawValue, String(decoding: Wire.encode(body), as: UTF8.self),
                             date.timeIntervalSince1970])
    }

    /// A message waits for a conversation that is not here: a new one, or one that an update of the app or another device
    /// erased. It is made from the message.
    static func adoptOrphans(_ db: Database) throws {
        let orphans = try Row.fetchAll(db, sql: """
            SELECT conversation_id, body, min(n), created_at FROM outbox WHERE kind = 'message'
            AND conversation_id NOT IN (SELECT id FROM conversations) GROUP BY conversation_id
            """)
        for row in orphans {
            let message = try Wire.decode(OutgoingMessage.self, from: Data((row["body"] as String).utf8))
            // The server gives it the name of its neutral agent too.
            let agent = message.opening != true ? nil : try String.fetchOne(
                db, sql: "SELECT json ->> '$.name' FROM agents WHERE id = ?", arguments: [message.agent])
            let id: String = row["conversation_id"], words = [agent ?? "", message.text, message.shared ?? "", message.files?.first?.name ?? ""]
            let conversation = Conversation(
                id: id, choice: .init(agent: message.agent ?? "", backend: message.backend, model: message.model, effort: message.effort),
                title: ConversationChanges.tidy(words.first { !$0.isEmpty } ?? ""),
                at: Date(timeIntervalSince1970: row["created_at"]))
            try db.execute(sql: """
                INSERT INTO conversations (id, agent_id, title, origin, pinned, locked, archived, active_at, json, filled, touched)
                VALUES (?, '', '', '', 0, 0, 0, 0, ?, 1, 0)
                """, arguments: [id, String(decoding: Wire.encode(conversation), as: UTF8.self)])
            try edit(db, id)
        }
    }

    /// Puts what waits in the outbox over what the server said, and the columns in line with it.
    static func edit(_ db: Database, _ id: String) throws {
        guard let json = try String.fetchOne(db, sql: "SELECT json FROM conversations WHERE id = ?", arguments: [id]) else { return }
        var conversation = try Wire.decode(Conversation.self, from: Data(json.utf8)), isEdited = false
        for item in try Row.fetchAll(db, sql: """
            SELECT kind, body, created_at FROM outbox WHERE conversation_id = ? AND kind != 'block'
            AND id NOT IN (SELECT id FROM messages) ORDER BY n
            """, arguments: [id]) {
            let body = Data((item["body"] as String).utf8)
            switch item["kind"] as String {
            case "message":
                let message = try Wire.decode(OutgoingMessage.self, from: body)
                if !message.text.isEmpty { conversation.preview = String(message.text.tidy.prefix(140)) }
                conversation.activeAt = max(conversation.activeAt, Date(timeIntervalSince1970: item["created_at"]))
                conversation.archived = false
            case "conversation":
                conversation.apply(try Wire.decode(ConversationChanges.self, from: body))
            case "read":
                let position = try Wire.decode([String: Int].self, from: body)["position"] ?? 0
                if position > conversation.readThrough { (conversation.readThrough, conversation.unread) = (position, 0) }
            default: continue
            }
            isEdited = true
        }
        try db.execute(sql: """
            UPDATE conversations SET agent_id = ?, title = ?, origin = ?, task = ?, chief = ?, pinned = ?, locked = ?, archived = ?,
                active_at = ?, edited = ? WHERE id = ?
            """, arguments: [
                conversation.agent, conversation.title, conversation.origin, conversation.task, conversation.chief,
                conversation.pinned, conversation.locked, conversation.archived, conversation.activeAt.timeIntervalSince1970,
                isEdited ? String(decoding: Wire.encode(conversation), as: UTF8.self) : nil, id,
            ])
    }

    // MARK: Sending it

    /// The conversations where something waits to leave.
    func waitingConversations() throws -> [String] {
        try database.read { db in
            try String.fetchAll(db, sql: """
                SELECT conversation_id FROM outbox WHERE error IS NULL AND conversation_id IS NOT NULL
                GROUP BY conversation_id ORDER BY min(n)
                """)
        }
    }

    /// The oldest thing that waits in a conversation. What was refused does not hold back the rest.
    func next(in conversation: String) throws -> OutboxItem? {
        try database.read { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT * FROM outbox WHERE conversation_id = ? AND error IS NULL ORDER BY n LIMIT 1",
                arguments: [conversation]), var item = Self.item(row) else { return nil }
            item.touched = try Int.fetchOne(db, sql: "SELECT touched FROM conversations WHERE id = ?", arguments: [conversation]) ?? 0
            return item
        }
    }

    func outboxItem(_ id: String) throws -> OutboxItem? {
        try database.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM outbox WHERE id = ?", arguments: [id]).flatMap(Self.item)
        }
    }

    private static func item(_ row: Row) -> OutboxItem? {
        OutboxItem.Kind(rawValue: row["kind"]).map {
            OutboxItem(n: row["n"], id: row["id"], conversation: row["conversation_id"], kind: $0, body: row["body"])
        }
    }

    /// The server has it. `answer` is what it said.
    func acknowledge(_ item: OutboxItem, _ answer: Data) async throws {
        try await database.write { db in
            // Another answer to the same block, or a later reading, may have taken its place meanwhile: it still has to leave.
            try db.execute(sql: "DELETE FROM outbox WHERE id = ? AND body = ?", arguments: [item.id, item.body])
            guard let conversation = item.conversation, let run = try Run(db, conversation),
                  let known = try Row.fetchOne(db, sql: "SELECT touched, json ->> '$.rev' AS rev FROM conversations WHERE id = ?",
                                               arguments: [conversation]) else { return }
            // What was edited here stays until the stream brings the conversation as the server now has it, or it would go
            // back to what it was for an instant. Unless it did already.
            var hasCome = known["touched"] as Int > item.touched
            if item.kind == .message || item.kind == .block {
                var message = try JSONSerialization.object(answer)
                let position = message["position"] as? Int ?? 0
                // Only this answer has them: the message is kept as the stream gives it.
                let uploads = message.removeValue(forKey: "uploads") as? [JSONObject] ?? []
                // The stream may be further than this answer. If it did not bring the message, it is because it was erased since.
                let told = try Int.fetchOne(db, sql: "SELECT rev FROM sync") ?? 0
                // A run that is not filled is replaced by its page anyway: until then, the message stays on the screen.
                if !run.isFilled || (message["rev"] as? Int ?? 0 > told && position >= run.first ?? 0) {
                    try Self.put(db, message: message)
                }
                for upload in uploads {
                    try db.execute(sql: "UPDATE uploads SET upload_key = ? WHERE file_id = ?",
                                   arguments: [upload["key"] as? String, upload["id"] as? String])
                }
                hasCome = known["rev"] as Int >= message["rev"] as? Int ?? 0
            }
            if hasCome { try Self.edit(db, conversation) }
            try Self.forgetIfUnknown(db, conversation)
        }
    }

    /// A conversation that the server does not know, and that has nothing left to tell it.
    private static func forgetIfUnknown(_ db: Database, _ conversation: String) throws {
        try db.execute(sql: """
            DELETE FROM conversations WHERE id = ?1 AND json ->> '$.rev' = 0
            AND NOT EXISTS (SELECT 1 FROM outbox WHERE conversation_id = ?1 AND kind = 'message')
            AND NOT EXISTS (SELECT 1 FROM messages WHERE conversation_id = ?1)
            """, arguments: [conversation])
    }

    /// The server will never have it as it is. A message, or an answer to a block, says so on the screen. Null: it is
    /// forgotten, and what the server says is what counts.
    func refuse(_ item: OutboxItem, _ error: String?) async throws {
        try await database.write { db in
            if let error {
                try db.execute(sql: "UPDATE outbox SET error = ? WHERE id = ? AND body = ?", arguments: [error, item.id, item.body])
            } else {
                try db.execute(sql: "DELETE FROM outbox WHERE id = ? AND body = ?", arguments: [item.id, item.body])
            }
            if let conversation = item.conversation { try Self.edit(db, conversation) }
        }
    }
}
