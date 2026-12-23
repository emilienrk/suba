import Foundation
import GRDB

/// The files that have to leave: a row each, from the moment their message is written until the server has all of them. The
/// server says itself which parts it misses, so this does not count them.
extension Store {
    /// In the transaction that keeps their message.
    static func keepUploads(_ db: Database, _ files: [NewFile]) throws {
        for file in files {
            try db.execute(sql: "INSERT OR IGNORE INTO uploads (file_id, part, path) VALUES (?, 0, ?)", arguments: [file.id, file.id])
        }
    }

    /// Those whose message does not wait here any more: the server has it.
    func acceptedUploads() throws -> [String] {
        try database.read { db in
            try String.fetchAll(db, sql: """
                SELECT file_id FROM uploads WHERE file_id NOT IN
                (SELECT value ->> '$.id' FROM outbox, json_each(body, '$.files') WHERE kind = 'message')
                """)
        }
    }

    func uploads() throws -> [String] {
        try database.read { try String.fetchAll($0, sql: "SELECT file_id FROM uploads") }
    }

    func uploadKey(_ file: String) throws -> String? {
        try database.read { try String.fetchOne($0, sql: "SELECT upload_key FROM uploads WHERE file_id = ?", arguments: [file]) }
    }

    func forgetUploads(_ files: [String]) throws {
        try database.write { db in
            for file in files { try db.execute(sql: "DELETE FROM uploads WHERE file_id = ?", arguments: [file]) }
        }
    }

    /// Of a message, wherever it is.
    func files(of message: String) throws -> [String] {
        try database.read { db in
            try String.fetchAll(db, sql: """
                SELECT value ->> '$.id' FROM outbox, json_each(outbox.body, '$.files') WHERE outbox.id = ?1 AND kind = 'message'
                UNION SELECT value ->> '$.id' FROM messages, json_each(messages.json, '$.files') WHERE messages.id = ?1
                """, arguments: [message])
        }
    }

    static func files(_ db: Database, ofDeleted kind: String, _ id: String) throws -> [String] {
        guard let column = ["message": "id", "conversation": "conversation_id"][kind] else { return [] }
        return try String.fetchAll(db, sql: """
            SELECT value ->> '$.id' FROM messages, json_each(messages.json, '$.files') WHERE messages.\(column) = ?
            """, arguments: [id])
    }
}
