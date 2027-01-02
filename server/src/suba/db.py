"""The database file: its schema, its migrations and its connections."""

import logging
import os
import sqlite3
import time
from contextlib import closing
from pathlib import Path

logger = logging.getLogger(__name__)

_KEEP_COPY_S = 7 * 86400  # it still holds what the user deletes meanwhile
_OLDEST_SQLITE = (3, 42)  # the first with an FTS5 index that really erases what is deleted

_SCHEMA = """\
-- One row: the number of the last change. Every write transaction takes the next one.
CREATE TABLE clock (rev INTEGER NOT NULL) STRICT;
INSERT INTO clock VALUES (0);

CREATE TABLE agents (
    id          TEXT PRIMARY KEY,               -- "coach": also its folder's name, never changes
    rev         INTEGER NOT NULL,
    position    INTEGER NOT NULL,               -- the first one is the default agent
    name        TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    avatar      TEXT NOT NULL DEFAULT '{}',     -- JSON that only the app reads
    backend     TEXT NOT NULL,                  -- claude, codex, agy or opencode
    models      TEXT NOT NULL DEFAULT '{}',     -- JSON {backend: model}
    effort      TEXT,
    folder      TEXT,                           -- where it works, NULL: nowhere in particular
    voice       TEXT,
    terminal    INTEGER NOT NULL DEFAULT 1,     -- the five rights
    web         INTEGER NOT NULL DEFAULT 1,
    memory      INTEGER NOT NULL DEFAULT 1,
    phone       INTEGER NOT NULL DEFAULT 0,
    autonomous  INTEGER NOT NULL DEFAULT 0,
    secrets     TEXT NOT NULL DEFAULT '[]',     -- JSON list of names
    mcp_servers TEXT                            -- JSON list of names, NULL: all those of config.yaml
) STRICT;

CREATE TABLE conversations (
    n             INTEGER PRIMARY KEY,          -- a rowid that VACUUM keeps, for the search index
    id            TEXT NOT NULL UNIQUE,         -- made by the client
    rev           INTEGER NOT NULL,
    agent_id      TEXT NOT NULL REFERENCES agents (id),
    backend       TEXT,                         -- instead of the agent's, once its quota ran out
    title         TEXT NOT NULL DEFAULT '',
    titled        INTEGER NOT NULL DEFAULT 0,   -- 0: the next answer gives it a title
    origin        TEXT NOT NULL DEFAULT 'app',  -- app, task or webhook:<name>
    parent        TEXT,                         -- the message that it continues from
    seed          TEXT NOT NULL DEFAULT '',     -- the exchanges before that message, copied
    pinned        INTEGER NOT NULL DEFAULT 0,
    locked        INTEGER NOT NULL DEFAULT 0,
    archived      INTEGER NOT NULL DEFAULT 0,
    created_at    REAL NOT NULL,
    active_at     REAL NOT NULL,
    next_position INTEGER NOT NULL DEFAULT 1,   -- for its next message: only goes up
    read_through  INTEGER NOT NULL DEFAULT 0,   -- position of the last message read
    review        TEXT NOT NULL DEFAULT '{}'    -- JSON, progress of the memory review
) STRICT;
CREATE INDEX conversations_by_rev ON conversations (rev);

-- A CLI's own record of a conversation.
CREATE TABLE sessions (
    id              INTEGER PRIMARY KEY,
    conversation_id TEXT NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
    agent_id        TEXT NOT NULL REFERENCES agents (id) ON DELETE CASCADE,
    backend         TEXT NOT NULL,
    cli_id          TEXT NOT NULL,
    seen            TEXT NOT NULL DEFAULT '{}', -- JSON, digests of the files that it knows
    given_through   INTEGER NOT NULL DEFAULT 0, -- it was given everything finished up to this revision
    context         TEXT NOT NULL DEFAULT '{}', -- JSON, tokens used and window size
    UNIQUE (conversation_id, agent_id, backend)
) STRICT;

-- To erase from the CLI's own files. A row goes once that is done, even after a restart.
CREATE TABLE expired_sessions (
    backend TEXT NOT NULL,
    cli_id  TEXT NOT NULL,
    folder  TEXT NOT NULL,
    PRIMARY KEY (backend, cli_id)
) STRICT, WITHOUT ROWID;

-- An agent's message is a turn: it exists from the start of the work and gets its text at the end.
CREATE TABLE messages (
    n               INTEGER PRIMARY KEY,
    id              TEXT NOT NULL UNIQUE,       -- made by the client for the user's messages
    rev             INTEGER NOT NULL,
    conversation_id TEXT NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
    position        INTEGER NOT NULL,
    role            TEXT NOT NULL CHECK (role IN ('user', 'agent')),
    kind            TEXT NOT NULL DEFAULT 'chat' CHECK (kind IN ('chat', 'event', 'task', 'webhook', 'copy')),
    status          TEXT NOT NULL CHECK (status IN ('waiting', 'queued', 'done', 'running', 'stopped', 'failed',
                                                    'interrupted')),
    text            TEXT NOT NULL DEFAULT '',
    shared          TEXT NOT NULL DEFAULT '',   -- text or link shared from another app: data, not the user's words
    created_at      REAL NOT NULL,
    turn_id         TEXT REFERENCES messages (id) ON DELETE SET NULL,   -- user: the message that answers it
    session_id      INTEGER REFERENCES sessions (id) ON DELETE SET NULL,
    backend         TEXT,                       -- agent: from here on, except finished
    model           TEXT,
    started_at      REAL,
    ended_at        REAL,
    anchor          TEXT,                       -- the CLI's id for the end of this turn: its session can be cut there
    given_through   INTEGER,                    -- what its session had been given when this turn began
    finished        INTEGER,                    -- both roles: the revision that finished it, NULL until then
    actions         INTEGER NOT NULL DEFAULT 0,
    failure         TEXT,                       -- quota, login, timeout or other
    error           TEXT NOT NULL DEFAULT '',   -- what the CLI said
    notice          TEXT NOT NULL DEFAULT '',   -- a code such as new_session
    UNIQUE (conversation_id, position)
) STRICT;
CREATE INDEX messages_by_rev ON messages (rev);
CREATE INDEX messages_by_turn ON messages (turn_id);
CREATE INDEX messages_by_session ON messages (session_id);
CREATE INDEX messages_pending ON messages (status) WHERE status IN ('waiting', 'queued', 'running');

-- What an agent did and said on the way to its answer.
CREATE TABLE steps (
    message_id TEXT NOT NULL REFERENCES messages (id) ON DELETE CASCADE,
    n          INTEGER NOT NULL,
    kind       TEXT NOT NULL,                   -- text, shell, read, edit, web, agent, skill or tool
    label      TEXT NOT NULL,                   -- one line, such as "df -h /mnt/backup"
    detail     TEXT NOT NULL DEFAULT '',        -- the whole command or text, 4,000 characters at most
    ok         INTEGER,
    started_at REAL NOT NULL,
    ended_at   REAL,
    PRIMARY KEY (message_id, n)
) STRICT, WITHOUT ROWID;

CREATE TABLE blocks (
    id         TEXT PRIMARY KEY,
    message_id TEXT NOT NULL REFERENCES messages (id) ON DELETE CASCADE,
    n          INTEGER NOT NULL,
    type       TEXT NOT NULL,
    data       TEXT NOT NULL,                   -- JSON from the agent, never changes
    state      TEXT NOT NULL DEFAULT '{}',      -- JSON, what the user did
    told       TEXT NOT NULL DEFAULT '{}',      -- the state as the agent last knew it
    open       INTEGER NOT NULL DEFAULT 1,
    UNIQUE (message_id, n)
) STRICT;

-- The content is in files/<id>/<name>.
CREATE TABLE files (
    id         TEXT PRIMARY KEY,
    message_id TEXT NOT NULL REFERENCES messages (id) ON DELETE CASCADE,
    n          INTEGER NOT NULL,
    kind       TEXT NOT NULL CHECK (kind IN ('image', 'video', 'audio', 'voice', 'page', 'document')),
    name       TEXT NOT NULL,
    mime       TEXT NOT NULL,
    size       INTEGER NOT NULL,
    info       TEXT NOT NULL DEFAULT '{}',      -- JSON: width, height, seconds, waveform, thumbhash
    missing    TEXT,                            -- JSON list of the parts still to come, NULL: complete
    upload_key TEXT,
    created_at REAL NOT NULL
) STRICT;
CREATE INDEX files_by_message ON files (message_id, n);
CREATE INDEX files_by_date ON files (created_at);

CREATE TABLE tasks (
    id              TEXT PRIMARY KEY,
    rev             INTEGER NOT NULL,
    agent_id        TEXT REFERENCES agents (id),                              -- NULL: the default agent
    conversation_id TEXT REFERENCES conversations (id) ON DELETE SET NULL,    -- where its answers go
    name            TEXT NOT NULL,
    schedule        TEXT NOT NULL,
    prompt          TEXT NOT NULL DEFAULT '',
    command         TEXT NOT NULL DEFAULT '',
    next_run        REAL,                       -- NULL when paused, over or on demand
    ring            INTEGER,
    builtin         INTEGER NOT NULL DEFAULT 0,
    last            TEXT NOT NULL DEFAULT '{}'  -- JSON: started_at, backend, result, message
) STRICT;

CREATE TABLE devices (
    id         TEXT PRIMARY KEY,
    rev        INTEGER NOT NULL,
    name       TEXT NOT NULL,
    public_key BLOB NOT NULL,
    created_at REAL NOT NULL,
    seen_at    REAL NOT NULL,
    signed_at  INTEGER NOT NULL DEFAULT 0,      -- time of the last signature accepted, in milliseconds
    push       TEXT NOT NULL DEFAULT '{}',      -- JSON: Apple's token and environment
    notify     TEXT NOT NULL DEFAULT '{}'       -- JSON: what it wants to hear about
) STRICT;

CREATE TABLE activities (                       -- Live Activities on the lock screen
    message_id TEXT NOT NULL REFERENCES messages (id) ON DELETE CASCADE,
    device_id  TEXT NOT NULL REFERENCES devices (id) ON DELETE CASCADE,
    token      TEXT NOT NULL,
    PRIMARY KEY (message_id, device_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE deletions (                        -- never purged: a few dozen bytes each
    n    INTEGER PRIMARY KEY,
    rev  INTEGER NOT NULL,
    kind TEXT NOT NULL,
    id   TEXT NOT NULL
) STRICT;
CREATE INDEX deletions_by_rev ON deletions (rev);

CREATE TABLE settings (                         -- epoch, archive_after_days, last usage…
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL                         -- JSON
) STRICT, WITHOUT ROWID;
-- The app compares it with its own: another epoch means another database, or an old copy put back.
INSERT INTO settings VALUES ('epoch', json_quote(lower(hex(randomblob(8)))));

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
CREATE TRIGGER messages_fts_update AFTER UPDATE OF text ON messages BEGIN
    INSERT INTO messages_fts (messages_fts, rowid, text) VALUES ('delete', old.n, old.text);
    INSERT INTO messages_fts (rowid, text) VALUES (new.n, new.text);
END;
CREATE TRIGGER titles_fts_insert AFTER INSERT ON conversations BEGIN
    INSERT INTO titles_fts (rowid, title) VALUES (new.n, new.title);
END;
CREATE TRIGGER titles_fts_delete AFTER DELETE ON conversations BEGIN
    INSERT INTO titles_fts (titles_fts, rowid, title) VALUES ('delete', old.n, old.title);
END;
CREATE TRIGGER titles_fts_update AFTER UPDATE OF title ON conversations BEGIN
    INSERT INTO titles_fts (titles_fts, rowid, title) VALUES ('delete', old.n, old.title);
    INSERT INTO titles_fts (rowid, title) VALUES (new.n, new.title);
END;
"""

# Each script brings the database from the version of its index to the next one.
MIGRATIONS = (_SCHEMA, """\
-- When a turn that ran out of quota runs again by itself.
ALTER TABLE messages ADD COLUMN retry_at REAL;
CREATE INDEX messages_to_retry ON messages (retry_at) WHERE retry_at IS NOT NULL;
-- Next to the CLI, what a conversation uses instead of its agent's.
ALTER TABLE conversations ADD COLUMN model TEXT;
ALTER TABLE conversations ADD COLUMN effort TEXT;
""", """\
-- Where the user puts a file. A folder is only a name: it exists as long as a file has it.
ALTER TABLE files ADD COLUMN folder TEXT;
""", """\
-- JSON list of names, NULL: all those of workspace/skills.
ALTER TABLE agents ADD COLUMN skills TEXT;
""", """\
-- 1: all its runs share one conversation, and know what was said there. 0: each one has its own.
ALTER TABLE tasks ADD COLUMN follows INTEGER NOT NULL DEFAULT 0;
-- The task that it is a run of. No foreign key: the runs of a deleted task still belong together.
ALTER TABLE conversations ADD COLUMN task_id TEXT;
CREATE INDEX conversations_by_task ON conversations (task_id) WHERE task_id IS NOT NULL;
-- A new revision, so that an app that is up to date gets them too. A task with a date answers where it was asked for:
-- that conversation may be another task's.
UPDATE clock SET rev = rev + 1;
UPDATE tasks SET rev = (SELECT rev FROM clock);
UPDATE conversations SET rev = (SELECT rev FROM clock), task_id = (
    SELECT id FROM tasks WHERE conversation_id = conversations.id AND schedule NOT GLOB '[0-9][0-9][0-9][0-9]*')
WHERE origin = 'task';
""", """\
-- apart: each run has its own conversation. together: they share one, and each starts without any memory of it.
-- following: they share one, and each is given what was said there lately.
ALTER TABLE tasks ADD COLUMN runs TEXT NOT NULL DEFAULT 'apart' CHECK (runs IN ('apart', 'together', 'following'));
UPDATE tasks SET runs = 'following' WHERE follows;
ALTER TABLE tasks DROP COLUMN follows;
UPDATE clock SET rev = rev + 1;
UPDATE tasks SET rev = (SELECT rev FROM clock);
-- The agent knows nothing of what comes before this message.
ALTER TABLE messages ADD COLUMN fresh INTEGER NOT NULL DEFAULT 0;
-- The position of the last fresh message when it was opened, or 0. It is of use only while that one is still the last.
ALTER TABLE sessions ADD COLUMN since INTEGER NOT NULL DEFAULT 0;
""", """\
-- `memory` is now the right to read the general one. An agent that does not write there may have a memory of its own.
ALTER TABLE agents ADD COLUMN memory_write INTEGER NOT NULL DEFAULT 1;
ALTER TABLE agents ADD COLUMN own_memory INTEGER NOT NULL DEFAULT 0;
UPDATE clock SET rev = rev + 1;
UPDATE agents SET memory_write = memory, rev = (SELECT rev FROM clock);
""", """\
-- The first original of a copy, even when it was copied from another copy. That one may be gone.
ALTER TABLE messages ADD COLUMN source TEXT;
ALTER TABLE files ADD COLUMN source TEXT;
CREATE INDEX messages_by_source ON messages (source) WHERE source IS NOT NULL;
CREATE INDEX files_by_source ON files (source) WHERE source IS NOT NULL;
-- A negative rev: the message was copied at that revision, and no change ever held it. See Store.changes.
CREATE INDEX messages_unsent ON messages (conversation_id, position) WHERE rev < 0;
-- What a block was from each revision on, to copy it as it was at the end of an answer. Nobody knows when those from
-- before this table changed: they have always been what they are.
CREATE TABLE block_states (
    block_id TEXT NOT NULL REFERENCES blocks (id) ON DELETE CASCADE,
    rev      INTEGER NOT NULL,
    state    TEXT NOT NULL,
    open     INTEGER NOT NULL,
    told     TEXT NOT NULL,
    PRIMARY KEY (block_id, rev)
) STRICT, WITHOUT ROWID;
INSERT INTO block_states SELECT id, 0, state, open, told FROM blocks;
CREATE TRIGGER block_states_insert AFTER INSERT ON blocks BEGIN
    INSERT INTO block_states SELECT new.id, rev, new.state, new.open, new.told FROM clock;
END;
CREATE TRIGGER block_states_update AFTER UPDATE OF state, open, told ON blocks
WHEN (old.state, old.open, old.told) != (new.state, new.open, new.told) BEGIN
    INSERT OR REPLACE INTO block_states SELECT new.id, rev, new.state, new.open, new.told FROM clock;
END;
""", """\
-- What the server did to the memories, for good: it explains their facts, and gives back those that it took away.
-- They were a setting that only held the last ones.
CREATE TABLE memory_changes (
    n        INTEGER PRIMARY KEY,
    id       TEXT NOT NULL UNIQUE,
    agent_id TEXT,                              -- whose own memory, NULL: the general one
    state    TEXT NOT NULL DEFAULT 'done' CHECK (state IN ('done', 'waiting', 'undone')),  -- waiting: for some room
    date     TEXT NOT NULL,
    file     TEXT NOT NULL,
    before   TEXT NOT NULL,                     -- one line for each fact that it replaces
    after    TEXT NOT NULL,
    quotes   TEXT NOT NULL,
    position INTEGER NOT NULL
);
INSERT INTO memory_changes (id, agent_id, date, file, before, after, quotes, position)
SELECT one.value ->> 'id', one.value ->> 'agent', one.value ->> 'date', one.value ->> 'file', one.value ->> 'before',
       one.value ->> 'after', one.value ->> 'quotes', one.value ->> 'position'
FROM settings, json_each(settings.value) AS one WHERE settings.key = 'memory_changes' ORDER BY one.key DESC;
DELETE FROM settings WHERE key = 'memory_changes';
""", """\
-- The right to act on Suba itself. Off for all: only the user gives it.
ALTER TABLE agents ADD COLUMN suba INTEGER NOT NULL DEFAULT 0;
UPDATE clock SET rev = rev + 1;
UPDATE agents SET rev = (SELECT rev FROM clock);
""", """\
-- A reminder: sent as it is, instead of waking an agent with `prompt`.
ALTER TABLE tasks ADD COLUMN text TEXT NOT NULL DEFAULT '';
-- With a date: 1 when it has a conversation of its own, 0 when it answers where it was asked for.
ALTER TABLE tasks ADD COLUMN own INTEGER NOT NULL DEFAULT 0;
-- With a date: it ran and had something to say, or failed. It stays until the user is done with it.
ALTER TABLE tasks ADD COLUMN over INTEGER NOT NULL DEFAULT 0;
UPDATE clock SET rev = rev + 1;
UPDATE tasks SET rev = (SELECT rev FROM clock), over = schedule GLOB '[0-9][0-9][0-9][0-9]-*' AND next_run IS NULL
    AND last ->> 'result' IS NOT NULL;
""", """\
-- When the user was done with a task that is `over`. It stays a while, for them to take that back.
ALTER TABLE tasks ADD COLUMN done_at REAL;
""", """\
-- The right to give missions to sub-agents. Off for all: only the user gives it.
ALTER TABLE agents ADD COLUMN delegate INTEGER NOT NULL DEFAULT 0;
UPDATE clock SET rev = rev + 1;
UPDATE agents SET rev = (SELECT rev FROM clock);
-- Of a sub-agent: the conversation that gave it its missions, and the answer that made it there. No foreign keys: that
-- conversation may one day be elsewhere.
ALTER TABLE conversations ADD COLUMN chief TEXT;
ALTER TABLE conversations ADD COLUMN launched_by TEXT;
CREATE INDEX conversations_by_chief ON conversations (chief) WHERE chief IS NOT NULL;
-- The conversation that wrote it: that of the chief for a mission, that of a sub-agent for a result. NULL: the user.
ALTER TABLE messages ADD COLUMN sender TEXT;
-- It goes on with a mission, without coming from the chief: an answer that resumes one, or what the user answered to a
-- block of one.
ALTER TABLE messages ADD COLUMN mission INTEGER NOT NULL DEFAULT 0;
""", """\
-- 1: the user erased its content. The row stays, so that its message still says what it came with.
ALTER TABLE files ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0;
""", """\
-- 1: it waits for the end of the answer being written, instead of joining it.
ALTER TABLE messages ADD COLUMN held INTEGER NOT NULL DEFAULT 0;
""", """\
-- What was consumed each day. Nothing says in which conversation, and nothing comes from an incognito one.
CREATE TABLE usage (
    day         TEXT NOT NULL,                  -- in the time zone of the configuration, such as 2026-01-31
    agent_id    TEXT NOT NULL,                  -- '': agents that were deleted, whose days stay
    backend     TEXT NOT NULL,
    model       TEXT NOT NULL,                  -- '': the one that the CLI chose
    input       INTEGER NOT NULL,               -- none of these counts holds another one
    output      INTEGER NOT NULL,
    cache_read  INTEGER NOT NULL,
    cache_write INTEGER NOT NULL,
    estimated   INTEGER NOT NULL,               -- 1: at least this, as the CLI did not tell it all
    PRIMARY KEY (day, agent_id, backend, model)
) STRICT, WITHOUT ROWID;
""", """\
-- What the failed attempts at an answer did, for the next one not to do it again. It goes once the answer is there.
CREATE TABLE earlier_steps (
    message_id TEXT NOT NULL REFERENCES messages (id) ON DELETE CASCADE,
    n          INTEGER NOT NULL,
    kind       TEXT NOT NULL,
    label      TEXT NOT NULL,
    detail     TEXT NOT NULL,
    ok         INTEGER,
    started_at REAL NOT NULL,
    ended_at   REAL,
    PRIMARY KEY (message_id, n)
) STRICT, WITHOUT ROWID;
""", """\
-- 1: it is given nothing of Suba. Its instructions are the first message of each of its conversations.
ALTER TABLE agents ADD COLUMN neutral INTEGER NOT NULL DEFAULT 0;
-- Of a neutral agent: it has the tools of Suba that talk to the user.
ALTER TABLE agents ADD COLUMN suba_tools INTEGER NOT NULL DEFAULT 0;
UPDATE clock SET rev = rev + 1;
UPDATE agents SET rev = (SELECT rev FROM clock);
-- 1: that first message. The app is not given its text.
ALTER TABLE messages ADD COLUMN opening INTEGER NOT NULL DEFAULT 0;
""", """\
-- The iPhones that have a widget, and what Apple needs for iOS to draw it again. See glance.py.
CREATE TABLE widgets (
    device_id   TEXT PRIMARY KEY REFERENCES devices (id) ON DELETE CASCADE,
    token       TEXT NOT NULL UNIQUE,
    environment TEXT NOT NULL,
    shown       TEXT NOT NULL,                  -- a digest of what it shows
    read_at     REAL NOT NULL                   -- when it last asked for that
) STRICT, WITHOUT ROWID;
""")


class DatabaseError(Exception):
    """This database cannot be used here; the message says why."""


def connect(path: Path | None, *, keep_copy: bool = True) -> sqlite3.Connection:
    """The connection that writes, on an up-to-date database. In memory without a path. Raises DatabaseError.

    Before a migration, the database is copied: see copy_of."""
    if sqlite3.sqlite_version_info < _OLDEST_SQLITE:
        raise DatabaseError(f"SQLite {sqlite3.sqlite_version} is too old: suba needs version 3.42")
    if path is not None and not path.exists():
        # Created here for its mode: SQLite gives the same one to the files that it adds next to it.
        os.close(os.open(path, os.O_WRONLY | os.O_CREAT, 0o600))
    database = sqlite3.connect(path or ":memory:", isolation_level=None)  # transactions are explicit
    try:
        database.row_factory = sqlite3.Row
        for setting in ("journal_mode = WAL", "synchronous = NORMAL", "foreign_keys = ON", "secure_delete = ON"):
            database.execute(f"PRAGMA {setting}").fetchall()
        if path is not None and keep_copy:
            _copy(database, path)
        _migrate(database)
    except BaseException:
        database.close()
        raise
    return database


def copy_of(path: Path) -> Path:
    """The database as it was before the last migration, for the suba that wrote it: it cannot read the new one."""
    return path.with_name(f"{path.name}.before-update")


def drop_old_copy(path: Path) -> None:
    copy = copy_of(path)
    if copy.exists() and time.time() - copy.stat().st_mtime > _KEEP_COPY_S:
        copy.unlink()


def _copy(database: sqlite3.Connection, path: Path) -> None:
    version = int(database.execute("PRAGMA user_version").fetchone()[0])
    if not 0 < version < len(MIGRATIONS):
        return
    copy = copy_of(path)
    unfinished = copy.with_name(f"{copy.name}.part")
    try:
        unfinished.unlink(missing_ok=True)
        os.close(os.open(unfinished, os.O_WRONLY | os.O_CREAT, 0o600))
        with closing(sqlite3.connect(unfinished)) as target:
            database.backup(target)
        unfinished.replace(copy)
    except (OSError, sqlite3.Error) as error:
        # A migration undoes itself when it fails. Without a server, a user who only has their phone could do nothing.
        logger.warning("the database was not copied before its update: %r", error)
        unfinished.unlink(missing_ok=True)


def connect_to_read(path: Path) -> sqlite3.Connection:
    """For a long read in another thread, which has to close it."""
    database = sqlite3.connect(f"{path.absolute().as_uri()}?mode=ro", uri=True, isolation_level=None)
    database.row_factory = sqlite3.Row
    return database


def _migrate(database: sqlite3.Connection) -> None:
    version = int(database.execute("PRAGMA user_version").fetchone()[0])
    if version > len(MIGRATIONS):
        raise DatabaseError(f"the database has version {version}, and this suba only knows {len(MIGRATIONS)}")
    for number, script in enumerate(MIGRATIONS[version:], version + 1):
        try:
            database.executescript(f"BEGIN IMMEDIATE;\n{script}\nPRAGMA user_version = {number};\nCOMMIT;")
        except sqlite3.Error:
            if database.in_transaction:
                database.execute("ROLLBACK")
            raise
