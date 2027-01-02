"""What is kept: agents, conversations, their messages and the CLIs' sessions, on top of the database.

Everything is synchronous and runs in the event loop, so a method is never interrupted by another one. Only the search
can take a while: it may run in a thread."""

import json
import re
import secrets
import time
import unicodedata
from collections.abc import Callable, Collection, Iterable, Iterator
from contextlib import contextmanager
from dataclasses import asdict, dataclass, fields
from pathlib import Path
from typing import Any, TypeVar

from . import blocks, cron, db
from .attachments import NewFile, disk_name, parts_of
from .events import Event
from .usage import Tokens
from .wire import loads

TITLE_CHARS = 60
PREVIEW_CHARS = 140
PAGE = 40  # messages, or files, at once
ARCHIVE_AFTER_DAYS = 30  # until the user chooses
_DONE_DAYS = 30
_DAY_S = 86400


RIGHTS = ("terminal", "web", "memory", "memory_write", "own_memory", "phone", "autonomous", "suba", "delegate",
          "neutral", "suba_tools")


@dataclass(frozen=True)
class Agent:
    id: str
    rev: int
    position: int
    name: str
    description: str
    avatar: dict[str, Any]
    backend: str
    models: dict[str, str]
    effort: str | None
    folder: str | None
    voice: str | None
    terminal: int
    web: int
    memory: int  # reads the general one
    memory_write: int
    own_memory: int
    phone: int
    autonomous: int
    secrets: list[str]
    mcp_servers: list[str] | None
    skills: list[str] | None
    suba: int  # acts on Suba itself, see pilot.py
    delegate: int  # gives missions to sub-agents, see delegation.py
    # It is given nothing of Suba. Of the rights above, only `terminal` and `web` count: the others are kept for the day
    # when it is not neutral any more. Its instructions are the first message of each of its conversations.
    neutral: int
    suba_tools: int  # when it is neutral: it has those that talk to the user

    @property
    def writes_memory(self) -> bool:
        return bool(self.memory and self.memory_write and not self.neutral)

    @property
    def has_own_memory(self) -> bool:
        """There is one place to write at most: the general memory goes first."""
        return bool(self.own_memory and not self.writes_memory and not self.neutral)

    def view(self) -> dict[str, Any]:
        """Without its instructions, which are a file."""
        return {**asdict(self), **{right: bool(getattr(self, right)) for right in RIGHTS}}


@dataclass(frozen=True)
class Conversation:
    id: str
    rev: int
    agent_id: str
    backend: str | None  # these three: None for the agent's
    model: str | None
    effort: str | None
    title: str
    titled: int
    origin: str
    parent: str | None
    seed: str
    pinned: int
    locked: int
    archived: int
    created_at: float
    active_at: float
    read_through: int
    task_id: str | None  # the task that it is a run of, which may be gone
    chief: str | None  # of a sub-agent: the conversation that gives it its missions
    launched_by: str | None  # and the answer that made it there

    def view(self) -> dict[str, Any]:
        """Without its preview, which Store.view adds."""
        return {"id": self.id, "rev": self.rev, "agent": self.agent_id, "backend": self.backend, "model": self.model,
                "effort": self.effort, "title": self.title, "origin": self.origin, "task": self.task_id,
                "parent": self.parent, "chief": self.chief, "launched_by": self.launched_by,
                "pinned": bool(self.pinned), "locked": bool(self.locked), "archived": bool(self.archived),
                "created_at": self.created_at, "active_at": self.active_at, "read_through": self.read_through}


@dataclass(frozen=True)
class Message:
    id: str
    rev: int
    conversation_id: str
    position: int
    role: str
    kind: str
    status: str
    text: str
    shared: str
    created_at: float
    turn_id: str | None
    session_id: int | None
    backend: str | None
    model: str | None
    started_at: float | None
    ended_at: float | None
    anchor: str | None
    given_through: int | None
    finished: int | None
    actions: int
    failure: str | None
    error: str
    notice: str
    retry_at: float | None
    fresh: int  # the agent knows nothing of what comes before
    source: str | None  # of a copy: its first original, which may be gone
    sender: str | None  # the conversation of the agent that wrote it, None for the user
    mission: int  # it goes on with one without a word of the chief: a resumed answer, or the user's to a block
    held: int  # it waits for the end of the answer being written, instead of joining it
    opening: int  # the first one of a neutral agent, that the server wrote: the app does not show it

    @property
    def is_report(self) -> bool:
        """What a sub-agent did, told to its chief. The app does not show it: it shows the sub-agent."""
        return self.sender is not None and self.kind == "event"

    def view(self) -> dict[str, Any]:
        view = {"id": self.id, "rev": max(self.rev, 0), "conversation": self.conversation_id, "position": self.position,
                "role": self.role, "kind": self.kind, "status": self.status,
                "text": "" if self.opening else self.text, "fresh": bool(self.fresh), "source": self.source,
                "created_at": self.created_at}
        if self.role == "user":
            return {**view, "shared": self.shared, "turn": self.turn_id, "sender": self.sender,
                    "held": bool(self.held), "opening": bool(self.opening)}
        return {**view, "backend": self.backend, "model": self.model, "started_at": self.started_at,
                "ended_at": self.ended_at, "actions": self.actions, "failure": self.failure, "error": self.error,
                "notice": self.notice, "retry_at": self.retry_at}


@dataclass(frozen=True)
class Device:
    id: str
    rev: int
    name: str
    public_key: bytes
    created_at: float
    seen_at: float
    signed_at: int
    push: dict[str, Any]
    notify: dict[str, Any]

    def view(self) -> dict[str, Any]:
        return {"id": self.id, "rev": self.rev, "name": self.name, "created_at": self.created_at,
                "seen_at": self.seen_at, "push": bool(self.push), "notify": self.notify}


@dataclass(frozen=True)
class Widgets:
    device_id: str
    token: str
    environment: str
    shown: str


# Each run in a conversation of its own, or all in one: without any memory of the others, or with it.
RUNS = ("apart", "together", "following")

@dataclass(frozen=True)
class Task:
    id: str
    rev: int
    agent_id: str | None  # None: the default one
    conversation_id: str | None  # where its answers go, or its last one went
    name: str
    schedule: str
    prompt: str
    command: str  # a shell command to run instead of waking an agent with `prompt`
    next_run: float | None  # None when paused, over or on demand
    ring: int | None  # None: see `rings`
    builtin: int
    last: dict[str, Any]  # started_at, backend, result and message
    runs: str  # one of RUNS
    text: str  # a reminder: sent as it is, instead of waking an agent with `prompt`
    own: int  # with a date: it has a conversation of its own, instead of answering where it was asked for
    over: int  # with a date: it ran
    done_at: float | None  # when the user was done with it, once it is over

    @property
    def once(self) -> bool:
        return cron.date(self.schedule) is not None

    @property
    def on_demand(self) -> bool:
        return self.schedule == cron.ON_DEMAND

    @property
    def paused(self) -> bool:
        return self.next_run is None and not self.over and not self.on_demand

    @property
    def rings(self) -> bool:
        """The iPhone rings when it succeeds. It always does for a failure."""
        return bool(self.ring) if self.ring is not None else self.once or bool(self.command or self.text)

    @property
    def waits(self) -> bool:
        """It is over, and the user is not done with it."""
        return bool(self.over) and self.done_at is None

    def view(self) -> dict[str, Any]:
        return {"id": self.id, "rev": self.rev, "agent": self.agent_id, "conversation": self.conversation_id,
                "name": self.name, "schedule": self.schedule, "prompt": self.prompt, "command": self.command,
                "text": self.text, "own": bool(self.own), "over": self.waits, "done_at": self.done_at,
                "next_run": self.next_run, "once": self.once, "rings": self.rings, "builtin": bool(self.builtin),
                "runs": self.runs, "last": self.last}


@dataclass(frozen=True)
class Step:
    message_id: str
    n: int
    kind: str
    label: str
    detail: str
    ok: int | None
    started_at: float
    ended_at: float | None

    def view(self) -> dict[str, Any]:
        return {"n": self.n, "kind": self.kind, "label": self.label, "detail": self.detail,
                "ok": None if self.ok is None else bool(self.ok), "started_at": self.started_at,
                "ended_at": self.ended_at}


@dataclass(frozen=True)
class Block:
    id: str
    message_id: str
    n: int
    type: str
    data: dict[str, Any]
    state: dict[str, Any]
    told: dict[str, Any]
    open: int

    def view(self) -> dict[str, Any]:
        return {"id": self.id, "type": self.type, "data": self.data, "state": self.state, "open": bool(self.open),
                "text": blocks.text(self.type, self.data, self.state)}


@dataclass(frozen=True)
class File:
    id: str
    message_id: str
    n: int
    kind: str
    name: str
    mime: str
    size: int
    info: dict[str, Any]
    missing: list[int] | None  # the parts still to come. Empty while a voice note is written down.
    upload_key: str | None
    created_at: float
    folder: str | None
    deleted: int  # its content is gone, and its message keeps its name

    def view(self) -> dict[str, Any]:
        return {"id": self.id, "kind": self.kind, "name": self.name, "mime": self.mime, "size": self.size,
                "info": self.info, "complete": self.missing is None, "created_at": self.created_at,
                "folder": self.folder, "deleted": bool(self.deleted)}


@dataclass(frozen=True)
class MemoryChange:
    id: str
    agent_id: str | None  # whose own memory, None: the general one
    date: str
    file: str
    before: str
    after: str
    quotes: str
    position: int

    def view(self) -> dict[str, Any]:
        return {"id": self.id, "agent": self.agent_id, "date": self.date, "file": self.file, "before": self.before,
                "after": self.after, "quotes": self.quotes, "position": self.position}


@dataclass(frozen=True)
class Session:
    id: int
    conversation_id: str
    agent_id: str
    backend: str
    cli_id: str
    seen: dict[str, str]
    given_through: int
    context: dict[str, Any]
    since: int  # where its memory starts in the conversation, see Store.memory_start

    @property
    def fork(self) -> bool:
        """It is another conversation's, and is copied at the first turn."""
        return bool(self.context.get("fork"))


@dataclass(frozen=True)
class Taken:
    """The work of a new turn."""
    answer: Message
    again: bool  # it is not for new messages: a failed turn runs again, or a cut one is resumed
    resumes: bool  # it goes on with an answer that was cut, instead of answering messages
    earlier: list[Step]  # what the failed attempts had done


@dataclass(frozen=True)
class Found:
    """A result of a search: a conversation by its title, or one of its messages."""
    conversation_id: str
    title: str
    at: float
    locked: bool
    message_id: str | None = None
    n: int = 0  # of the message, to ask for the next results
    source: str | None = None  # of the message, see there
    extract: str = ""  # nothing for a locked conversation


_JSON = {"models", "avatar", "secrets", "mcp_servers", "skills", "seen", "context", "push", "notify", "data", "state",
         "told", "info", "missing", "last"}
_VIEWS = {"agents": Agent, "conversations": Conversation, "messages": Message, "tasks": Task,
          "devices": Device}
# Of a file and its copies, the oldest that can be listed. `:agent`: only in its conversations, "" for all.
_ONLY_FILE = ("NOT EXISTS (SELECT 1 FROM files o JOIN messages om ON om.id = o.message_id "
              "JOIN conversations oc ON oc.id = om.conversation_id "
              "WHERE (o.id = f.source OR o.source = f.source) AND om.n < m.n AND NOT o.deleted AND NOT oc.locked "
              "AND (:agent = '' OR oc.agent_id = :agent))")
# What is new in the conversation `c`. A sub-agent never counts: its chief says what it did.
_UNREAD = ("NOT archived AND chief IS NULL AND EXISTS (SELECT 1 FROM messages m WHERE m.conversation_id = c.id "
           "AND m.position > c.read_through AND m.role = 'agent' AND m.finished IS NOT NULL)")
# The agent waits for the user to answer the block `b`.
_ASKS = f"b.open AND b.type IN {blocks.ASKING}"
_Row = TypeVar("_Row", Agent, Conversation, Message, Device, Task, Step, Session, Block, File,
               MemoryChange, Widgets)


_ADD_USAGE = """INSERT INTO usage {rows} ON CONFLICT DO UPDATE SET
    input = input + excluded.input, output = output + excluded.output, cache_read = cache_read + excluded.cache_read,
    cache_write = cache_write + excluded.cache_write, estimated = max(estimated, excluded.estimated)"""


class Store:
    def __init__(self, path: Path | None, publish: Callable[[Event], None], folder: Path | None = None) -> None:
        """Without a path, nothing is written on the disk. `folder` is where the files are: next to the database."""
        assert path or folder
        self._path = path
        self.folder = folder or (path or Path()).parent
        self._publish = publish
        self._db = db.connect(path)
        if path is not None:
            self._check_epoch(path)
        self._changed: dict[str, dict[str, None]] = {}  # table -> ids, in order
        self._deleted: list[tuple[str, str]] = []
        self.orphans: list[tuple[str, str]] = []  # (device, token) of the activities whose answer was deleted

    def close(self) -> None:
        self._db.close()

    def _check_epoch(self, path: Path) -> None:
        """A backup put back is another file: the app must not take it for what it already has."""
        status = path.stat()
        file = f"{status.st_dev}:{status.st_ino}"
        known = self.setting("file")
        if known != file:
            self.set_setting("file", file)
            if known is not None:
                self.set_setting("epoch", secrets.token_hex(8))

    # ── reading and writing ──

    @property
    def revision(self) -> int:
        return int(self._db.execute("SELECT rev FROM clock").fetchone()[0])

    @contextmanager
    def write(self) -> Iterator[int]:
        """One transaction, and its revision. What it changed is published once it is committed.

        Inside another one, it is part of it. Nothing may be awaited meanwhile."""
        if self._db.in_transaction:
            yield self.revision
            return
        self._changed, self._deleted = {}, []
        self._db.execute("BEGIN IMMEDIATE")
        try:
            self._db.execute("UPDATE clock SET rev = rev + 1")
            revision = self.revision
            yield revision
            for table, ids in self._changed.items():
                self._db.executemany(f"UPDATE {table} SET rev = ? WHERE id = ?", [(revision, id) for id in ids])
            self._db.executemany("INSERT INTO deletions (rev, kind, id) VALUES (?, ?, ?)",
                                 [(revision, kind, id) for kind, id in self._deleted])
            data = self._describe({table: self._by_id(table, ids) for table, ids in self._changed.items()},
                                  self._deleted, revision - 1)
            self._db.execute("COMMIT")
        except BaseException:
            if self._db.in_transaction:  # SQLite has already gone back after some errors, such as a full disk
                self._db.execute("ROLLBACK")
            raise
        if data:
            self._publish(Event("change", data, revision))

    def _touch(self, table: str, identifier: str) -> None:
        """This row changes for the app too: it takes the revision of the transaction, and is published."""
        self._changed.setdefault(table, {})[identifier] = None

    def _by_id(self, table: str, ids: Iterable[str]) -> list[Any]:
        return [row for id in ids for row in self._all(_VIEWS[table], f"SELECT * FROM {table} WHERE id = ?", id)]

    def _describe(self, rows: dict[str, list[Any]], deleted: list[tuple[str, str]], after: int) -> dict[str, Any]:
        data: dict[str, Any] = {table: [self.view(row) for row in found] for table, found in rows.items() if found}
        if deleted:
            data["deleted"] = [{"kind": kind, "id": id} for kind, id in deleted]
        if self.setting("settings_rev", 0) > after:
            data["settings"] = self.settings()
        return data

    def view(self, row: Agent | Conversation | Message | Device | Task) -> dict[str, Any]:
        """An object as the app gets it."""
        if isinstance(row, Message):
            return {**row.view(), "files": [file.view() for file in self.files(row.id)],
                    "blocks": [block.view() for block in self.blocks(row.id)]}
        if not isinstance(row, Conversation):
            return row.view()
        last = self._db.execute("SELECT text FROM messages WHERE conversation_id = ? AND text != '' AND NOT opening "
                                "AND (sender IS NULL OR kind != 'event') ORDER BY position DESC LIMIT 1",
                                (row.id,)).fetchone()
        unread = self._db.execute("SELECT count(*) FROM messages WHERE conversation_id = ? AND position > ? "
                                  "AND role = 'agent' AND finished IS NOT NULL", (row.id, row.read_through)).fetchone()
        preview = " ".join(last["text"][:4 * PREVIEW_CHARS].split())[:PREVIEW_CHARS] if last else ""
        return {**row.view(), "preview": preview, "unread": unread[0], "context": self._context_of(row)}

    def _context_of(self, conversation: Conversation) -> dict[str, Any] | None:
        """How full the session of its present CLI is. None until that is measured."""
        row = self._db.execute("SELECT s.context FROM sessions s JOIN agents a ON a.id = s.agent_id "
                               "WHERE s.conversation_id = ? AND s.agent_id = ? AND s.backend = coalesce(?, a.backend) "
                               "AND s.since = ?", (conversation.id, conversation.agent_id, conversation.backend,
                                                   self.memory_start(conversation.id))).fetchone()
        context = loads(row["context"]) if row else {}
        return {key: context[key] for key in ("tokens", "limit", "estimated")} if "tokens" in context else None

    def everything(self) -> dict[str, Any]:
        """What the app needs before its first event: all the objects but the messages."""
        data: dict[str, Any] = {table: [self.view(row) for row in self._all(kind, f"SELECT * FROM {table}")]
                                for table, kind in _VIEWS.items() if table != "messages"}
        return {"epoch": self.setting("epoch"), "rev": self.revision, **data}

    def changed_messages(self, after: int) -> int:
        return int(self._db.execute("SELECT count(*) FROM messages WHERE rev > ?", (after,)).fetchone()[0])

    def changes(self, after: int) -> Event | None:
        """Everything that moved after this revision, in its present state, or None.

        An app that does not have a conversation yet takes what it gets for the end of it: nothing from before the
        messages that were copied there without being sent."""
        rows: dict[str, list[Any]] = {
            table: self._all(kind, f"SELECT * FROM {table} WHERE rev > ? ORDER BY rev", after)
            for table, kind in _VIEWS.items() if table != "messages"}
        rows["messages"] = self._all(
            Message, "SELECT * FROM messages m WHERE rev > ? AND NOT EXISTS (SELECT 1 FROM messages WHERE "
                     "conversation_id = m.conversation_id AND position > m.position AND rev < 0 AND rev < ?) "
                     "ORDER BY rev", after, -after)
        deleted = [(row["kind"], row["id"]) for row in
                   self._db.execute("SELECT kind, id FROM deletions WHERE rev > ? ORDER BY n", (after,))]
        data = self._describe(rows, deleted, after)
        return Event("change", data, self.revision) if data else None

    def _all(self, kind: type[_Row], query: str, *values: object) -> list[_Row]:
        names = [field.name for field in fields(kind)]
        return [kind(**{name: loads(row[name]) if name in _JSON and row[name] is not None else row[name]
                        for name in names})
                for row in self._db.execute(query, values)]

    def _one(self, kind: type[_Row], query: str, *values: object) -> _Row | None:
        return next(iter(self._all(kind, query, *values)), None)

    def setting(self, key: str, default: Any = None) -> Any:
        row = self._db.execute("SELECT value FROM settings WHERE key = ?", (key,)).fetchone()
        return default if row is None else loads(row["value"])

    def set_setting(self, key: str, value: Any) -> None:
        self._db.execute("INSERT INTO settings VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                         (key, json.dumps(value)))

    def settings(self) -> dict[str, Any]:
        """Those that the app shows."""
        return {"archive_after_days": self.setting("archive_after_days", ARCHIVE_AFTER_DAYS),
                "model_choices": self.setting("model_choices", {})}

    def change_settings(self, values: dict[str, Any]) -> None:
        with self.write() as revision:
            for key, value in {**values, "settings_rev": revision}.items():
                self.set_setting(key, value)

    # ── agents ──

    def agent(self, identifier: str) -> Agent | None:
        return self._one(Agent, "SELECT * FROM agents WHERE id = ?", identifier)

    def default_agent(self) -> Agent | None:
        """Never a neutral one: it would start to work as soon as a conversation opens."""
        return self._one(Agent, "SELECT * FROM agents WHERE NOT neutral ORDER BY position LIMIT 1")

    def add_agent(self, identifier: str, name: str, backend: str, neutral: bool = False) -> None:
        with self.write() as revision:
            self._db.execute("INSERT INTO agents (id, rev, position, name, backend, neutral) VALUES (?, ?, "
                             "(SELECT coalesce(max(position), 0) + 1 FROM agents), ?, ?, ?)",
                             (identifier, revision, name, backend, neutral))
            self._touch("agents", identifier)
            self._order(self.agents())

    def agents(self) -> list[Agent]:
        return self._all(Agent, "SELECT * FROM agents ORDER BY position")

    def update_agent(self, identifier: str, values: dict[str, Any]) -> None:
        """`position` is a place in the list, from 0. The first agent is the default one: see `_order`."""
        with self.write():
            place = values.pop("position", None)
            if "backend" in values:  # the conversations that follow it go to another session, with its own context
                for row in self._db.execute(
                        "SELECT DISTINCT c.id FROM conversations c JOIN sessions s ON s.conversation_id = c.id "
                        "JOIN agents a ON a.id = c.agent_id WHERE a.id = ? AND a.backend != ? AND c.backend IS NULL",
                        (identifier, values["backend"])):
                    self._touch("conversations", row["id"])
            if values:
                self._set("agents", identifier, values)
            if place is not None:
                order = self.agents()
                moved = next(agent for agent in order if agent.id == identifier)
                order.remove(moved)
                order.insert(place, moved)
                self._order(order)

    def _order(self, agents: list[Agent]) -> None:
        """The neutral ones go last: an app that does not know of them takes the first agent for the default one."""
        for position, agent in enumerate(sorted(agents, key=lambda agent: agent.neutral), 1):
            if agent.position != position:
                self._set("agents", agent.id, {"position": position})

    def delete_agent(self, identifier: str) -> None:
        """Its conversations and its tasks go to the default agent, whose sessions get the exchanges."""
        with self.write():
            heir = next(agent for agent in self.agents() if agent.id != identifier and not agent.neutral)
            for session in self._all(Session, "SELECT * FROM sessions WHERE agent_id = ?", identifier):
                self.lose_session(session)
            for table in ("conversations", "tasks"):
                for row in self._db.execute(f"SELECT id FROM {table} WHERE agent_id = ?", (identifier,)).fetchall():
                    self._set(table, row["id"], {"agent_id": heir.id})
            self._db.execute("DELETE FROM agents WHERE id = ?", (identifier,))
            # They quote the user, and another agent may get the same id.
            self._db.execute("DELETE FROM memory_changes WHERE agent_id = ?", (identifier,))
            # What it consumed still counts, under no name.
            self._db.execute(_ADD_USAGE.format(
                rows="SELECT day, '', backend, model, input, output, cache_read, cache_write, estimated FROM usage "
                     "WHERE agent_id = ?"), (identifier,))
            self._db.execute("DELETE FROM usage WHERE agent_id = ?", (identifier,))
            self._deleted.append(("agent", identifier))

    # ── conversations ──

    def conversation(self, identifier: str) -> Conversation | None:
        return self._one(Conversation, "SELECT * FROM conversations WHERE id = ?", identifier)

    def visible(self, identifier: str, agent: Agent) -> Conversation | None:
        """A conversation that this agent may know of: never a locked one, and only its own when the general memory is
        closed to it."""
        conversation = self.conversation(identifier)
        hidden = conversation is None or conversation.locked or not (agent.memory or conversation.agent_id == agent.id)
        return None if hidden else conversation

    def list_conversations(self, limit: int, *, title: str = "", agent: str = "", archived: bool = False,
                           before: float | None = None) -> list[Conversation]:
        """Those that are not locked, the latest first. `title`: words that it holds, or how they begin."""
        query = _fts(title)
        if title.strip() and not query:
            return []
        return self._all(
            Conversation, "SELECT * FROM conversations WHERE NOT locked AND archived = ? AND (? = '' OR agent_id = ?) "
                          "AND active_at < ? AND (? = '' OR n IN "
                          "(SELECT rowid FROM titles_fts WHERE titles_fts MATCH ?)) ORDER BY active_at DESC LIMIT ?",
            archived, agent, agent, before or 2**62, query, query or '""', limit)

    def count_messages(self, conversation_id: str) -> int:
        return int(self._db.execute("SELECT count(*) FROM messages WHERE conversation_id = ?",
                                    (conversation_id,)).fetchone()[0])

    def add_conversation(self, identifier: str, agent_id: str, title: str, *, titled: bool = False,
                         origin: str = "app", task_id: str | None = None, chief: str | None = None,
                         launched_by: str | None = None) -> None:
        now = time.time()
        with self.write() as revision:
            self._db.execute(
                "INSERT INTO conversations (id, rev, agent_id, title, titled, origin, task_id, chief, launched_by, "
                "created_at, active_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (identifier, revision, agent_id, " ".join(title.split())[:TITLE_CHARS], titled, origin, task_id, chief,
                 launched_by, now, now))
            self._touch("conversations", identifier)

    def delete_conversation(self, identifier: str) -> None:
        """Its sessions are left to be erased from the CLIs' files. Nothing may be at work in it."""
        with self.write():
            for session in self.sessions(identifier):
                self.lose_session(session)
            for task in self._all(Task, "SELECT * FROM tasks WHERE conversation_id = ?", identifier):
                if task.over:  # its result goes with it
                    self.delete_task(task.id)
                    continue
                former = None if task.runs != "apart" else self._db.execute(
                    "SELECT id FROM conversations WHERE task_id = ? AND id != ? ORDER BY created_at DESC LIMIT 1",
                    (task.id, identifier)).fetchone()
                self._set("tasks", task.id, {"conversation_id": former and former["id"]})
            self.orphan_activities(identifier)
            self._db.execute("DELETE FROM conversations WHERE id = ?", (identifier,))
            self._deleted.append(("conversation", identifier))
        self.checkpoint()

    def checkpoint(self) -> None:
        """Empty the journal: until then, it still holds the text of what was deleted."""
        self._db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchall()

    def drop_old_copy(self) -> None:
        if self._path is not None:
            db.drop_old_copy(self._path)

    def archive_inactive(self) -> None:
        days = self.setting("archive_after_days", ARCHIVE_AFTER_DAYS)
        if days is None:
            return
        idle = [row["id"] for row in self._db.execute(
            "SELECT id FROM conversations WHERE NOT archived AND NOT pinned AND active_at < ?",
            (time.time() - days * _DAY_S,))]
        if idle:
            with self.write():
                for identifier in idle:
                    self._db.execute("UPDATE conversations SET archived = 1 WHERE id = ?", (identifier,))
                    self._touch("conversations", identifier)

    def update_conversations(self, identifiers: list[str], values: dict[str, Any]) -> None:
        with self.write():
            for identifier in identifiers:
                self._set("conversations", identifier, values)

    def mark_read(self, conversation_id: str, position: int) -> None:
        with self.write():
            self._db.execute("UPDATE conversations SET read_through = max(read_through, min(?, next_position - 1)) "
                             "WHERE id = ?", (position, conversation_id))
            self._touch("conversations", conversation_id)
            self.read_reminders(conversation_id)

    def read_reminders(self, conversation_id: str) -> None:
        """The reminders that the user is done with are read, up to the first thing that they may not have seen."""
        done, through = {task.id for task in self.tasks() if task.text and task.done_at is not None}, 0
        if not done:
            return
        for message in self._all(Message, "SELECT m.* FROM messages m JOIN conversations c ON c.id = m.conversation_id "
                                          "WHERE c.id = ? AND m.role = 'agent' AND m.position > c.read_through "
                                          "ORDER BY m.position", conversation_id):
            blocks = self.blocks(message.id)
            if not any(block.type == "reminder" and block.data.get("task") in done for block in blocks):
                break
            through = message.position
        if through:
            self.mark_read(conversation_id, through)

    def _next_position(self, conversation_id: str) -> int:
        """The place of a message that arrives, or that moves to the end. The conversation is active again."""
        self._db.execute("UPDATE conversations SET next_position = next_position + 1, active_at = ?, archived = 0 "
                         "WHERE id = ?", (time.time(), conversation_id))
        self._touch("conversations", conversation_id)
        row = self._db.execute("SELECT next_position FROM conversations WHERE id = ?", (conversation_id,)).fetchone()
        return int(row[0]) - 1

    # ── messages ──

    def message(self, identifier: str) -> Message | None:
        return self._one(Message, "SELECT * FROM messages WHERE id = ?", identifier)

    def messages(self, conversation_id: str) -> list[Message]:
        return self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? ORDER BY position", conversation_id)

    def page(self, conversation_id: str, limit: int, *, before: int | None = None) -> list[Message]:
        """The last messages, or those before a position."""
        latest = self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? AND position < ? "
                                    "ORDER BY position DESC LIMIT ?", conversation_id, before or 2**62, limit)
        return latest[::-1]

    def page_from(self, conversation_id: str, position: int, limit: int) -> list[Message]:
        return self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? AND position >= ? "
                                  "ORDER BY position LIMIT ?", conversation_id, position, limit)

    def memory_start(self, conversation_id: str, at: int = 2**62) -> int:
        """The position of the last fresh message, up to this one, or 0: an agent is given nothing from before it."""
        return int(self._db.execute("SELECT coalesce(max(position), 0) FROM messages WHERE conversation_id = ? "
                                    "AND fresh AND position <= ?", (conversation_id, at)).fetchone()[0])

    def _move_start(self, conversation_id: str, position: int) -> None:
        """The fresh message that was there is gone, or has moved: the next one takes its part."""
        following = self._db.execute("SELECT id, position, fresh FROM messages WHERE conversation_id = ? "
                                     "AND position > ? ORDER BY position LIMIT 1",
                                     (conversation_id, position)).fetchone()
        if following and not following["fresh"]:
            self._update(following["id"], fresh=1)
            self._db.execute("UPDATE sessions SET since = ? WHERE conversation_id = ? AND since = ?",
                             (following["position"], conversation_id, position))

    def _erase(self, messages: list[Message]) -> None:
        for message in messages:
            self.orphan_activities(message.conversation_id, message.id)
            self._db.execute("DELETE FROM messages WHERE id = ?", (message.id,))
            self._deleted.append(("message", message.id))
        for message in messages:
            if message.fresh:
                self._move_start(message.conversation_id, message.position)

    def delete_message(self, message: Message) -> None:
        with self.write():
            self._erase([message])
            self._touch("conversations", message.conversation_id)
        self.checkpoint()

    def turn_messages(self, answer_id: str) -> list[Message]:
        """What the user sent and that this turn answers."""
        return self._all(Message, "SELECT * FROM messages WHERE turn_id = ? AND role = 'user' ORDER BY position",
                         answer_id)

    def opening(self, conversation_id: str) -> Message | None:
        """What the neutral agent of a conversation began with. The last one: the runs of a task that answer together
        each begin anew. It counts whatever the present memory is."""
        return self._one(Message, "SELECT * FROM messages WHERE conversation_id = ? AND opening "
                                  "ORDER BY position DESC LIMIT 1", conversation_id)

    def add_opening(self, conversation_id: str, text: str) -> None:
        """For a turn that no message asks for."""
        identifier = secrets.token_hex(16)
        with self.write() as revision:
            self._insert(identifier, revision, conversation_id, "user", "chat", "done", text)
            self._update(identifier, finished=revision, opening=1)

    def last_answer(self, conversation_id: str, but: str = "") -> Message | None:
        return self._one(Message, "SELECT * FROM messages WHERE conversation_id = ? AND role = 'agent' "
                                  "AND kind = 'chat' AND id != ? ORDER BY position DESC LIMIT 1", conversation_id, but)

    def receive(self, identifier: str, conversation_id: str, text: str, *, shared: str = "", kind: str = "chat",
                files: list[NewFile] | None = None, complete: list[NewFile] | None = None, key: str = "",
                sender: str | None = None, mission: bool = False, held: bool = False, opening: bool = False) -> None:
        """A message of the user, which waits for its files if some are still to come, then for a turn.

        `shared` comes from elsewhere: it is not the user's words. Nor is it with a `sender`, the conversation of the
        agent that wrote it. `mission`, `held` and `opening`: see Message."""
        with self.write() as revision:
            self._insert(identifier, revision, conversation_id, "user", kind, "waiting", text, shared, sender)
            self._update(identifier, mission=mission, held=held, opening=opening)
            self.add_files(identifier, complete or [])
            self.add_files(identifier, files or [], key)
            self.release(conversation_id)

    def note(self, identifier: str, conversation_id: str, text: str, sender: str | None = None) -> None:
        """What was done elsewhere: the agent hears of it with the next message, and nothing else moves."""
        conversation = self.conversation(conversation_id)
        assert conversation is not None
        with self.write() as revision:
            self._insert(identifier, revision, conversation_id, "user", "event", "done", text, sender=sender)
            self._update(identifier, finished=revision)
            self._set("conversations", conversation_id, {"active_at": conversation.active_at,
                                                         "archived": conversation.archived})

    def is_known(self, message: Message) -> bool:
        """An agent has it, or is about to."""
        return message.turn_id is not None or message.finished is None or any(
            session.given_through >= message.finished for session in self.sessions(message.conversation_id))

    def release(self, conversation_id: str) -> bool:
        """Queue the messages whose files are all there, up to the first one that still waits. True if there is one.

        Not the reports of sub-agents, which wait for one another: see `gather_reports`."""
        released = False
        with self.write():
            for message in self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? AND "
                                              "status = 'waiting' AND (sender IS NULL OR kind != 'event') "
                                              "ORDER BY position", conversation_id):
                if any(file.missing is not None for file in self.files(message.id)):
                    break
                self._update(message.id, status="queued")
                released = True
        return released

    def _insert(self, identifier: str, revision: int, conversation_id: str, role: str, kind: str, status: str,
                text: str = "", shared: str = "", sender: str | None = None) -> None:
        self._db.execute("INSERT INTO messages (id, rev, conversation_id, position, role, kind, status, text, shared, "
                         "sender, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                         (identifier, revision, conversation_id, self._next_position(conversation_id), role, kind,
                          status, text, shared, sender, time.time()))
        self._touch("messages", identifier)

    def _update(self, identifier: str, **values: object) -> None:
        """Change columns of a message that the app sees."""
        self._set("messages", identifier, values)

    def _set(self, table: str, identifier: str, values: dict[str, Any]) -> None:
        stored = [json.dumps(value) if name in _JSON and value is not None else value for name, value in values.items()]
        self._db.execute(f"UPDATE {table} SET {', '.join(f'{name} = ?' for name in values)} WHERE id = ?",
                         (*stored, identifier))
        self._touch(table, identifier)

    def say(self, answer: Message, text: str, files: list[NewFile]) -> str:
        """A message that an agent sends during its work. Its answer stays the last one. Returns the message's id."""
        identifier = secrets.token_hex(16)
        with self.write() as revision:
            self._insert(identifier, revision, answer.conversation_id, "agent", answer.kind, "done", text)
            self._update(identifier, backend=answer.backend, model=answer.model, finished=revision, turn_id=answer.id,
                         session_id=self._db.execute("SELECT session_id FROM messages WHERE id = ?",
                                                     (answer.id,)).fetchone()[0])
            self.add_files(identifier, files)
            self._update(answer.id, position=self._next_position(answer.conversation_id), fresh=0)
            if answer.fresh:
                self._move_start(answer.conversation_id, answer.position)
            self._keep_last(answer.conversation_id)
        return identifier

    # ── files ──

    def files(self, message_id: str) -> list[File]:
        return self._all(File, "SELECT * FROM files WHERE message_id = ? ORDER BY n", message_id)

    def path_of(self, file: File) -> Path:
        return self.folder / "files" / file.id / disk_name(file.name)

    def file(self, identifier: str) -> File | None:
        return self._one(File, "SELECT * FROM files WHERE id = ?", identifier)

    def files_of(self, conversation_id: str) -> list[File]:
        return self._all(File, "SELECT f.* FROM files f JOIN messages m ON m.id = f.message_id "
                               "WHERE m.conversation_id = ? ORDER BY m.position, f.n", conversation_id)

    def add_files(self, message_id: str, files: list[NewFile], key: str = "") -> None:
        """With a key, their content is still to come."""
        if not files:
            return
        with self.write():
            start = self._db.execute("SELECT count(*) FROM files WHERE message_id = ?", (message_id,)).fetchone()[0]
            for n, file in enumerate(files, start):
                self._db.execute(
                    "INSERT INTO files (id, message_id, n, kind, name, mime, size, info, missing, upload_key, "
                    "created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    (file.id, message_id, n, file.kind, file.name, file.mime, file.size, json.dumps(file.info),
                     json.dumps(list(range(parts_of(file.size)))) if key else None, key or None, time.time()))
            self._touch("messages", message_id)

    def update_file(self, file: File, *, missing: list[int] | None, info: dict[str, Any] | None = None) -> None:
        with self.write():
            self._db.execute("UPDATE files SET missing = ?, info = ? WHERE id = ?", (
                None if missing is None else json.dumps(missing), json.dumps(file.info if info is None else info),
                file.id))
            if missing is None or info is not None:  # the app counts the parts itself
                self._touch("messages", file.message_id)

    def put_in_folder(self, files: list[File], folder: str | None) -> None:
        """Their copies in the conversations that continue elsewhere go with them: only one of all is listed."""
        with self.write():
            for file in files:
                for row in self._db.execute(
                        "SELECT id, message_id FROM files, (SELECT coalesce(source, id) AS first FROM files "
                        "WHERE id = ?) WHERE id = first OR source = first", (file.id,)).fetchall():
                    self._db.execute("UPDATE files SET folder = ? WHERE id = ?", (folder, row["id"]))
                    self._touch("messages", row["message_id"])

    def mark_deleted(self, files: list[File]) -> None:
        """Not their copies in the conversations that continue elsewhere: the oldest one is then listed instead, as when
        a conversation is deleted."""
        with self.write():
            for file in files:
                self._db.execute("UPDATE files SET deleted = 1, folder = NULL WHERE id = ?", (file.id,))
                self._touch("messages", file.message_id)

    def folders(self, agent: str = "") -> list[dict[str, Any]]:
        """Their names and how many files each has, as find_files gives them."""
        return [dict(row) for row in self._db.execute(
            "SELECT f.folder AS name, count(*) AS files FROM files f JOIN messages m ON m.id = f.message_id "
            "JOIN conversations c ON c.id = m.conversation_id WHERE f.folder IS NOT NULL AND f.missing IS NULL "
            f"AND NOT f.deleted AND NOT c.locked AND (:agent = '' OR c.agent_id = :agent) AND {_ONLY_FILE} "
            "GROUP BY f.folder ORDER BY f.folder COLLATE NOCASE", {"agent": agent})]

    def find_files(self, text: str, kind: str, before: float | None, limit: int, folder: str = "",
                   agent: str = "") -> list[dict[str, Any]]:
        """The files of every conversation, or of those of an agent, the latest first, with where they are."""
        name = "%" + text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        rows = self._db.execute(
            "SELECT f.id, m.id AS message, m.conversation_id AS conversation, m.role FROM files f "
            "JOIN messages m ON m.id = f.message_id JOIN conversations c ON c.id = m.conversation_id "
            f"WHERE f.missing IS NULL AND NOT f.deleted AND NOT c.locked AND {_ONLY_FILE} "
            "AND f.name LIKE :name ESCAPE '\\' AND (:agent = '' OR c.agent_id = :agent) "
            "AND (:kind = '' OR f.kind = :kind) AND (:folder = '' OR f.folder = :folder) AND f.created_at < :before "
            "ORDER BY f.created_at DESC LIMIT :limit",
            {"name": name, "agent": agent, "kind": kind, "folder": folder, "before": before or 2**62,
             "limit": limit}).fetchall()
        return [{**file.view(), "message": row["message"], "conversation": row["conversation"], "role": row["role"]}
                for row in rows if (file := self.file(row["id"]))]

    def set_transcript(self, file: File, text: str) -> None:
        """What a voice note says. It is also the text of a message that has no other, to be read and searched."""
        self.update_file(file, missing=file.missing, info={**file.info, "transcript": text})
        with self.write():
            self._db.execute("UPDATE messages SET text = ? WHERE id = ? AND text = ''", (text, file.message_id))
            self._touch("messages", file.message_id)

    def unfinished_files(self) -> list[File]:
        return self._all(File, "SELECT * FROM files WHERE missing IS NOT NULL ORDER BY created_at")

    # ── blocks ──

    def blocks(self, message_id: str) -> list[Block]:
        return self._all(Block, "SELECT * FROM blocks WHERE message_id = ? ORDER BY n", message_id)

    def block(self, identifier: str) -> Block | None:
        return self._one(Block, "SELECT * FROM blocks WHERE id = ?", identifier)

    def add_block(self, message_id: str, kind: str, data: dict[str, Any]) -> str:
        identifier = secrets.token_hex(16)
        with self.write():
            self._db.execute("INSERT INTO blocks (id, message_id, n, type, data) VALUES (?, ?, "
                             "(SELECT count(*) FROM blocks WHERE message_id = ?), ?, ?)",
                             (identifier, message_id, message_id, kind, json.dumps(data)))
            self._touch("messages", message_id)
        return identifier

    def answer_block(self, block: Block, state: dict[str, Any], *, open: bool, told: bool) -> None:
        """`told`: the agent learns it another way than from the list of changes that opens its next prompt."""
        with self.write():
            self._db.execute("UPDATE blocks SET state = ?, open = ?, told = ? WHERE id = ?",
                             (json.dumps(state), open, json.dumps(state if told else block.told), block.id))
            self._touch("messages", block.message_id)

    def close_blocks(self, message_id: str, kinds: tuple[str, ...]) -> None:
        """Nobody waits for these answers any more."""
        for block in self.blocks(message_id):
            if block.open and block.type in kinds:
                self.answer_block(block, block.state, open=False, told=True)

    def changed_blocks(self, conversation_id: str) -> list[Block]:
        """Those that the user changed and that the agent does not know of. From before its memory, only those that
        they answered: that answer is a message, which means nothing without its question."""
        return self._all(Block, "SELECT b.* FROM blocks b JOIN messages m ON m.id = b.message_id "
                                "WHERE m.conversation_id = ? AND b.state != b.told AND (m.position >= ? OR NOT b.open) "
                                "ORDER BY m.position, b.n", conversation_id, self.memory_start(conversation_id))

    def tell_blocks(self, told: list[Block]) -> None:
        for block in told:
            self._db.execute("UPDATE blocks SET told = ? WHERE id = ?", (json.dumps(block.state), block.id))

    # ── live activities ──

    def set_activity(self, message_id: str, device_id: str, token: str) -> None:
        """A token is that of one activity: it leaves the message or the device that had it before."""
        with self.write():
            self._db.execute("DELETE FROM activities WHERE token = ?", (token,))
            self._db.execute("INSERT INTO activities VALUES (?, ?, ?) ON CONFLICT DO UPDATE SET token = excluded.token",
                             (message_id, device_id, token))

    def activities(self, message_id: str) -> list[tuple[str, str]]:
        """(device, token)."""
        return [(row["device_id"], row["token"]) for row in
                self._db.execute("SELECT device_id, token FROM activities WHERE message_id = ?", (message_id,))]

    def end_activity(self, message_id: str) -> None:
        self._db.execute("DELETE FROM activities WHERE message_id = ?", (message_id,))

    def orphan_activities(self, conversation_id: str, message_id: str | None = None) -> None:
        """Those of a conversation, or of one message, that goes away: only `orphans` can still end them."""
        self.orphans += [(row["device_id"], row["token"]) for row in self._db.execute(
            "DELETE FROM activities WHERE message_id IN (SELECT id FROM messages WHERE conversation_id = ?1 "
            "AND (?2 IS NULL OR id = ?2)) RETURNING device_id, token", (conversation_id, message_id)).fetchall()]

    def followed(self) -> set[str]:
        """The answers that have a Live Activity."""
        return {row["id"] for row in self._db.execute(
            "SELECT a.id FROM activities JOIN messages m ON m.id = message_id "
            "JOIN messages a ON a.id = coalesce(m.turn_id, m.id) WHERE a.role = 'agent'")}

    def unread(self) -> int:
        """Conversations with something new, for the badge of the app. All the runs of a task count for one."""
        return int(self._db.execute(
            f"SELECT count(DISTINCT coalesce(task_id, id)) FROM conversations c WHERE {_UNREAD}").fetchone()[0])

    def unread_conversations(self) -> list[Conversation]:
        """The same, the latest first. The last run of a task stands for the others."""
        found: dict[str, Conversation] = {}
        for one in self._all(Conversation, f"SELECT * FROM conversations c WHERE {_UNREAD} ORDER BY active_at DESC"):
            found.setdefault(one.task_id or one.id, one)
        return list(found.values())

    def news(self) -> list[Message]:
        """What the badge counts, message by message."""
        return self._all(Message, "SELECT m.* FROM messages m JOIN conversations c ON c.id = m.conversation_id "
                                  "WHERE m.role = 'agent' AND m.finished IS NOT NULL AND m.position > c.read_through "
                                  "AND NOT c.archived AND c.chief IS NULL")

    def open_questions(self) -> list[tuple[Block, Conversation]]:
        """What the agents ask and nobody has answered, the latest first. A copy asks nothing by itself. Once the agent
        got another message of the user, both went on without it. An answer to another question is no such message."""
        found = self._all(
            Block, "SELECT b.*, (SELECT min(rev) FROM block_states WHERE block_id = b.id) AS asked FROM blocks b "
                   "JOIN messages m ON m.id = b.message_id JOIN conversations c ON c.id = m.conversation_id "
                   f"WHERE {_ASKS} AND m.source IS NULL AND NOT c.archived AND NOT EXISTS "
                   "(SELECT 1 FROM messages WHERE conversation_id = c.id AND finished > asked AND role = 'user' "
                   "AND kind = 'chat' AND sender IS NULL AND id NOT GLOB '*-answer') ORDER BY asked DESC")
        return [(block, conversation) for block in found if (message := self.message(block.message_id))
                and (conversation := self.conversation(message.conversation_id))]

    def at_work(self) -> list[tuple[Conversation, float]]:
        """The conversations whose agent works, or one that works for it, and since when: the latest first. Not an agent
        that waits for an answer."""
        return [(conversation, row["since"]) for row in self._db.execute(
            "SELECT coalesce(w.chief, w.id) AS id, min(m.started_at) AS since FROM messages m JOIN conversations w "
            "ON w.id = m.conversation_id WHERE m.status = 'running' AND NOT w.archived AND NOT EXISTS "
            f"(SELECT 1 FROM blocks b WHERE b.message_id = m.id AND {_ASKS}) GROUP BY 1 ORDER BY since DESC").fetchall()
            if (conversation := self.conversation(row["id"]))]

    # ── the queue ──

    def waiting(self) -> list[str]:
        """The conversations where something waits for a turn, the oldest first."""
        return [row[0] for row in self._db.execute(
            "SELECT conversation_id FROM messages WHERE status = 'queued' GROUP BY conversation_id ORDER BY min(n)")]

    def queued(self, conversation_id: str) -> list[Message]:
        return self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? AND status = 'queued' "
                                  "ORDER BY position", conversation_id)

    def busy(self, conversation_id: str) -> bool:
        """An answer is being written, or something waits for one."""
        return bool(self._db.execute("SELECT 1 FROM messages WHERE conversation_id = ? AND "
                                     "status IN ('queued', 'running') LIMIT 1", (conversation_id,)).fetchone())

    def take(self, conversation_id: str, answer_id: str, backend: str, model: str | None,
             alone: Callable[[Message], bool] = lambda message: False) -> Taken | None:
        """Open a turn for everything that waits, but the messages that need a turn alone. None when nothing waits.

        `answer_id` is for a new answer: a queued one, to run again or to resume, keeps its own."""
        waiting = _together(self.queued(conversation_id), alone)
        if not waiting:
            return None
        # The agent has somebody to answer anyway: it is told now what its sub-agents have done so far.
        if not alone(waiting[0]) and any(message.role == "user" and not message.is_report for message in waiting):
            waiting = [*self.waiting_reports(conversation_id), *waiting]
        again = next((message for message in waiting if message.role == "agent"), None)
        messages = [message for message in waiting if message.role == "user"]
        answer_id = again.id if again else answer_id
        with self.write() as revision:
            if again is None:
                self._insert(answer_id, revision, conversation_id, "agent", "chat", "running")
            else:
                self._update(answer_id, status="running", position=self._next_position(conversation_id))
            self._update(answer_id, backend=backend, model=model, started_at=time.time())
            self._db.execute(
                "INSERT INTO earlier_steps SELECT message_id, n + (SELECT coalesce(max(n), 0) FROM earlier_steps "
                "WHERE message_id = ?1), kind, label, detail, ok, started_at, ended_at FROM steps "
                "WHERE message_id = ?1 AND kind != 'text'", (answer_id,))
            earlier = self._all(Step, "SELECT * FROM earlier_steps WHERE message_id = ? ORDER BY n", answer_id)
            self._db.execute("DELETE FROM steps WHERE message_id = ?", (answer_id,))
            for message in messages:
                self._update(message.id, status="done", finished=revision, turn_id=answer_id, held=0)
            self._keep_last(conversation_id)
        answer = self.message(answer_id)
        assert answer is not None
        resumes = again is not None and not any(message.turn_id == answer_id for message in messages)
        return Taken(answer, again is not None, resumes, earlier)

    def join(self, answer: Message, messages: list[Message]) -> list[Message]:
        """Give waiting messages to a turn at work. Its answer moves after them. No session knows them yet: see `given`
        and `heard`."""
        if messages:
            with self.write() as revision:
                for message in messages:
                    self._update(message.id, status="done", finished=revision, turn_id=answer.id)
                self._update(answer.id, position=self._next_position(answer.conversation_id))
                self._keep_last(answer.conversation_id)
        return messages

    def holds(self, conversation_id: str) -> bool:
        """Something waits for the end of the answer: what comes next waits behind it."""
        return bool(self._db.execute("SELECT 1 FROM messages WHERE conversation_id = ? AND held LIMIT 1",
                                     (conversation_id,)).fetchone())

    def let_join(self, conversation_id: str, through: int = 2**62) -> None:
        """What was held up to this position is not any more."""
        with self.write():
            for message in self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? AND held "
                                              "AND position <= ? ORDER BY position", conversation_id, through):
                self._update(message.id, held=0)

    def _keep_last(self, conversation_id: str) -> None:
        """The answer has just moved, or begun: what still waits stays under it. A fresh one cannot move."""
        for message in self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? AND turn_id IS NULL "
                                          "AND role = 'user' AND status IN ('waiting', 'queued') AND NOT fresh "
                                          "ORDER BY position", conversation_id):
            self._update(message.id, position=self._next_position(conversation_id))

    def put_back(self, messages: list[Message]) -> None:
        """They could not join after all."""
        with self.write():
            for message in messages:
                self._update(message.id, status="queued", finished=None, turn_id=None, session_id=None)

    def drop_queue(self, conversation_id: str, among: set[str] | None = None) -> list[Message]:
        """After a stop, what waits starts nothing: the agent gets it with the user's next message. Returns it."""
        messages = [message for message in (*self.queued(conversation_id), *self.waiting_reports(conversation_id))
                    if among is None or message.id in among]
        if messages:
            with self.write() as revision:
                for message in messages:
                    self._update(message.id, status="stopped", finished=revision, held=0)
        return messages

    def queue_again(self, answer: Message, backend: str | None) -> None:
        """Run a failed turn again, maybe with another CLI, which the conversation then keeps."""
        with self.write():
            for message in self.turn_messages(answer.id):
                # The session that worked on what a neutral agent begins with still has it.
                self._update(message.id, status="queued", finished=None,
                             session_id=message.session_id if message.opening else None)
            self._update(answer.id, status="queued", position=self._next_position(answer.conversation_id), text="",
                         finished=None, session_id=None, given_through=None, started_at=None, ended_at=None, actions=0,
                         failure=None, error="", notice="", retry_at=None)
            if backend is not None:
                self._set("conversations", answer.conversation_id, {"backend": backend, "model": None})

    def plan_retry(self, answer_id: str, at: float) -> None:
        with self.write():
            self._update(answer_id, retry_at=at)

    def due_retries(self, now: float) -> list[Message]:
        return self._all(Message, "SELECT * FROM messages WHERE retry_at <= ? ORDER BY position", now)

    def cancel_retries(self, conversation_id: str) -> None:
        """The user went on without them."""
        planned = self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? AND retry_at IS NOT NULL",
                            conversation_id)
        if planned:
            with self.write():
                for answer in planned:
                    self._update(answer.id, retry_at=None)

    def queue_resume(self, answer_id: str, cut: Message) -> None:
        """A new turn that goes on with one that was cut: a queued answer that no message asks for."""
        with self.write() as revision:
            self._insert(answer_id, revision, cut.conversation_id, "agent", "chat", "queued")
            self._update(answer_id, mission=self.is_mission(cut))

    # ── sub-agents ──

    def sub_agents(self, conversation_id: str) -> list[Conversation]:
        return self._all(Conversation, "SELECT * FROM conversations WHERE chief = ? ORDER BY created_at",
                         conversation_id)

    def is_mission(self, answer: Message) -> bool:
        """Its chief waits for this answer: a message of the chief is among those that it answers."""
        return bool(answer.mission) or any(message.mission or (message.sender and not message.is_report)
                                           for message in self.turn_messages(answer.id))

    def on_mission(self, conversation_id: str) -> set[str]:
        """The sub-agents of this conversation that work for it, or are about to."""
        return {row["id"] for row in self._db.execute(
            "SELECT DISTINCT c.id FROM conversations c JOIN messages m ON m.conversation_id = c.id WHERE c.chief = ? "
            "AND m.status IN ('waiting', 'queued', 'running') AND (m.sender IS NOT NULL OR m.mission OR EXISTS "
            "(SELECT 1 FROM messages q WHERE q.turn_id = m.id AND (q.sender IS NOT NULL OR q.mission)))",
            (conversation_id,))}

    def report(self, identifier: str, conversation_id: str, text: str, sender: str) -> None:
        """The end of a mission, for its chief. It waits for those of the other sub-agents: see `gather_reports`."""
        with self.write() as revision:
            self._insert(identifier, revision, conversation_id, "user", "event", "waiting", text, sender=sender)

    def waiting_reports(self, conversation_id: str) -> list[Message]:
        return self._all(Message, "SELECT * FROM messages WHERE conversation_id = ? AND status = 'waiting' "
                                  "AND kind = 'event' AND sender IS NOT NULL ORDER BY position", conversation_id)

    def hold_reports(self, conversation_id: str) -> None:
        """Another mission begins before the chief heard of them: they wait for its end too."""
        with self.write():
            for message in self.queued(conversation_id):
                if message.is_report:
                    self._update(message.id, status="waiting")

    def forget_reports(self, conversation_id: str, senders: list[str]) -> None:
        """These sub-agents are as if they had never been."""
        told = [message for message in self.messages(conversation_id) if message.sender in senders]
        with self.write():
            self._erase(told)
            self._touch("conversations", conversation_id)

    def gather_reports(self, conversation_id: str) -> bool:
        """Queue them all for a single turn, once no sub-agent is on a mission. True if there is one."""
        reports = [] if self.on_mission(conversation_id) else self.waiting_reports(conversation_id)
        with self.write():
            for report in reports:
                self._update(report.id, status="queued")
        return bool(reports)

    # ── answers ──

    def begin(self, answer_id: str, conversation_id: str, kind: str, backend: str, model: str | None,
              opens: bool = False) -> Message:
        """The answer of a turn that no message asks for, such as a task's. `opens`: it knows nothing of the others."""
        with self.write() as revision:
            fresh = opens and self._db.execute("SELECT 1 FROM messages WHERE conversation_id = ? AND NOT opening "
                                               "LIMIT 1", (conversation_id,)).fetchone() is not None
            self._insert(answer_id, revision, conversation_id, "agent", kind, "running")
            self._update(answer_id, backend=backend, model=model, started_at=time.time(), fresh=int(fresh))
        answer = self.message(answer_id)
        assert answer is not None
        return answer

    def finish(self, answer: Message, status: str, text: str, *, backend: str = "", model: str = "", actions: int = 0,
               failure: str | None = None, error: str = "", notice: str = "", anchor: str = "") -> None:
        now = time.time()
        with self.write() as revision:
            self._update(answer.id, status=status, text=text, finished=revision, ended_at=now, actions=actions,
                         backend=backend or answer.backend, model=model or answer.model, failure=failure, error=error,
                         notice=notice, anchor=anchor or None)
            self._db.execute("UPDATE steps SET ended_at = ? WHERE message_id = ? AND ended_at IS NULL",
                             (now, answer.id))
            if status == "done":
                self._db.execute("DELETE FROM earlier_steps WHERE message_id = ?", (answer.id,))
            self._db.execute("UPDATE conversations SET active_at = ?, archived = 0 WHERE id = ?",
                             (now, answer.conversation_id))
            self._touch("conversations", answer.conversation_id)

    def name(self, conversation_id: str, title: str = "") -> None:
        """Its first answer gave it this title, or none: the beginning of the user's message then stays."""
        with self.write():
            self._db.execute("UPDATE conversations SET titled = 1, title = coalesce(nullif(?, ''), title) WHERE id = ?",
                             (title[:TITLE_CHARS], conversation_id))
            self._touch("conversations", conversation_id)

    def recover(self) -> list[Message]:
        """At the start: what was at work was cut, and waits for the user's choice. Returns these answers."""
        with self.write() as revision:
            cut = self._all(Message, "SELECT * FROM messages WHERE status = 'running'")
            for answer in cut:
                last = self._db.execute("SELECT max(coalesce(ended_at, started_at)) FROM steps WHERE message_id = ?",
                                        (answer.id,)).fetchone()[0]
                actions = sum(step.kind != "text" for step in self.steps(answer.id))
                self._update(answer.id, status="interrupted", finished=revision, ended_at=last or answer.started_at,
                             actions=actions)
            for row in self._db.execute("SELECT message_id FROM blocks WHERE type = 'approval' AND open").fetchall():
                self.close_blocks(row["message_id"], ("approval",))  # what waited for it is forgotten
        return cut

    # ── steps ──
    # They have no revision: the app gets them live, then asks for those of a message when it shows them.

    def add_step(self, message_id: str, n: int, kind: str, label: str, detail: str, *, ok: bool | None = None,
                 ended: bool = False) -> Step:
        now = time.time()
        step = Step(message_id, n, kind, label, detail, ok, now, now if ended else None)
        self._db.execute("INSERT INTO steps (message_id, n, kind, label, detail, ok, started_at, ended_at) "
                         "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                         (message_id, n, kind, label, detail, ok, step.started_at, step.ended_at))
        return step

    def end_step(self, step: Step, ok: bool) -> Step:
        ended = Step(step.message_id, step.n, step.kind, step.label, step.detail, ok, step.started_at, time.time())
        self._db.execute("UPDATE steps SET ok = ?, ended_at = ? WHERE message_id = ? AND n = ?",
                         (ok, ended.ended_at, step.message_id, step.n))
        return ended

    def drop_step(self, message_id: str, n: int) -> None:
        self._db.execute("DELETE FROM steps WHERE message_id = ? AND n = ?", (message_id, n))

    def steps(self, message_id: str) -> list[Step]:
        return self._all(Step, "SELECT * FROM steps WHERE message_id = ? ORDER BY n", message_id)

    def actions(self, message_id: str) -> list[Step]:
        return [step for step in self.steps(message_id) if step.kind != "text"]

    # ── the CLIs' sessions ──

    def session(self, conversation_id: str, agent_id: str, backend: str) -> Session | None:
        """Not one from before the present memory: it is kept in case that memory leaves nothing, see TaskRuns."""
        return self._one(Session, "SELECT * FROM sessions WHERE conversation_id = ? AND agent_id = ? AND backend = ? "
                                  "AND since = ?", conversation_id, agent_id, backend,
                         self.memory_start(conversation_id))

    def open_session(self, conversation_id: str, agent_id: str, backend: str, cli_id: str) -> None:
        """The CLI's own id for the conversation. Another one than before replaces it."""
        known = self.session(conversation_id, agent_id, backend)
        if known is not None and known.cli_id == cli_id:
            return
        with self.write():
            if known is None:
                for former in self.sessions(conversation_id):  # from before the present memory
                    if (former.agent_id, former.backend) == (agent_id, backend):
                        self.lose_session(former)
                self._db.execute("INSERT INTO sessions (conversation_id, agent_id, backend, cli_id, since) "
                                 "VALUES (?, ?, ?, ?, ?)", (conversation_id, agent_id, backend, cli_id,
                                                            self.memory_start(conversation_id)))
            else:
                if not known.fork:  # otherwise the former one is still that of another conversation
                    self.expire(backend, known.cli_id, agent_id)
                self._db.execute("UPDATE sessions SET cli_id = ?, context = '{}' WHERE id = ?", (cli_id, known.id))

    def lose_session(self, session: Session) -> None:
        """The next one is given everything again."""
        with self.write():
            if not session.fork:
                self.expire(session.backend, session.cli_id, session.agent_id)
            self._db.execute("DELETE FROM sessions WHERE id = ?", (session.id,))

    def expire(self, backend: str, cli_id: str, agent_id: str) -> None:
        """This session is of no more use: it has to be erased from the CLI's own files."""
        self.expire_in(backend, cli_id, self.folder / "agents" / agent_id)

    def expire_in(self, backend: str, cli_id: str, folder: Path) -> None:
        """`folder` is where it was started."""
        with self.write():
            self._db.execute("INSERT OR IGNORE INTO expired_sessions VALUES (?, ?, ?)", (backend, cli_id, str(folder)))

    def given(self, answer_id: str, session_id: int, revision: int, seen: dict[str, str],
              unread: Collection[str] = ()) -> None:
        """The CLI works on its prompt: its session now knows everything finished up to this revision, and the messages
        of the turn, but those that joined it and that the agent has not read."""
        with self.write():
            self._db.execute("UPDATE sessions SET given_through = ?, seen = ? WHERE id = ?",
                             (revision, json.dumps(seen), session_id))
            self._db.execute("UPDATE messages SET session_id = ?, given_through = ? WHERE id = ?",
                             (session_id, revision, answer_id))
            self._db.execute("UPDATE messages SET session_id = ? WHERE turn_id = ? AND id NOT IN "
                             "(SELECT value FROM json_each(?))", (session_id, answer_id, json.dumps(list(unread))))

    def heard(self, session_id: int, messages: Collection[str]) -> None:
        """The agent has read these messages, which joined its turn."""
        with self.write():
            self._db.executemany("UPDATE messages SET session_id = ? WHERE id = ?",
                                 [(session_id, message) for message in messages])

    def sessions(self, conversation_id: str) -> list[Session]:
        return self._all(Session, "SELECT * FROM sessions WHERE conversation_id = ?", conversation_id)

    def knows_any(self, session: Session, messages: list[Message]) -> bool:
        """This session was told one of these messages, or said it."""
        return any(message.session_id == session.id or
                   (message.finished is not None and message.finished <= session.given_through) for message in messages)

    def replace_session(self, session: Session, cli_id: str, kept: list[Message], given_through: int) -> None:
        """A shorter copy of a session, once it is ready: it knows `kept`, and what else it was given up to there."""
        with self.write():
            self._db.execute("INSERT INTO sessions (conversation_id, agent_id, backend, cli_id, given_through, since) "
                             "VALUES (?, ?, ?, ?, ?, ?)", (session.conversation_id, session.agent_id, session.backend,
                                                           cli_id, given_through, session.since))
            made = self.session(session.conversation_id, session.agent_id, session.backend)
            assert made is not None
            self._db.executemany("UPDATE messages SET session_id = ? WHERE id = ?",
                                 [(made.id, message.id) for message in kept])

    def drop_session(self, session: Session) -> None:
        """Without leaving it to be erased yet."""
        with self.write():
            self._db.execute("DELETE FROM sessions WHERE id = ?", (session.id,))

    def delete_messages(self, conversation_id: str, messages: list[Message]) -> None:
        gone = {message.id for message in messages}
        with self.write():
            for message in self.messages(conversation_id):
                if message.opening and message.turn_id in gone and message.id not in gone:  # the next turn needs it
                    self._update(message.id, turn_id=None)
            self._erase(messages)
            # The cut sessions forgot what the user did with the blocks that are left: they are told again.
            self._db.execute("UPDATE blocks SET told = '{}' WHERE message_id IN "
                             "(SELECT id FROM messages WHERE conversation_id = ?)", (conversation_id,))
            self._touch("conversations", conversation_id)

    def clone(self, origin: Conversation, messages: list[Message], conversation_id: str, seed: str,
              files: dict[str, str]) -> dict[str, str]:
        """A new conversation like `origin`, with copies of these messages, which end with the answer that it continues.
        `files`: the ids of theirs, and of the copies that are ready. Returns the ids of the copied messages
        by those of the originals.

        The copies keep what tells who knew what: `finished`, `given_through` and `anchor`. A block is as it was at the
        end of that answer, whatever the user did with it since."""
        answer, ids = messages[-1], {message.id: secrets.token_hex(16) for message in messages}
        ended = {message.id: max(message.finished or 0, answer.finished or 0) for message in messages}

        def rows(table: str, column: str = "message_id", among: Iterable[str] = ids) -> list[dict[str, Any]]:
            return [dict(row) for row in self._db.execute(
                f"SELECT * FROM {table} WHERE {column} IN (SELECT value FROM json_each(?))",
                (json.dumps(list(among)),))]

        with self.write() as revision:
            self._db.execute("PRAGMA defer_foreign_keys = ON")  # a question comes before its turn
            self.add_conversation(conversation_id, origin.agent_id, origin.title)
            self._set("conversations", conversation_id, {
                "parent": answer.id, "seed": seed, "backend": origin.backend, "model": origin.model,
                "effort": origin.effort, "locked": origin.locked, "read_through": answer.position,
                "next_position": answer.position + 1})
            # Not `chat`: nothing in them can run again, nor is new to the review of the memory. A change only holds the
            # last ones. The app asks for the others when it goes up to them.
            self._add_rows("messages", [
                {**row, "n": None, "id": ids[row["id"]], "conversation_id": conversation_id, "rev": -revision,
                 "kind": "copy" if row["kind"] == "chat" else row["kind"], "turn_id": ids.get(row["turn_id"]),
                 "session_id": None, "retry_at": None, "source": row["source"] or row["id"]}
                for row in sorted(rows("messages", "id"), key=lambda row: int(row["position"]))])
            for message in messages[-PAGE:]:
                self._touch("messages", ids[message.id])
            self._add_rows("steps", [{**row, "message_id": ids[row["message_id"]]} for row in rows("steps")])
            blocks = {row["id"]: row for row in rows("blocks")}
            states = [row for row in sorted(rows("block_states", "block_id", blocks), key=lambda row: int(row["rev"]))
                      if row["rev"] <= ended[blocks[row["block_id"]]["message_id"]]]
            for row in states:  # the last one stays. The exchanges say it to an agent that gets them in words.
                blocks[row["block_id"]] |= {"state": row["state"], "open": row["open"], "told": row["state"]}
            copies = {identifier: secrets.token_hex(16) for identifier in blocks}
            for identifier, row in blocks.items():
                row |= {"id": copies[identifier], "message_id": ids[row["message_id"]]}
                if row["type"] == "album":
                    data = json.loads(row["data"])
                    row["data"] = json.dumps({**data, "files": [files.get(file, file) for file in data["files"]]})
            self._add_rows("blocks", list(blocks.values()))
            self._add_rows("block_states", [{**row, "block_id": copies[row["block_id"]]} for row in states])
            self._add_rows("files", [{**row, "id": files[row["id"]], "message_id": ids[row["message_id"]],
                                      "upload_key": None, "source": row["source"] or row["id"]}
                                     for row in rows("files")])
        return ids

    def _add_rows(self, table: str, rows: list[dict[str, Any]]) -> None:
        """Whole rows, all with the same columns."""
        if rows:
            self._db.executemany(f"INSERT INTO {table} ({', '.join(rows[0])}) VALUES ({', '.join('?' * len(rows[0]))})",
                                 [tuple(row.values()) for row in rows])

    def branch_session(self, conversation_id: str, origin: Session, cli_id: str, answer: Message, said: list[str],
                       fork: bool) -> None:
        """The session of a clone, as it was at the end of this answer. It said these messages. `fork`: it is still the
        other one's, to copy at the first turn."""
        with self.write():
            self._db.execute("INSERT INTO sessions (conversation_id, agent_id, backend, cli_id, given_through, "
                             "context, since) VALUES (?, ?, ?, ?, ?, ?, ?)",
                             (conversation_id, origin.agent_id, origin.backend, cli_id, answer.given_through or 0,
                              json.dumps({"fork": True} if fork else {}), self.memory_start(conversation_id)))
            session = self.session(conversation_id, origin.agent_id, origin.backend)
            assert session is not None
            self._db.executemany("UPDATE messages SET session_id = ? WHERE id = ?", [(session.id, id) for id in said])
            self._db.execute(  # it only knows of the blocks what it was told by then
                "UPDATE blocks SET told = coalesce((SELECT told FROM block_states WHERE block_id = blocks.id AND "
                "rev <= ? ORDER BY rev DESC LIMIT 1), told) WHERE message_id IN "
                "(SELECT id FROM messages WHERE conversation_id = ?)", (answer.finished, conversation_id))

    def drop_forks(self, session: Session) -> None:
        """It is about to learn more: the clones that have not copied it yet must not. They get the exchanges."""
        self._db.execute("DELETE FROM sessions WHERE backend = ? AND cli_id = ? AND id != ?",
                         (session.backend, session.cli_id, session.id))

    def expired(self) -> list[tuple[str, str, str]]:
        """(backend, session, the folder it was started in)."""
        # Codex refuses to delete a parent while its fork exists. Its UUIDs sort by creation time.
        rows = self._db.execute("SELECT backend, cli_id, folder FROM expired_sessions ORDER BY backend, cli_id DESC")
        return [tuple(row) for row in rows]

    def erased(self, backend: str, cli_id: str) -> None:
        self._db.execute("DELETE FROM expired_sessions WHERE backend = ? AND cli_id = ?", (backend, cli_id))

    def update_session(self, session_id: int, seen: dict[str, str], context: dict[str, Any]) -> None:
        with self.write():
            self._db.execute("UPDATE sessions SET seen = ?, context = ? WHERE id = ?",
                             (json.dumps(seen), json.dumps(context), session_id))

    def measured(self, session: Session, context: dict[str, Any]) -> None:
        """After its turn. Nothing to do if another session has replaced it meanwhile."""
        with self.write():
            self._db.execute("UPDATE sessions SET context = ? WHERE id = ? AND cli_id = ?",
                             (json.dumps(context), session.id, session.cli_id))
            self._touch("conversations", session.conversation_id)

    def missed(self, answer: Message, session: Session | None) -> list[Message]:
        """What was finished in the present memory and that this session was not given, apart from the present turn.

        By revision, not by position: a task may end long after the messages that follow it."""
        return self._all(
            Message, "SELECT * FROM messages WHERE conversation_id = ? AND finished > ? AND session_id IS NOT ? "
                     "AND turn_id IS NOT ? AND id != ? AND position >= ? ORDER BY position",
            answer.conversation_id, session.given_through if session else 0, session.id if session else -1,
            answer.id, answer.id, self.memory_start(answer.conversation_id))

    # ── tasks ──

    def task(self, identifier: str) -> Task | None:
        return self._one(Task, "SELECT * FROM tasks WHERE id = ?", identifier)

    def tasks(self) -> list[Task]:
        return self._all(Task, "SELECT * FROM tasks ORDER BY name")

    def add_task(self, identifier: str, name: str, schedule: str, next_run: float | None, *, prompt: str = "",
                 command: str = "", text: str = "", agent_id: str | None = None, conversation_id: str | None = None,
                 ring: bool | None = None, runs: str = "apart", own: bool = False, builtin: bool = False) -> None:
        with self.write() as revision:
            self._db.execute(
                "INSERT INTO tasks (id, rev, agent_id, conversation_id, name, schedule, prompt, command, text, "
                "next_run, ring, runs, own, builtin) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (identifier, revision, agent_id, conversation_id, name, schedule, prompt, command, text, next_run,
                 ring, runs, own, builtin))
            self._touch("tasks", identifier)

    def update_task(self, identifier: str, values: dict[str, Any]) -> None:
        with self.write():
            self._set("tasks", identifier, values)

    def forget_done_tasks(self) -> None:
        for task in self._all(Task, "SELECT * FROM tasks WHERE done_at < ?", time.time() - _DONE_DAYS * _DAY_S):
            self.delete_task(task.id)

    def delete_task(self, identifier: str) -> None:
        with self.write():
            self._db.execute("DELETE FROM tasks WHERE id = ?", (identifier,))
            self._deleted.append(("task", identifier))

    # ── the memory review ──

    def quiet_conversations(self, after: float, before: float) -> list[tuple[str, dict[str, Any]]]:
        """Those that ended between these times, whose agent has where to write, with the progress of their review.

        Not the locked ones: what they say must not show up in the memory."""
        return [(row["id"], json.loads(row["review"])) for row in self._db.execute(
            "SELECT c.id, c.review FROM conversations c JOIN agents a ON a.id = c.agent_id WHERE c.active_at > ? "
            "AND c.active_at < ? AND NOT c.locked AND NOT a.neutral AND (a.memory AND a.memory_write OR a.own_memory) "
            "AND c.origin = 'app' AND EXISTS (SELECT 1 FROM messages m WHERE m.conversation_id = c.id "
            "AND m.role = 'user' AND m.kind = 'chat' AND NOT m.opening "
            "AND (m.position > coalesce(c.review ->> 'through', 0) OR m.created_at > c.review ->> 'at')) "
            "ORDER BY c.active_at", (after, before))]

    def own_words(self, conversation_id: str) -> dict[int, tuple[float, str]]:
        """What the user wrote and said themselves, by position, and when: nothing shared, no answer to a block."""
        found = {}
        for row in self._db.execute(
                "SELECT position, created_at, text, (SELECT json_group_array(info ->> 'transcript') FROM files "
                "WHERE message_id = m.id AND kind = 'voice') AS spoken FROM messages m WHERE conversation_id = ? "
                "AND role = 'user' AND kind = 'chat' AND NOT opening AND shared = '' ORDER BY position",
                (conversation_id,)):
            # The text of a voice note without any other text is its transcript.
            words = dict.fromkeys(text for text in (row["text"], *json.loads(row["spoken"])) if text)
            if words:
                found[row["position"]] = (row["created_at"], "\n".join(words))
        return found

    def set_review(self, conversation_id: str, progress: dict[str, Any]) -> None:
        self._db.execute("UPDATE conversations SET review = ? WHERE id = ?", (json.dumps(progress), conversation_id))

    def memory_changes(self, agent_id: str | None, state: str) -> list[MemoryChange]:
        """Those of an agent's own memory, or of the general one. The latest first."""
        return self._all(MemoryChange, "SELECT * FROM memory_changes WHERE agent_id IS ? AND state = ? ORDER BY n DESC",
                         agent_id, state)

    def memory_change(self, identifier: str) -> MemoryChange | None:
        return self._one(MemoryChange, "SELECT * FROM memory_changes WHERE id = ?", identifier)

    def add_memory_change(self, agent_id: str | None, state: str, values: dict[str, Any]) -> None:
        self._db.execute("INSERT INTO memory_changes (id, agent_id, state, date, file, before, after, quotes, "
                         "position) VALUES (:id, :agent, :state, :date, :file, :before, :after, :quotes, :position)",
                         {"id": secrets.token_hex(4), "agent": agent_id, "state": state, **values})

    def set_memory_change(self, identifier: str, state: str, position: int) -> None:
        self._db.execute("UPDATE memory_changes SET state = ?, position = ? WHERE id = ?",
                         (state, position, identifier))

    # ── devices ──

    def device(self, identifier: str) -> Device | None:
        return self._one(Device, "SELECT * FROM devices WHERE id = ?", identifier)

    def devices(self) -> list[Device]:
        return self._all(Device, "SELECT * FROM devices ORDER BY created_at")

    def add_device(self, identifier: str, name: str, public_key: bytes) -> None:
        now = time.time()
        with self.write() as revision:
            self._db.execute("INSERT INTO devices (id, rev, name, public_key, created_at, seen_at) "
                             "VALUES (?, ?, ?, ?, ?, ?)", (identifier, revision, name, public_key, now, now))
            self._touch("devices", identifier)

    def update_device(self, identifier: str, values: dict[str, Any]) -> None:
        """An iPhone that was paired twice has one token for both: only the last device to give it keeps it."""
        with self.write():
            if token := (values.get("push") or {}).get("token"):
                environment = values["push"].get("environment") or "production"
                for other in self.devices():
                    if (other.id != identifier and other.push.get("token") == token
                            and (other.push.get("environment") or "production") == environment):
                        self._set("devices", other.id, {"push": {}})
            self._set("devices", identifier, values)

    def signed(self, identifier: str, at: int) -> None:
        """A signature was accepted: an older one never will be. Of no interest to the app."""
        self._db.execute("UPDATE devices SET signed_at = ?, seen_at = ? WHERE id = ?", (at, time.time(), identifier))

    def delete_device(self, identifier: str) -> None:
        with self.write():
            self._db.execute("DELETE FROM devices WHERE id = ?", (identifier,))
            self._deleted.append(("device", identifier))

    # ── their widgets ──

    def set_widgets(self, device_id: str, token: str, environment: str, shown: str) -> None:
        """Without a token, it has none any more. One belongs to a single device: an iPhone that was paired twice has
        the same one for both."""
        with self.write():
            self._db.execute("DELETE FROM widgets WHERE device_id = ? OR token = ?", (device_id, token))
            if token:
                self._db.execute("INSERT INTO widgets VALUES (?, ?, ?, ?, ?)",
                                 (device_id, token, environment, shown, time.time()))

    def widgets(self, after: float) -> list[Widgets]:
        """Those that asked for what they show after this date. The others are forgotten."""
        self._db.execute("DELETE FROM widgets WHERE read_at <= ?", (after,))
        return self._all(Widgets, "SELECT * FROM widgets")

    def set_shown(self, token: str, shown: str) -> None:
        self._db.execute("UPDATE widgets SET shown = ? WHERE token = ?", (shown, token))

    def forget_widgets(self, token: str) -> None:
        self._db.execute("DELETE FROM widgets WHERE token = ?", (token,))

    # ── what the agents consume ──

    def add_usage(self, day: str, agent_id: str, backend: str, model: str, tokens: Tokens) -> None:
        self._db.execute(_ADD_USAGE.format(rows="VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"),
                         (day, agent_id if self.agent(agent_id) else "", backend, model, tokens.input, tokens.output,
                          tokens.cache_read, tokens.cache_write, int(tokens.estimated)))

    def usage_since(self, first: str) -> list[dict[str, Any]]:
        """Since this day, the oldest first."""
        return [{**dict(row), "estimated": bool(row["estimated"])} for row in self._db.execute(
            "SELECT day, agent_id AS agent, backend, model, input, output, cache_read, cache_write, estimated "
            "FROM usage WHERE day >= ? ORDER BY day, agent_id, backend, model", (first,))]

    # ── from one store to another ──

    def export(self, conversation_id: str) -> dict[str, list[dict[str, Any]]]:
        """The rows of a conversation, but its sessions."""
        messages = "SELECT id FROM messages WHERE conversation_id = ?"
        queries = {"conversations": "id = ?", "messages": "conversation_id = ?", "steps": f"message_id IN ({messages})",
                   "blocks": f"message_id IN ({messages})", "files": f"message_id IN ({messages})"}
        return {table: [dict(row) for row in
                        self._db.execute(f"SELECT * FROM {table} WHERE {where}", (conversation_id,))]
                for table, where in queries.items()}

    def restore(self, rows: dict[str, list[dict[str, Any]]], agent_id: str) -> None:
        """Rows of another store, as if everything had just been said: no session knows any of it."""
        with self.write() as revision:
            for table, found in rows.items():
                for row in found:
                    row = {**row, **({"rev": revision} if "rev" in row else {})}
                    if table == "conversations":
                        del row["n"]
                        row["agent_id"] = agent_id
                    elif table == "messages":
                        del row["n"]
                        row |= {"session_id": None, "given_through": None, "turn_id": None, "anchor": None,
                                "finished": revision if row["finished"] is not None else None}
                    self._db.execute(f"INSERT INTO {table} ({', '.join(row)}) VALUES ({', '.join('?' * len(row))})",
                                     tuple(row.values()))
                    if table in _VIEWS:
                        self._touch(table, row["id"])
            for row in rows["messages"]:
                self._db.execute("UPDATE messages SET turn_id = ? WHERE id = ?", (row["turn_id"], row["id"]))

    # ── search ──

    def search(self, text: str, limit: int = 20, *, without: str = "", agent: str = "",
               before: int | None = None) -> list[Found]:
        """Titles first, then messages, the latest first. Each word is a prefix.

        `before` is the number of the last message found, to go on after it. `without` leaves a conversation out."""
        query = _fts(text)
        if not query or self._path is None:
            return []
        among = "AND c.id != ? AND (? = '' OR c.agent_id = ?)"
        database = db.connect_to_read(self._path)
        try:
            titles = [] if before is not None else database.execute(
                "SELECT c.id, c.title, c.active_at, c.locked FROM titles_fts JOIN conversations c "
                f"ON c.n = titles_fts.rowid WHERE titles_fts MATCH ? {among} ORDER BY c.active_at DESC LIMIT ?",
                (query, without, agent, agent, limit)).fetchall()
            messages = database.execute(
                "SELECT m.n, m.id, m.source, m.created_at, m.conversation_id, c.title, c.locked, "
                "snippet(messages_fts, 0, '', '', '…', 24) AS extract FROM messages_fts "
                "JOIN messages m ON m.n = messages_fts.rowid JOIN conversations c ON c.id = m.conversation_id "
                f"WHERE messages_fts MATCH ? {among} AND messages_fts.rowid < ? "
                "AND NOT m.opening AND (m.sender IS NULL OR m.kind != 'event') "
                "AND NOT EXISTS ("  # it is found where it was said
                # Of a message and its copies, one is enough: the oldest that is not locked.
                "SELECT 1 FROM messages o JOIN conversations oc ON oc.id = o.conversation_id "
                "WHERE (o.id = coalesce(m.source, m.id) OR o.source = coalesce(m.source, m.id)) "
                "AND (oc.locked, o.n) < (c.locked, m.n) AND (? = '' OR oc.agent_id = ?)) "
                "ORDER BY messages_fts.rowid DESC LIMIT ?",
                (query, without, agent, agent, before or 2**62, agent, agent, limit - len(titles))).fetchall()
            return [*(Found(row["id"], row["title"], row["active_at"], bool(row["locked"])) for row in titles),
                    *(Found(row["conversation_id"], row["title"], row["created_at"], bool(row["locked"]), row["id"],
                            row["n"], row["source"], "" if row["locked"] else row["extract"]) for row in messages)]
        finally:
            database.close()


def _fts(text: str) -> str:
    """The query of an index for these words, each one a prefix. Empty without any."""
    # Composed characters, because \w does not match an accent that stands alone.
    return " ".join(f'"{word}"*' for word in re.findall(r"\w+", unicodedata.normalize("NFC", text)))


def _together(waiting: list[Message], alone: Callable[[Message], bool]) -> list[Message]:
    """The first messages that can share a turn: up to one that needs its own, or this one."""
    if waiting and alone(waiting[0]):
        return waiting[:1]
    end = next((index for index, message in enumerate(waiting) if alone(message)), len(waiting))
    return waiting[:end]


def announced(file: File) -> NewFile:
    """The same file, for another message."""
    kind: Any = file.kind
    return NewFile(file.id, file.name, file.size, kind, file.mime, file.info)
