import Foundation
import GRDB

extension Store {
    /// Where the copy is, to follow the server from there.
    struct Place: Equatable, Sendable {
        var epoch: String
        var revision: Int
    }

    func place() throws -> Place? {
        try database.read { db in
            try Row.fetchOne(db, sql: "SELECT epoch, rev FROM sync").map { Place(epoch: $0["epoch"], revision: $0["rev"]) }
        }
    }

    /// What a change did, for those who keep something else than the database.
    package struct Applied: Equatable, Sendable {
        /// Conversations that moved, and whose messages have to be asked for again.
        var unfilled: Set<String> = []
        /// Answers that are not being written.
        var settled: Set<String> = []
        var hasDeleted = false
        /// Those that were deleted, alone or with their messages: their copies go too.
        var files: [String] = []
    }

    // MARK: From the stream

    /// A `change`, with its number, in one transaction.
    @discardableResult
    package func apply(change data: Data, revision: Int) async throws -> Applied {
        try await database.write { db in
            let change = try JSONSerialization.object(data)
            var applied = Applied()
            // First what was deleted: something may have been made since with the same id.
            for deleted in change["deleted"] as? [JSONObject] ?? [] {
                guard let kind = deleted["kind"] as? String, let id = deleted["id"] as? String else { continue }
                applied.files += try Self.files(db, ofDeleted: kind, id)
                try Self.delete(db, kind: kind, id: id)
                applied.hasDeleted = true
            }
            try Self.putObjects(db, change)
            var touched: Set<String> = []
            for object in change["conversations"] as? [JSONObject] ?? [] {
                guard let id = object["id"] as? String else { continue }
                // One that we did not know was made after the last change: all its messages are in this one.
                try Self.put(db, conversation: object, filled: true)
                touched.insert(id)
            }
            var runs: [String: Run] = [:]
            for object in change["messages"] as? [JSONObject] ?? [] {
                for file in object["files"] as? [JSONObject] ?? [] where file["deleted"] as? Bool == true {
                    if let id = file["id"] as? String { applied.files.append(id) }
                }
                guard let id = object["id"] as? String, let conversation = object["conversation"] as? String,
                      let position = object["position"] as? Int else { continue }
                if object["status"] as? String != "running" { applied.settled.insert(id) }
                let run: Run
                if let known = runs[conversation] {
                    run = known
                } else if let found = try Run(db, conversation) {
                    (run, runs[conversation]) = (found, found)
                } else {
                    continue
                }
                touched.insert(conversation)
                guard run.isFilled else {
                    applied.unfilled.insert(conversation)
                    continue
                }
                // Older than what we have: it comes with its page.
                if let first = run.first, position < first { continue }
                try Self.put(db, message: object)
            }
            for conversation in touched {
                try db.execute(sql: "UPDATE conversations SET touched = ? WHERE id = ?", arguments: [revision, conversation])
                // All that was here is erased, but the server may have older messages: this is no run up to its last one.
                try db.execute(sql: """
                    UPDATE conversations SET filled = 0 WHERE id = ?1 AND filled AND json ->> '$.rev' > 0
                    AND NOT EXISTS (SELECT 1 FROM messages WHERE conversation_id = ?1)
                    """, arguments: [conversation])
                if db.changesCount > 0 { applied.unfilled.insert(conversation) }
                try Self.edit(db, conversation)
            }
            if let settings = change["settings"] as? JSONObject {
                try db.execute(sql: "UPDATE sync SET settings = ?", arguments: [JSONSerialization.text(settings)])
            }
            try db.execute(sql: "UPDATE sync SET rev = ?", arguments: [revision])
            return applied
        }
    }

    /// The messages of a conversation that are here.
    struct Run {
        let isFilled: Bool
        /// The position of its beginning.
        let first: Int?

        init?(_ db: Database, _ conversation: String) throws {
            guard let row = try Row.fetchOne(db, sql: """
                SELECT filled, (SELECT min(position) FROM messages WHERE conversation_id = c.id) AS first
                FROM conversations c WHERE id = ?
                """, arguments: [conversation]) else { return nil }
            (isFilled, first) = (row["filled"], row["first"])
        }
    }

    private static func delete(_ db: Database, kind: String, id: String) throws {
        switch kind {
        case "conversation": try forget(db, conversation: id)
        case "message":
            try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [id])
            // The server had it, even if its answer to us was lost: sent again, it would come back.
            try db.execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [id])
        case "agent": try db.execute(sql: "DELETE FROM agents WHERE id = ?", arguments: [id])
        case "task": try db.execute(sql: "DELETE FROM tasks WHERE id = ?", arguments: [id])
        case "device": try db.execute(sql: "DELETE FROM devices WHERE id = ?", arguments: [id])
        default: break
        }
    }

    /// The server does not have it. A message that waits here is not lost for all that: it stays, and will make it again.
    private static func forget(_ db: Database, conversation: String) throws {
        try db.execute(sql: """
            DELETE FROM outbox WHERE conversation_id = ? AND (kind != 'message' OR id IN (SELECT id FROM messages))
            """, arguments: [conversation])
        try db.execute(sql: "DELETE FROM conversations WHERE id = ?", arguments: [conversation])
        try db.execute(sql: "DELETE FROM drafts WHERE conversation_id = ?", arguments: [conversation])
        try adoptOrphans(db)
    }

    private static func putObjects(_ db: Database, _ data: JSONObject) throws {
        for agent in data["agents"] as? [JSONObject] ?? [] {
            try db.execute(sql: """
                INSERT INTO agents (id, position, json) VALUES (?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET position = excluded.position, json = excluded.json
                """, arguments: [agent["id"] as? String, agent["position"] as? Int ?? 0, JSONSerialization.text(agent)])
        }
        for table in ["tasks", "devices"] {
            for object in data[table] as? [JSONObject] ?? [] {
                try db.execute(sql: "INSERT OR REPLACE INTO \(table) (id, json) VALUES (?, ?)",
                               arguments: [object["id"] as? String, JSONSerialization.text(object)])
            }
        }
    }

    /// `filled` is for one that is not here yet. Its columns come with `edit`.
    private static func put(_ db: Database, conversation: JSONObject, filled: Bool) throws {
        try db.execute(sql: """
            INSERT INTO conversations (id, agent_id, title, origin, pinned, locked, archived, active_at, json, filled, touched)
            VALUES (?, '', '', '', 0, 0, 0, 0, ?, ?, 0) ON CONFLICT (id) DO UPDATE SET json = excluded.json
            """, arguments: [conversation["id"] as? String, JSONSerialization.text(conversation), filled])
    }

    /// Never an older version over a newer one: a page may have left before the last change.
    static func put(_ db: Database, message: JSONObject) throws {
        try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, position, rev, text, json) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT (id) DO UPDATE SET position = excluded.position, rev = excluded.rev, text = excluded.text,
                json = excluded.json WHERE excluded.rev >= rev
            """, arguments: [
                message["id"] as? String, message["conversation"] as? String, message["position"] as? Int,
                message["rev"] as? Int ?? 0, message["text"] as? String ?? "", JSONSerialization.text(message),
            ])
    }

    // MARK: From bootstrap

    /// Starts again from everything but the messages. Those that are here are only good to be read until their page comes.
    package func restart(from data: Data) async throws {
        try await database.write { db in
            let everything = try JSONSerialization.object(data)
            guard let epoch = everything["epoch"] as? String, let revision = everything["rev"] as? Int else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            let conversations = everything["conversations"] as? [JSONObject] ?? []
            let present = Set(conversations.compactMap { $0["id"] as? String })
            for id in try String.fetchAll(db, sql: "SELECT id FROM conversations") where !present.contains(id) {
                try Self.forget(db, conversation: id)
            }
            for table in ["agents", "tasks", "devices", "sync"] { try db.execute(sql: "DELETE FROM \(table)") }
            try Self.putObjects(db, everything)
            for conversation in conversations { try Self.put(db, conversation: conversation, filled: false) }
            // Those that the server does not know have all their messages in the outbox.
            try db.execute(sql: "UPDATE conversations SET touched = ?, filled = json ->> '$.rev' = 0", arguments: [revision])
            for id in present { try Self.edit(db, id) }
            try db.execute(sql: "INSERT INTO sync (epoch, rev, settings) VALUES (?, ?, ?)", arguments: [
                epoch, revision, JSONSerialization.text(everything["settings"] as? JSONObject ?? [:]),
            ])
        }
    }

    func keep(settings: ServerSettings) async throws {
        try await database.write { db in
            try db.execute(sql: "UPDATE sync SET settings = ?", arguments: [String(decoding: Wire.encode(settings), as: UTF8.self)])
        }
    }

    // MARK: From pages

    /// Among the most recent ones, those whose messages have to be asked for: there is then something to read offline.
    func unfilled(among count: Int) throws -> [String] {
        try database.read { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM (SELECT id, filled, active_at FROM conversations ORDER BY active_at DESC LIMIT ?)
                WHERE NOT filled ORDER BY active_at DESC
                """, arguments: [count])
        }
    }

    /// The state of a conversation before one of its pages is asked for.
    struct Mark: Equatable, Sendable {
        var isFilled: Bool
        var touched: Int
        var first: Int?
    }

    func mark(_ conversation: String) throws -> Mark? {
        try database.read { try Self.mark($0, conversation) }
    }

    private static func mark(_ db: Database, _ conversation: String) throws -> Mark? {
        guard let run = try Run(db, conversation) else { return nil }
        let touched = try Int.fetchOne(db, sql: "SELECT touched FROM conversations WHERE id = ?", arguments: [conversation]) ?? 0
        return Mark(isFilled: run.isFilled, touched: touched, first: run.first)
    }

    /// Adds a page: the last one, in place of all that was here, or the one before `mark.first`. Null when the conversation
    /// moved since `mark`: the page may miss that, and has to be asked for again. Otherwise the number of messages.
    func add(page data: Data, to conversation: String, since mark: Mark) async throws -> Int? {
        try await database.write { db in
            guard try Self.mark(db, conversation) == mark else { return nil }
            let messages = try JSONSerialization.object(data)["messages"] as? [JSONObject] ?? []
            if !mark.isFilled {
                try db.execute(sql: "DELETE FROM messages WHERE conversation_id = ?", arguments: [conversation])
                try db.execute(sql: "UPDATE conversations SET filled = 1 WHERE id = ?", arguments: [conversation])
            }
            for message in messages { try Self.put(db, message: message) }
            return messages.count
        }
    }
}
