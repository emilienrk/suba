"""The database, and the rules of the store: revisions, what a session missed, search and deletion."""

import os
import random
import sqlite3
import time
from contextlib import closing
from pathlib import Path

import pytest

from suba import db
from suba.events import Event
from suba.store import Message, Store


class Book:
    """A store with one agent, and everything that it published."""

    def __init__(self, path: Path) -> None:
        self.events: list[Event] = []
        self.store = Store(path / "data.db", self.events.append)
        self.store.add_agent("assistant", "Assistant", "claude")

    def ask(self, text: str, answer: str = "", conversation: str = "c", title: str = "") -> Message:
        """A whole exchange."""
        number = self.store.revision
        if self.store.conversation(conversation) is None:
            self.store.add_conversation(conversation, "assistant", title or text)
        self.store.receive(f"q{number}", conversation, text)
        taken = self.store.take(conversation, f"a{number}", "claude", None)
        assert taken is not None
        self.store.finish(taken.answer, "done", answer)
        return taken.answer


@pytest.fixture
def book(tmp_path: Path) -> Book:
    return Book(tmp_path)


def test_the_file_is_private_and_opens_again(tmp_path: Path) -> None:
    Book(tmp_path).store.close()
    file = tmp_path / "data.db"
    assert file.stat().st_mode & 0o777 == 0o600
    store = Store(file, print)
    agent = store.default_agent()
    assert agent is not None and agent.name == "Assistant" and len(store.setting("epoch")) == 16
    assert store._db.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
    assert (tmp_path / "data.db-wal").stat().st_mode & 0o777 == 0o600


def test_migrations(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    db.connect(file).close()
    good = "ALTER TABLE agents ADD COLUMN colour TEXT;"
    monkeypatch.setattr(db, "MIGRATIONS", (*db.MIGRATIONS, good, "CREATE TABLE extra (x); SELECT broken;"))
    with pytest.raises(sqlite3.OperationalError):
        db.connect(file)
    known = len(db.MIGRATIONS) - 2
    monkeypatch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:-1])
    database = db.connect(file)  # the broken one left nothing, and the good one before it stays
    assert database.execute("PRAGMA user_version").fetchone()[0] == known + 1
    assert "colour" in [row["name"] for row in database.execute("PRAGMA table_info(agents)")]
    assert not database.execute("SELECT 1 FROM sqlite_master WHERE name = 'extra'").fetchall()
    database.close()
    monkeypatch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:-1])
    with pytest.raises(db.DatabaseError, match=f"only knows {known}"):
        db.connect(file)


def test_a_copy_is_made_before_a_migration(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    copy = db.copy_of(file)
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:-1])
        with closing(db.connect(file)) as database:
            database.execute("INSERT INTO tasks (id, rev, name, schedule) VALUES ('t', 1, 'Stage', '@daily')")
    assert not copy.exists()  # a new database has nothing to lose
    store = Store(file, print)
    assert copy.stat().st_mode & 0o777 == 0o600 and [task.name for task in store.tasks()] == ["Stage"]
    made = copy.read_bytes()
    db.connect(file).close()
    assert copy.read_bytes() == made  # only when it changes
    # The former version opens it as if nothing had happened.
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:-1])
        with pytest.raises(db.DatabaseError):
            db.connect(file)
        back = tmp_path / "back.db"
        back.write_bytes(made)
        with closing(db.connect(back)) as database:
            assert database.execute("SELECT name FROM tasks").fetchone()[0] == "Stage"
    store.drop_old_copy()
    assert copy.exists()
    os.utime(copy, (1, 1))
    store.drop_old_copy()
    assert not copy.exists()


def test_a_migration_goes_on_without_a_copy(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:-1])
        db.connect(file).close()
    db.copy_of(file).mkdir()  # nothing can take its place
    with closing(db.connect(file)) as database:
        assert database.execute("PRAGMA user_version").fetchone()[0] == len(db.MIGRATIONS)
    assert not list(tmp_path.glob("*.part"))


def test_a_database_of_the_first_versions_loses_nothing(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:2])
        database = db.connect(file)
    rows = {
        "agents": {"id": "coach", "rev": 1, "position": 1, "name": "Coach", "backend": "codex", "mcp_servers": '["mail"]'},
        "conversations": {"id": "c", "rev": 2, "agent_id": "coach", "title": "Bills", "created_at": 1.0, "active_at": 2.0},
        "sessions": {"id": 1, "conversation_id": "c", "agent_id": "coach", "backend": "codex", "cli_id": "s",
                     "context": '{"model": "", "tokens": 5, "limit": 10, "estimated": false}'},
        "messages": {"id": "m", "rev": 3, "conversation_id": "c", "position": 1, "role": "user", "status": "done",
                     "text": "look at this", "created_at": 1.0, "finished": 3},
        "files": {"id": "f", "message_id": "m", "n": 0, "kind": "document", "name": "bill.pdf", "mime": "application/pdf",
                  "size": 3, "info": '{"pages": 2}', "created_at": 1.0},
        "devices": {"id": "d", "rev": 4, "name": "iPhone", "public_key": b"key", "created_at": 1.0, "seen_at": 1.0,
                    "push": '{"token": "abc"}'}}
    for table, row in rows.items():
        database.execute(f"INSERT INTO {table} ({', '.join(row)}) VALUES ({', '.join('?' * len(row))})", tuple(row.values()))
    database.close()
    store = Store(file, print)
    for table, row in rows.items():
        kept = dict(store._db.execute(f"SELECT * FROM {table}").fetchone())
        assert {**row, "rev": 0}.items() <= {**kept, "rev": 0}.items()  # a migration may give a new revision
    found = store.find_files("", "", None, 10)
    assert [(one["id"], one["folder"], one["info"]) for one in found] == [("f", None, {"pages": 2})]
    assert store.search("look") and store.everything()["conversations"][0]["context"] == {
        "tokens": 5, "limit": 10, "estimated": False}
    assert store.widgets(0) == [] and store.devices()[0].push == {"token": "abc"}


def test_the_conversations_of_the_tasks_find_them_again(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:4])
        database = db.connect(file)
    database.execute("INSERT INTO agents (id, rev, position, name, backend) VALUES ('a', 1, 1, 'A', 'claude')")
    for name, origin in (("news", "task"), ("orphan", "task"), ("main", "app"), ("hook", "webhook:hook")):
        database.execute("INSERT INTO conversations (id, rev, agent_id, title, origin, created_at, active_at) "
                         "VALUES (?, 2, 'a', ?, ?, 1.0, 1.0)", (name, name, origin))
    for name, schedule, conversation in (("t1", "2099-01-01 10:00", "news"), ("t2", "0 8 * * *", "news"),
                                         ("t3", "2099-01-01 10:00", "main"), ("t4", "@daily", None)):
        database.execute("INSERT INTO tasks (id, rev, conversation_id, name, schedule, last) VALUES (?, 3, ?, ?, ?, ?)",
                         (name, conversation, name, schedule, '{"result": "succeeded", "message": "m"}'))
    database.execute("UPDATE clock SET rev = 7")
    database.close()
    store = Store(file, print)
    moved = store.changes(7)  # what an app that was up to date is sent
    assert moved is not None and moved.id == 14
    assert {row["id"]: row["task"] for row in moved.data["conversations"]} == {"news": "t2", "orphan": None}
    assert {row["id"]: (row["conversation"], row["runs"], row["last"]["message"]) for row in moved.data["tasks"]} == {
        "t1": ("news", "apart", "m"), "t2": ("news", "apart", "m"), "t3": ("main", "apart", "m"), "t4": (None, "apart", "m")}
    assert store.conversation("main").task_id is None and len(store.everything()["conversations"]) == 4  # type: ignore[union-attr]


def test_the_tasks_that_followed_on_still_do(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:5])
        database = db.connect(file)
    for name, follows in (("a", 0), ("b", 1)):
        database.execute("INSERT INTO tasks (id, rev, name, schedule, follows) VALUES (?, 1, ?, '@daily', ?)",
                         (name, name, follows))
    after = database.execute("SELECT rev FROM clock").fetchone()[0]
    database.close()
    moved = Store(file, print).changes(after)
    assert moved is not None and {row["id"]: row["runs"] for row in moved.data["tasks"]} == {"a": "apart", "b": "following"}


def test_the_single_runs_that_were_cut_are_over(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:10])
        database = db.connect(file)
    for name, schedule, next_run, last in (
            ("cut", "2025-01-01 10:00", None, '{"result": "interrupted"}'), ("paused", "2099-01-01 10:00", None, "{}"),
            ("later", "2099-01-01 10:00", 4e9, "{}"), ("daily", "@daily", None, '{"result": "succeeded"}')):
        database.execute("INSERT INTO tasks (id, rev, name, schedule, next_run, last) VALUES (?, 1, ?, ?, ?, ?)",
                         (name, name, schedule, next_run, last))
    after = database.execute("SELECT rev FROM clock").fetchone()[0]
    database.close()
    moved = Store(file, print).changes(after)
    assert moved is not None and {row["id"]: (row["over"], row["own"], row["text"]) for row in moved.data["tasks"]} == {
        "cut": (True, False, ""), **dict.fromkeys(("paused", "later", "daily"), (False, False, ""))}


def test_the_access_to_the_memory_becomes_two_rights(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:6])
        database = db.connect(file)
    for position, memory in enumerate((0, 1)):
        database.execute("INSERT INTO agents (id, rev, position, name, backend, memory) VALUES (?, 1, ?, 'A', 'claude', ?)",
                         (str(memory), position, memory))
    after = database.execute("SELECT rev FROM clock").fetchone()[0]
    database.close()
    moved = Store(file, print).changes(after)
    assert moved is not None and {
        row["id"]: (row["memory"], row["memory_write"], row["own_memory"]) for row in moved.data["agents"]} == {
        "0": (False, False, False), "1": (True, True, False)}


def test_an_old_sqlite_is_refused(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(sqlite3, "sqlite_version_info", (3, 41, 2))
    with pytest.raises(db.DatabaseError, match=r"needs version 3\.42"):
        db.connect(tmp_path / "data.db")
    assert not (tmp_path / "data.db").exists()


def test_a_transaction_takes_one_revision_and_is_published_once(book: Book) -> None:
    book.events.clear()
    before = book.store.revision
    with book.store.write():
        book.store.add_conversation("c", "assistant", "Title")
        book.store.receive("m1", "c", "one")
        book.store.receive("m2", "c", "two")
        assert not book.events
    event, = book.events
    assert event.id == book.store.revision == before + 1
    assert [(message["id"], message["position"], message["rev"]) for message in event.data["messages"]] == [
        ("m1", 1, event.id), ("m2", 2, event.id)]
    assert event.data["conversations"][0]["rev"] == event.id


def test_a_failed_transaction_leaves_nothing(book: Book) -> None:
    book.events.clear()
    before = book.store.revision
    with pytest.raises(sqlite3.IntegrityError), book.store.write():
        book.store.add_conversation("c", "assistant", "Title")
        book.store.add_conversation("other", "nobody", "Title")
    assert book.store.revision == before and book.store.conversation("c") is None and not book.events
    book.ask("hello")
    assert "deleted" not in book.events[-1].data


def test_changes_after_a_revision(book: Book) -> None:
    book.ask("one", conversation="a")
    after = book.store.revision
    assert book.store.changes(after) is None
    book.ask("two", conversation="b")
    book.store.delete_conversation("a")
    event = book.store.changes(after)
    assert event is not None and event.id == book.store.revision
    assert [row["id"] for row in event.data["conversations"]] == ["b"] and len(event.data["messages"]) == 2
    assert event.data["deleted"] == [{"kind": "conversation", "id": "a"}] and "agents" not in event.data


def test_search(book: Book) -> None:
    book.ask("La sauvegarde du disque a échoué", "Le disque est plein", conversation="old", title="Serveur")
    book.ask("Rien à voir", "Une réponse", conversation="new", title="Disques à vendre")
    book.ask("Le disque du salon", conversation="new")

    def search(text: str) -> list[tuple[str, str]]:
        return [(found.conversation_id, found.extract) for found in book.store.search(text)]

    assert search("sauv disq") == search("SAUVEGARDÉ") == search("e\u0301choue\u0301 sauv") == [
        ("old", "La sauvegarde du disque a échoué")]
    assert search("disq") == [("new", ""), ("new", "Le disque du salon"), ("old", "Le disque est plein"),
                              ("old", "La sauvegarde du disque a échoué")]
    assert len(book.store.search("disq", limit=2)) == 2
    assert {found.conversation_id for found in book.store.search("disq", without="new")} == {"old"}
    for nothing in ("", " - ", '"', "NEAR(", "absent", 'disq" OR "salon absent'):
        assert search(nothing) == []
    book.store._db.execute("UPDATE conversations SET locked = 1 WHERE id = 'old'")
    assert search("sauvegarde") == [("old", "")]


def test_nothing_is_left_of_a_deleted_conversation(book: Book, tmp_path: Path) -> None:
    book.ask("the zanzibar question", "the zanzibar answer", title="zanzibar")
    book.ask("something else", conversation="kept")
    answer = book.store.last_answer("c")
    assert answer is not None
    book.store.add_step(answer.id, 1, "shell", "ls zanzibar", "")
    book.store.open_session("c", "assistant", "claude", "cli-1")
    assert any(b"zanzibar" in file.read_bytes() for file in tmp_path.iterdir())
    book.store.delete_conversation("c")
    assert not any(b"zanzibar" in file.read_bytes() for file in tmp_path.iterdir())
    assert book.store.search("zanzibar") == [] and len(book.store.search("something")) == 2
    for table in ("steps", "sessions"):
        assert not book.store._db.execute(f"SELECT 1 FROM {table}").fetchall()
    row, = book.store._db.execute("SELECT * FROM expired_sessions").fetchall()
    assert tuple(row) == ("claude", "cli-1", str(tmp_path / "agents" / "assistant"))


def test_inactive_conversations_are_archived(book: Book) -> None:
    for name in ("old", "pinned", "recent"):
        book.ask("hello", conversation=name)
    long_ago = time.time() - 31 * 86400
    book.store._db.execute("UPDATE conversations SET active_at = ? WHERE id != 'recent'", (long_ago,))
    book.store._db.execute("UPDATE conversations SET pinned = 1 WHERE id = 'pinned'")

    def archived() -> list[str]:
        return [row["id"] for row in book.store._db.execute("SELECT id FROM conversations WHERE archived")]

    book.store._db.execute("INSERT INTO settings VALUES ('archive_after_days', 'null')")
    book.store.archive_inactive()
    assert archived() == []
    book.store._db.execute("DELETE FROM settings WHERE key = 'archive_after_days'")
    book.store.archive_inactive()
    assert archived() == ["old"] and book.events[-1].data["conversations"][0]["archived"] is True
    book.ask("back", conversation="old")
    assert archived() == []


@pytest.mark.parametrize("seed", range(20))
def test_a_session_is_given_everything_once(book: Book, seed: int) -> None:
    """Random conversations, with several CLIs, failures, stops, lost sessions, tasks that end late and messages that join."""
    store, dice = book.store, random.Random(seed)
    store.add_conversation("c", "assistant", "Title")
    known: dict[str, set[str]] = {}  # CLI -> what its present session was told, or said itself
    tasks: list[Message] = []
    names = iter(f"id{number}" for number in range(100_000))

    def tell(backend: str, messages: list[Message]) -> None:
        for message in messages:
            assert message.id not in known[backend], "given twice"
            known[backend].add(message.id)

    for _ in range(80):
        for _ in range(dice.randint(0, 2)):
            store.receive(next(names), "c", "text")
        if dice.random() < 0.3:
            tasks.append(store.begin(next(names), "c", "task", "claude", None))
        if tasks and dice.random() < 0.3:
            store.finish(tasks.pop(dice.randrange(len(tasks))), "done", "result")
        if dice.random() < 0.1:
            store.drop_queue("c")
        last = store.last_answer("c")
        if last and last.status == "failed" and dice.random() < 0.5:
            store.queue_again(last, None)
            for told in known.values():  # its messages are asked again, and it will have another answer
                told -= {last.id, *(message.id for message in store.turn_messages(last.id))}
        backend = dice.choice(["claude", "codex", "agy"])
        taken = store.take("c", next(names), backend, None)
        if taken is None:
            continue
        answer = taken.answer
        if dice.random() < 0.1 and (lost := store.session("c", "assistant", backend)):
            store.lose_session(lost)
            del known[backend]
        session = store.session("c", "assistant", backend)
        assert (session is not None) is (backend in known)
        given, prompt = store.revision, [*store.missed(answer, session), *store.turn_messages(answer.id)]
        if tasks and dice.random() < 0.3:  # it ends once the prompt is written
            store.finish(tasks.pop(), "done", "result")
        store.open_session("c", "assistant", backend, f"cli-{backend}")
        known.setdefault(backend, set())
        session = store.session("c", "assistant", backend)
        assert session is not None
        if dice.random() < 0.2:  # out of quota: the session was told nothing
            store.finish(answer, "failed", "")
            continue
        early = dice.random() < 0.5
        if early:
            store.given(answer.id, session.id, given, {})
        tell(backend, prompt)
        store.receive(next(names), "c", "joins")
        joined = store.join(answer, store.queued("c"))
        fate, unread = dice.choice(["put back", "read", "unread"]), [message.id for message in joined]
        if fate == "put back":
            store.put_back(joined)
        elif fate == "read":
            tell(backend, joined)
        if not early:
            store.given(answer.id, session.id, given, {}, unread)
        if fate == "read":
            store.heard(session.id, unread)
        known[backend].add(answer.id)
        store.finish(answer, dice.choice(["done", "stopped", "failed", "interrupted"]), "text")

    for backend, told in known.items():
        session = store.session("c", "assistant", backend)
        nobody = store.begin(next(names), "c", "chat", backend, None)
        missed = {message.id for message in store.missed(nobody, session)}
        finished = {message.id for message in store.messages("c") if message.finished is not None}
        assert not missed & told and missed | told == finished
