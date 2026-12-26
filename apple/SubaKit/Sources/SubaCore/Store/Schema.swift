import GRDB

enum Schema {
    /// A copy of the server. "json" is the object as the server sent it. The other columns are only what we sort, filter or
    /// search on.
    private static let mirror = """
        CREATE TABLE sync (epoch TEXT NOT NULL, rev INTEGER NOT NULL, settings TEXT NOT NULL) STRICT;  -- one row

        CREATE TABLE agents (id TEXT PRIMARY KEY, position INTEGER NOT NULL, json TEXT NOT NULL) STRICT;
        CREATE TABLE tasks (id TEXT PRIMARY KEY, json TEXT NOT NULL) STRICT;
        CREATE TABLE devices (id TEXT PRIMARY KEY, json TEXT NOT NULL) STRICT;
        CREATE TABLE conversations (
            n         INTEGER PRIMARY KEY,
            id        TEXT NOT NULL UNIQUE,
            agent_id  TEXT NOT NULL,
            title     TEXT NOT NULL,
            origin    TEXT NOT NULL,
            task      TEXT,
            chief     TEXT,                        -- of a sub-agent, which is in no list
            pinned    INTEGER NOT NULL,
            locked    INTEGER NOT NULL,
            archived  INTEGER NOT NULL,
            active_at REAL NOT NULL,
            json      TEXT NOT NULL,
            edited    TEXT,                        -- the same with what waits in outbox. The columns above follow it.
            -- Its messages here are an unbroken run up to the last one. 0: ask for the last page before trusting them.
            filled    INTEGER NOT NULL,
            touched   INTEGER NOT NULL             -- the last revision that changed it, or one of its messages
        ) STRICT;
        CREATE INDEX conversations_by_date ON conversations (archived, pinned, active_at);
        CREATE INDEX conversations_by_task ON conversations (task) WHERE task IS NOT NULL;
        CREATE INDEX conversations_by_chief ON conversations (chief) WHERE chief IS NOT NULL;
        CREATE TABLE messages (
            n               INTEGER PRIMARY KEY,
            id              TEXT NOT NULL UNIQUE,
            conversation_id TEXT NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
            position        INTEGER NOT NULL,
            rev             INTEGER NOT NULL,
            text            TEXT NOT NULL,
            json            TEXT NOT NULL          -- with its files and blocks
        ) STRICT;
        CREATE INDEX messages_by_position ON messages (conversation_id, position);
        CREATE INDEX messages_at_work ON messages (conversation_id) WHERE json ->> '$.status' = 'running';
        CREATE INDEX messages_asking ON messages (n) WHERE instr(json ->> '$.blocks', '"open":true') > 0;

        -- Cut like the server's: a search finds the same on both sides.
        CREATE VIRTUAL TABLE messages_fts USING fts5 (
            text, content = 'messages', content_rowid = 'n', tokenize = "unicode61 remove_diacritics 2");
        CREATE VIRTUAL TABLE titles_fts USING fts5 (
            title, content = 'conversations', content_rowid = 'n', tokenize = "unicode61 remove_diacritics 2");
        INSERT INTO messages_fts (messages_fts, rank) VALUES ('secure-delete', 1);
        INSERT INTO titles_fts (titles_fts, rank) VALUES ('secure-delete', 1);
        CREATE TRIGGER messages_fts_insert AFTER INSERT ON messages BEGIN
            INSERT INTO messages_fts (rowid, text) VALUES (new.n, new.text);
        END;
        CREATE TRIGGER messages_fts_delete AFTER DELETE ON messages BEGIN
            INSERT INTO messages_fts (messages_fts, rowid, text) VALUES ('delete', old.n, old.text);
        END;
        CREATE TRIGGER messages_fts_update AFTER UPDATE OF text ON messages WHEN old.text != new.text BEGIN
            INSERT INTO messages_fts (messages_fts, rowid, text) VALUES ('delete', old.n, old.text);
            INSERT INTO messages_fts (rowid, text) VALUES (new.n, new.text);
        END;
        CREATE TRIGGER titles_fts_insert AFTER INSERT ON conversations BEGIN
            INSERT INTO titles_fts (rowid, title) VALUES (new.n, new.title);
        END;
        CREATE TRIGGER titles_fts_delete AFTER DELETE ON conversations BEGIN
            INSERT INTO titles_fts (titles_fts, rowid, title) VALUES ('delete', old.n, old.title);
        END;
        CREATE TRIGGER titles_fts_update AFTER UPDATE OF title ON conversations WHEN old.title != new.title BEGIN
            INSERT INTO titles_fts (titles_fts, rowid, title) VALUES ('delete', old.n, old.title);
            INSERT INTO titles_fts (rowid, title) VALUES (new.n, new.title);
        END;
        """

    /// What exists nowhere else, and is never erased by an update of the app. To change one of these tables, add a migration:
    /// `IF NOT EXISTS` leaves an old one as it is.
    private static let local = """
        -- What the server has not acknowledged yet, in the order it was done.
        CREATE TABLE IF NOT EXISTS outbox (
            n               INTEGER PRIMARY KEY,
            id              TEXT NOT NULL UNIQUE,  -- the message's own id, so sending twice is harmless
            conversation_id TEXT,
            kind            TEXT NOT NULL,         -- message, block, conversation or read
            body            TEXT NOT NULL,
            error           TEXT,                  -- NULL: still trying
            created_at      REAL NOT NULL
        ) STRICT;
        CREATE TABLE IF NOT EXISTS uploads (
            file_id    TEXT NOT NULL,
            part       INTEGER NOT NULL,
            path       TEXT NOT NULL,              -- one file per part: a background upload needs a file
            upload_key TEXT,
            sent       INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (file_id, part)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS drafts (conversation_id TEXT PRIMARY KEY, text TEXT NOT NULL) STRICT, WITHOUT ROWID;
        """

    private static let tables = ["messages_fts", "titles_fts", "messages", "conversations", "devices", "tasks", "agents", "sync"]

    /// Made from the text above: nobody can forget to raise it.
    static func version(of mirror: String = mirror) -> Int {
        Int(mirror.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } & 0x7fff_ffff)
    }

    /// A copy of another shape is thrown away: the server has everything.
    static func prepare(_ db: Database) throws {
        try db.execute(sql: local)
        guard try Int.fetchOne(db, sql: "PRAGMA user_version") != version() else { return }
        for table in tables { try db.execute(sql: "DROP TABLE IF EXISTS \(table)") }
        try db.execute(sql: mirror)
        try db.execute(sql: "PRAGMA user_version = \(version())")
    }
}
