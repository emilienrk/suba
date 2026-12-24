"""Continuing in a new conversation: a copy of the first one, up to an answer, with a life of its own."""

import asyncio
import itertools
import random
import sqlite3
import time
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from suba import asking, comeback, db
from suba.config import BACKENDS
from suba.context import whole
from suba.rewind import Rewind, TurnAfter
from suba.store import Message, Store

from .client import Client
from .conftest import Harness
from .test_api import refused
from .test_blocks import block, tool
from .test_files import put

AGENTS = pytest.mark.parametrize("agent", BACKENDS)


async def branch(client: Client, answer: str, conversation: str = "new") -> list[dict[str, Any]]:
    made = await client.call("POST", f"/messages/{answer}/branch", {"conversation": conversation})
    messages: list[dict[str, Any]] = made["messages"]
    return messages


async def send_file(suba: Harness, client: Client, text: str, name: str, kind: str = "document",
                    info: dict[str, Any] | None = None) -> str:
    """Returns the id of the file."""
    identifier = name.replace(".", "-")
    message = await client.say(text, "main", files=[{"id": identifier, "name": name, "size": 3, "kind": kind,
                                                     "mime": "x/y", "info": info or {}}])
    assert await put(client, message["uploads"][0], name[:3].encode()) == 200
    await suba.ends()
    return identifier


def same(message: dict[str, Any]) -> dict[str, Any]:
    """What a copy has in common with its original."""
    return {name: value for name, value in message.items()
            if name not in ("id", "rev", "conversation", "kind", "turn", "files", "blocks", "source")} | {
        "files": [{**file, "id": ""} for file in message["files"]],
        "blocks": [{**one, "id": ""} for one in message["blocks"]]}


# ── 1. true copies ──


@pytest.mark.parametrize("gone", ["main", "new"])
async def test_each_one_lives_without_the_other(suba: Harness, gone: str) -> None:
    await suba.start()
    client = await suba.client()
    photo = await send_file(suba, client, "look", "cat.png", "image", {"width": 4})
    preview = b"\x89PNG small"
    await client.http.put(f"/files/{photo}/preview", content=preview)
    await send_file(suba, client, "", "note.m4a", "voice", {"seconds": 2, "transcript": "hello there"})
    await suba.exchange(f"WRITE {suba.home}/report.txt all is well\nSAY here\n")
    await suba.exchange(tool("show", type="checklist", title="Shopping", items=["Milk"]))
    await suba.exchange("SAY after")
    old = suba.app.messages()
    made = await branch(client, old[7]["id"])
    assert [same(message) for message in made] == [same(message) for message in old[:8]]
    assert {message["kind"] for message in made} == {"copy"} and [message["source"] for message in made] == [message["id"] for message in old[:8]]
    ids = [{message["id"] for message in messages} for messages in (made, old)]
    assert not ids[0] & ids[1] and [made[0]["turn"], made[2]["turn"]] == [made[1]["id"], made[3]["id"]]
    pairs = list(zip(old, made, strict=False))
    for one, other in pairs:
        steps = [(await client.call("GET", f"/messages/{message['id']}/steps"))["steps"] for message in (one, other)]
        assert steps[0] == steps[1] and bool(steps[0]) is (one["role"] == "agent")
    files = [(one["files"][0]["id"], other["files"][0]["id"]) for one, other in pairs if one["files"]]
    assert len(files) == 2
    for first, second in files:
        paths = [suba.store.path_of(suba.store.file(identifier)) for identifier in (first, second)]  # type: ignore[arg-type]
        assert paths[0] != paths[1] and paths[0].samefile(paths[1])
    kept = made if gone == "main" else old
    await client.call("POST", "/conversations/delete", {"ids": [gone]})
    left = (await client.call("GET", f"/conversations/{'new' if gone == 'main' else 'main'}/messages"))["messages"]
    assert [same(message) for message in left] == [same(message) for message in kept]
    for file, content in zip([file for message in left for file in message["files"]], (b"cat", b"not"), strict=True):
        assert (await client.http.get(f"/files/{file['id']}")).content == content
    assert (await client.http.get(f"/files/{left[0]['files'][0]['id']}/preview")).content == preview
    assert len(list(suba.paths.files.iterdir())) == 2


# ── 2. what the agent is told ──


@AGENTS
async def test_the_agent_is_told_everything_once(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    for text in ("SAY one", "SAY two"):
        await suba.exchange(text)
    # The first conversation goes on before the copy does: what it says there is not for the copy.
    await branch(client, suba.app.answers()[-1]["id"])
    await suba.exchange("SAY zanzibar")
    await branch(client, suba.app.answers()[0]["id"], "older")
    for conversation, known in (("new", ("one", "two")), ("older", ("one",))):
        await suba.exchange("SAY so", conversation=conversation)
        call = suba.calls()[-1]
        assert "zanzibar" not in call["prompt"] and "so" in call["prompt"]
        if agent == "claude":  # its session was cut there
            text = (suba.home / ".claude/projects/folder" / f"{call['session']}.jsonl").read_text()
            assert "zanzibar" not in text and "User:" not in call["prompt"]
            assert [f"SAY {word}" in text for word in ("one", "two")] == [word in known for word in ("one", "two")]
        else:
            assert call["session"] is None
            assert [call["prompt"].count(f"User: SAY {word}\n") for word in ("one", "two")] == [
                int(word in known) for word in ("one", "two")]
        await suba.exchange("SAY next", conversation=conversation)
        assert "User:" not in suba.calls()[-1]["prompt"] and suba.calls()[-1]["session"]


@pytest.mark.parametrize("agent", ["claude", "codex", "opencode"])
async def test_a_whole_copy_of_a_session_waits_for_nothing_new(suba: Harness, agent: str) -> None:
    """Without a cut, the session is copied at the first turn: not if the first conversation is at work, or was since."""
    suba.mode("claude", "no-cut")
    await suba.start(agent)
    await suba.exchange("SAY one")
    answer = suba.app.answers()[0]["id"]
    await suba.service.branch(answer, "at-once")
    session = suba.store.session("at-once", "assistant", agent)
    assert session is not None and session.fork
    suba.app.say("HOLD it\nSAY zanzibar")
    await suba.works(2)
    await suba.service.branch(answer, "meanwhile")
    for conversation in ("at-once", "meanwhile"):
        assert suba.store.session(conversation, "assistant", agent) is None
        await suba.exchange("SAY so", conversation=conversation)
        call = suba.calls()[-1]
        assert call["session"] is None and call["prompt"].count("User: SAY one") == 1 and "zanzibar" not in call["prompt"]
    suba.release("it")
    await suba.ends()


async def test_a_conversation_continued_by_an_older_version(suba: Harness) -> None:
    """It has one message, and the exchanges before it in words."""
    await suba.start("agy")
    await suba.exchange("SAY recent")
    suba.store._db.execute("UPDATE conversations SET seed = 'User: Pixel', parent = 'gone'")
    suba.store._db.execute("UPDATE messages SET kind = 'copy' WHERE role = 'agent'")
    suba.store._db.execute("DELETE FROM messages WHERE role = 'user'")
    suba.store._db.execute("DELETE FROM sessions")
    answer = suba.store.messages("main")[0].id
    await suba.service.branch(answer, "new")
    for conversation in ("main", "new"):
        assert suba.store.conversation(conversation).seed == "User: Pixel"  # type: ignore[union-attr]
        assert len(suba.store.messages(conversation)) == 1
        await suba.exchange("SAY so", conversation=conversation)
        prompt = suba.calls()[-1]["prompt"]
        assert prompt.count("Pixel") == 1 and prompt.count("agy: recent") == 1


# ── 3. going back in a copy, and copying it again ──


@AGENTS
async def test_going_back_in_a_copy(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    for text in ("SAY one", "SAY zanzibar", "SAY three"):
        await suba.exchange(text)
    made = await branch(client, suba.app.answers()[-1]["id"])
    await refused(client.call("DELETE", f"/messages/{made[2]['id']}?through={made[3]['id']}"), "conflict", 409)
    await client.call("DELETE", f"/messages/{made[2]['id']}?through={made[-1]['id']}")
    await suba.until(lambda: len(suba.app.messages("new")) == 2)
    await suba.exchange("SAY so", conversation="new")
    call = suba.calls()[-1]
    assert "zanzibar" not in call["prompt"] and "three" not in call["prompt"]
    if agent == "claude":
        text = (suba.home / ".claude/projects/folder" / f"{call['session']}.jsonl").read_text()
        assert "SAY one" in text and "zanzibar" not in text and "User:" not in call["prompt"]
    else:
        assert call["session"] is None and call["prompt"].count("User: SAY one") == 1
    # The first conversation still knows it.
    assert len(suba.app.messages()) == 6
    await suba.exchange("SAY so")
    assert suba.calls()[-1]["session"] and "User:" not in suba.calls()[-1]["prompt"]


@pytest.mark.parametrize("seed", range(12))
async def test_a_copy_knows_what_it_shows_and_nothing_else(tmp_path: Path, seed: int) -> None:
    """Random turns, late tasks, returns and copies of copies. A session is modelled by the originals of what it knows."""
    dice, names = random.Random(seed), (f"id{number}" for number in itertools.count())
    store = Store(tmp_path / "data.db", lambda event: None)
    store.add_agent("a", "A", "claude")
    store.add_conversation("c", "a", "Title")
    sessions: dict[str, list[str]] = {}
    tasks: list[Message] = []
    backend = "claude"

    class Cli:
        def __init__(self, name: str) -> None:
            self.name, self.can_fork = name, name != "agy"

        async def cut(self, cli_id: str, anchor: str, folder: Path) -> str | None:
            if self.name != "claude" or dice.random() < 0.3:
                return None
            copy, known = next(names), sessions[cli_id]
            sessions[copy] = known[:known.index(anchor) + 1]
            return copy

    def first(message: Message) -> str:
        return message.source or message.id

    engine: Any = SimpleNamespace(
        backends={name: Cli(name) for name in BACKENDS},
        choice=lambda conversation: SimpleNamespace(backend=Cli(backend)),
        attachments=SimpleNamespace(remove=lambda files: None),
        agents=SimpleNamespace(folder=lambda agent: tmp_path, forget=lambda conversation: None))
    eraser: Any = SimpleNamespace(held=set(), wake=lambda: None)
    rewind = Rewind(store, engine, eraser)
    returns = copies = forks = 0

    for _ in range(200):
        backend = dice.choice(["claude", "claude", "codex", "agy"])
        conversation = dice.choice([row["id"] for row in store.everything()["conversations"]])
        messages = store.messages(conversation)
        finished = [message for message in messages if message.finished]
        if finished and dice.random() < 0.2 and len(finished) == len(messages):
            try:
                await rewind.delete(dice.choice(messages), messages[-1])
                returns += 1
            except (TurnAfter, AssertionError):
                pass
        answers = [message for message in store.messages(conversation) if message.role == "agent" and message.finished]
        if answers and dice.random() < 0.25:
            answer, new = answers[-1] if dice.random() < 0.6 else dice.choice(answers), next(names)
            await rewind.branch(answer, new)
            copies += 1
            shown = [message for message in store.messages(conversation)
                     if message.finished and message.position <= answer.position]
            assert [first(message) for message in store.messages(new)] == [first(message) for message in shown]
            if dice.random() < 0.7:
                conversation = new
        if dice.random() < 0.2:
            tasks.append(store.begin(next(names), conversation, "task", "claude", None))
        if tasks and dice.random() < 0.5:
            task = tasks.pop(dice.randrange(len(tasks)))
            if store.message(task.id):
                store.finish(task, "done", "result")
        store.receive(next(names), conversation, "text")
        taken = store.take(conversation, next(names), backend, None)
        assert taken is not None
        session = store.session(conversation, "a", backend)
        if session is not None and not session.fork:
            store.drop_forks(session)
        prompt = [*store.missed(taken.answer, session), *store.turn_messages(taken.answer.id)]
        given = store.revision
        if session is None or session.fork:
            cli_id = next(names)
            forks += session is not None
            sessions[cli_id] = list(sessions[session.cli_id]) if session else []
            store.open_session(conversation, "a", backend, cli_id)
            session = store.session(conversation, "a", backend)
            assert session is not None
        known, told = sessions[session.cli_id], [first(message) for message in prompt]
        assert not set(told) & set(known) and len(told) == len(set(told)), "told twice"
        known += [*told, taken.answer.id]
        store.given(taken.answer.id, session.id, given, {})
        left = {first(message) for message in store.messages(conversation) if message.finished is not None}
        assert set(known) == left | {taken.answer.id}
        store.finish(taken.answer, "done", "text", anchor=taken.answer.id)
    assert returns > 5 and copies > 15 and forks + seed
    store.close()


# ── 4. one of each in the lists ──


async def test_a_copy_is_not_listed_twice(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    bill = await send_file(suba, client, "SAY the bill", "bill.pdf")
    await client.call("PATCH", "/files", {"ids": [bill], "folder": "Bills"})
    size = suba.engine.attachments.used()
    copy = (await branch(client, suba.app.answers()[0]["id"]))[-1]["id"]
    twice, = (message["files"][0]["id"] for message in await branch(client, copy, "newer") if message["files"])

    async def listed() -> tuple[list[str], list[tuple[str, int]], list[str]]:
        found = await client.call("GET", "/files")
        messages = (await client.call("GET", "/search?q=bill"))["found"]
        return ([file["conversation"] for file in found["files"]],
                [(one["name"], one["files"]) for one in found["folders"]],
                [one["conversation"] for one in messages if one["message"]])

    assert suba.engine.attachments.used() == size == 3
    assert await listed() == (["main"], [("Bills", 1)], ["main", "main"])
    # They change folder together.
    await client.call("PATCH", "/files", {"ids": [twice], "folder": "Paid"})
    assert await listed() == (["main"], [("Paid", 1)], ["main", "main"])
    # The other ones are not hidden behind one that cannot be read.
    suba.store.update_conversations(["main"], {"locked": 1})
    assert await listed() == (["new"], [("Paid", 1)], ["new", "new"])
    suba.store.update_conversations(["main"], {"locked": 0})
    assert not any(found.message_id for found in suba.store.search("bill", without="main"))
    for gone, next_one in (("main", "new"), ("new", "newer")):
        await client.call("POST", "/conversations/delete", {"ids": [gone]})
        assert await listed() == ([next_one], [("Paid", 1)], [next_one, next_one])
    assert suba.engine.attachments.used() == size
    # What an agent finds in the history follows the same rule: `without` its own conversation.
    await suba.exchange(tool("history", query="bill"), conversation="other")
    assert suba.app.answers("other")[-1]["text"].count("conversation newer") == 3  # and its title


# ── 5. blocks ──

FORM = tool("show", type="form", title="Order", fields=[{"id": "who", "label": "Name"}])


@pytest.mark.parametrize(("agent", "in_words"), [("claude", False), ("codex", False), ("agy", True)])
async def test_a_form_waits_in_both(suba: Harness, agent: str, in_words: bool) -> None:
    await suba.start(agent)
    client = await suba.client()
    await suba.exchange(FORM)
    old = await block(suba)
    form, = (await branch(client, suba.app.answers()[0]["id"]))[-1]["blocks"]
    assert form["open"] and form["id"] != old["id"] and {**form, "id": ""} == {**old, "id": ""}
    assert len(suba.calls()) == 1
    # Answered in the copy: only its own agent hears of it.
    await client.call("POST", f"/blocks/{form['id']}", {"values": {"who": "Alex"}})
    await suba.ends(conversation="new")
    call = suba.calls()[-1]
    assert len(suba.calls()) == 2 and "Order\n- Name: Alex" in call["prompt"]
    assert ("User: TOOL" in call["prompt"]) is in_words and bool(call["session"]) is not in_words
    assert (await block(suba))["open"] and (await block(suba))["state"] == {} and len(suba.app.messages()) == 2
    await suba.exchange("SAY next", conversation="new")
    assert "Alex" not in suba.calls()[-1]["prompt"]
    # Then in the first one: the copy does not move.
    copied = suba.app.messages("new")
    await client.call("POST", f"/blocks/{old['id']}", {"values": {"who": "Sam"}})
    await suba.ends()
    assert "Order\n- Name: Sam" in suba.calls()[-1]["prompt"] and "Alex" not in suba.calls()[-1]["prompt"]
    assert suba.app.messages("new") == copied and copied[1]["blocks"][0]["state"] == {"values": {"who": "Alex"}}
    await refused(client.call("POST", f"/blocks/{form['id']}", {"values": {"who": "x"}}), "conflict", 409)


async def test_what_the_iphone_was_asked(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(asking, "WAIT_S", 0.2)
    await suba.start(phone=1)
    client = await suba.client()
    for title in ("Done", "Waiting"):
        await suba.exchange(tool("iphone", action="add_reminder", title=title))
        if title == "Done":
            await client.call("POST", f"/blocks/{(await block(suba))['id']}", {"result": {"id": 3}})
            await suba.ends()
    notified: list[Any] = []
    monkeypatch.setattr(suba.engine, "notify", lambda *what: notified.append(what))
    count = len(suba.calls())
    made = await branch(client, suba.app.answers()[-1]["id"])
    done, waiting = (one for message in made for one in message["blocks"])
    assert (done["open"], done["state"]) == (False, {"result": {"id": 3}}) and waiting["open"] and not waiting["state"]
    await refused(client.call("POST", f"/blocks/{done['id']}", {"result": {}}), "conflict", 409)
    await asyncio.sleep(0.1)
    assert not notified and len(suba.calls()) == count and not suba.engine.workers
    await client.call("POST", f"/blocks/{waiting['id']}", {"refused": True})
    await suba.ends(conversation="new")
    assert "The user refused." in suba.calls()[-1]["prompt"] and (await block(suba))["open"]
    assert "Done" not in suba.calls()[-1]["prompt"]


@pytest.mark.parametrize("agent", ["claude", "codex", "agy"])
async def test_blocks_are_as_they_were_at_the_end_of_the_answer(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    await suba.exchange(tool("show", type="checklist", title="Shopping", items=["Milk", "Bread", "Eggs"]))
    items = await block(suba)
    suba.service.answer_block(items["id"], {"done": [0]})
    await suba.exchange(FORM)
    form, answers = await block(suba), [message["id"] for message in suba.app.answers()]
    suba.service.answer_block(items["id"], {"done": [0, 1]})
    suba.service.answer_block(form["id"], {"values": {"who": "Alex"}})
    await suba.ends()
    answers.append(suba.app.answers()[-1]["id"])
    suba.service.answer_block(items["id"], {"done": [2]})

    async def shown(conversation: str) -> list[Any]:
        messages = (await client.call("GET", f"/conversations/{conversation}/messages"))["messages"]
        return [(one["state"], one["open"]) for message in messages for one in message["blocks"]]

    filled = {"values": {"who": "Alex"}}
    after = [({"done": [0, 1]}, True), (filled, False)]
    states = [[({}, True)], [({"done": [0]}, True), ({}, True)], after]
    await branch(client, answers[2], "third")
    # From the first conversation, or from a copy of all of it: what a copy was is known too.
    for source in ("main", "third"):
        copied = [message["id"] for message in suba.app.answers(source)]
        for number, state in enumerate(states):
            name = f"{source}-{number}"
            await branch(client, copied[number], name)
            assert await shown(name) == state, name
            await suba.exchange("SAY so", conversation=name)
            call = suba.calls()[-1]
            assert "[x] Eggs" not in call["prompt"] and ("Alex" in call["prompt"]) is (number == 2 and call["session"] is None)
            if agent == "claude":
                text = (suba.home / ".claude/projects/folder" / f"{call['session']}.jsonl").read_text()
                assert ("Alex" in text) is (number == 2) and "[x] Eggs" not in text
                assert "Shopping" not in call["prompt"]
            await suba.exchange("SAY so", conversation=name)
            assert "Shopping" not in suba.calls()[-1]["prompt"] and "Alex" not in suba.calls()[-1]["prompt"]
    assert await shown("main") == [({"done": [2]}, True), (filled, False)]
    # The form that is empty again in a copy is filled in there.
    empty = suba.app.answers("main-1")[1]["blocks"][0]
    await client.call("POST", f"/blocks/{empty['id']}", {"values": {"who": "Sam"}})
    await suba.ends(conversation="main-1")
    assert suba.calls()[-1]["prompt"].count("- Name: Sam") == 1 and "Alex" not in suba.calls()[-1]["prompt"]
    assert await shown("main") == [({"done": [2]}, True), (filled, False)]


async def test_what_the_agent_did_not_know_yet_is_told_once(suba: Harness) -> None:
    """A box checked while the answer was being written: the copy shows it, and its agent hears of it."""
    await suba.start()
    await suba.exchange(tool("show", type="checklist", title="Shopping", items=["Milk"]))
    suba.app.say("HOLD it")
    await suba.works(2)
    suba.service.answer_block((await block(suba))["id"], {"done": [0]})
    suba.release("it")
    await suba.ends()
    await suba.service.branch(suba.app.answers()[-1]["id"], "new")
    for conversation in ("new", "main"):
        for expected in (1, 0):
            await suba.exchange("SAY so", conversation=conversation)
            assert suba.calls()[-1]["prompt"].count("[x] Milk") == expected


async def test_an_album_shows_its_own_pictures(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    (suba.home / "a.png").write_bytes(b"a")
    await suba.exchange(tool("show", type="album", files=[str(suba.home / "a.png")]))
    answer = (await branch(client, suba.app.answers()[0]["id"]))[-1]
    assert answer["blocks"][0]["data"]["files"] == [answer["files"][0]["id"]] != suba.app.answers()[0]["blocks"][0]["data"]["files"]


# ── 6. nothing begins ──


async def test_a_copy_starts_nothing(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(comeback, "_CHECK_S", 0.02)
    await suba.start()
    client = await suba.client()
    suba.app.say("HOLD it")
    await suba.works()
    await suba.service.stop("main")
    await suba.ends("stopped")
    await suba.exchange("SAY a long sentence of the user " * 40)
    suba.mode("claude", "quota")
    suba.app.say("again")
    failed = await suba.ends("failed")
    suba.store._db.execute("UPDATE messages SET retry_at = ? WHERE id = ?", (time.time() + 1000, failed["id"]))
    notified: list[Any] = []
    monkeypatch.setattr(suba.engine, "notify", lambda *what: notified.append(what))
    count, badge = len(suba.calls()), suba.store.unread()
    settings = suba.store._db.execute("SELECT * FROM settings").fetchall()
    made = await branch(client, failed["id"])
    assert [message["status"] for message in made if message["role"] == "agent"] == ["stopped", "done", "failed"]
    assert made[-1]["failure"] == "quota" and made[-1]["retry_at"] is None
    await asyncio.sleep(0.2)
    assert not notified and len(suba.calls()) == count and suba.store.unread() == badge
    assert [tuple(row) for row in suba.store._db.execute("SELECT * FROM settings")] == [tuple(row) for row in settings]
    conversation = next(one for one in (await client.call("GET", "/bootstrap"))["conversations"] if one["id"] == "new")
    assert conversation["unread"] == 0 and conversation["read_through"] == made[-1]["position"]
    # Nothing of it is for the review of the memory.
    assert suba.store.own_words("main") and suba.store.own_words("new") == {}
    assert "new" not in dict(suba.store.quiet_conversations(0, 2**62))
    await refused(client.call("POST", f"/messages/{made[-1]['id']}/retry", {}), "conflict", 409)
    await refused(client.call("POST", f"/messages/{made[1]['id']}/resume"), "conflict", 409)
    assert suba.store.message(failed["id"]).retry_at  # type: ignore[union-attr]


# ── 7. once, whole or not at all ──


async def test_the_same_request_twice(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await send_file(suba, client, "look", "a.txt")
    answer = suba.app.answers()[0]["id"]
    both = await asyncio.gather(branch(client, answer), branch(client, answer))
    assert both[0] == both[1] == await branch(client, answer) and len(suba.store.messages("new")) == 2
    assert len(list(suba.paths.files.iterdir())) == 2
    await suba.exchange("SAY so", conversation="new")
    assert len(await branch(client, answer)) == 4


@pytest.mark.parametrize("problem", ["file", "database"])
async def test_a_copy_that_fails_leaves_nothing(suba: Harness, monkeypatch: pytest.MonkeyPatch, problem: str) -> None:
    await suba.start()
    client = await suba.client()
    for name in ("a.txt", "b.txt"):
        await send_file(suba, client, "look", name)
    answer, revision = suba.app.answers()[-1]["id"], suba.store.revision
    if problem == "file":
        (suba.paths.files / "b-txt" / "b.txt").unlink()
        await refused(client.call("POST", f"/messages/{answer}/branch", {"conversation": "new"}), "conflict", 409)
    else:
        def broken(*what: Any) -> None:
            raise sqlite3.OperationalError("disk full")
        monkeypatch.setattr(suba.store, "memory_start", lambda *what: 0)
        add = suba.store._add_rows
        monkeypatch.setattr(suba.store, "_add_rows", lambda table, rows: (broken if table == "files" else add)(table, rows))
        with pytest.raises(sqlite3.OperationalError):
            await suba.service.branch(answer, "new")
    assert suba.store.conversation("new") is None and suba.store.revision == revision
    assert suba.store._db.execute("SELECT count(*) FROM messages").fetchone()[0] == 4
    assert sorted(folder.name for folder in suba.paths.files.iterdir()) == ["a-txt", "b-txt"]


# ── 8. a long conversation ──


async def test_a_thousand_messages(suba: Harness) -> None:
    await suba.start("agy")
    client = await suba.client()
    after = suba.store.revision
    with suba.store.write():
        suba.store.add_conversation("main", "assistant", "Long")
    for number in range(500):
        suba.store.receive(f"q{number}", "main", f"SAY {number} " + "word " * 40)
        taken = suba.store.take("main", f"a{number}", "agy", None)
        assert taken is not None
        for step in range(5):
            suba.store.add_step(f"a{number}", step, "shell", "ls", "ls -l " * 80, ok=True, ended=True)
        if number % 5 == 0:
            (suba.home / "a.txt").write_text(str(number))
            suba.store.add_files(f"a{number}", [await suba.engine.attachments.take(suba.home / "a.txt")])
        suba.store.finish(taken.answer, "done", f"{number} " + "answer " * 300, actions=5)
    known = suba.store.revision
    started = time.perf_counter()
    response = await client.http.post("/messages/a499/branch", json={"conversation": "new"})
    seconds = time.perf_counter() - started
    print(f"\n1,000 messages: {seconds * 1000:.0f} ms, {len(response.content)} bytes")
    assert seconds < 3 and len(suba.store.messages("new")) == 1000
    last = response.json()["messages"]
    assert len(last) == 40 and [message["position"] for message in last] == list(range(961, 1001))

    # An app takes the messages of a conversation that it did not know for its end: they must have no hole.
    def catch_up(revision: int) -> list[int]:
        change = suba.store.changes(revision)
        assert change is not None
        return sorted(message["position"] for message in change.data["messages"] if message["conversation"] == "new")

    await suba.until(lambda: suba.app.messages("new"))
    assert suba.app.messages("new") == last and catch_up(known) == list(range(961, 1001))
    pages, before = last, 961
    while found := (await client.call("GET", f"/conversations/new/messages?before={before}"))["messages"]:
        pages, before = [*found, *pages], found[0]["position"]
    assert [message["position"] for message in pages] == list(range(1, 1001))
    # One that was not sent changes: only those who can have it hear of it.
    old, made = suba.store.message(pages[4]["id"]), suba.store.revision
    assert old is not None and pages[4]["rev"] == 0
    suba.store.add_block(old.id, "chart", {"unit": "", "series": [], "x": []})
    assert catch_up(known) == list(range(961, 1001)) and catch_up(made) == [5]
    assert after < known


# ── 9. like the first one ──


async def test_it_has_the_choices_of_the_first_one(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await suba.exchange("hello")
    choices = {"title": "Mine", "backend": "codex", "model": "gpt-5", "effort": "high", "locked": True}
    await client.call("PATCH", "/conversations", {"ids": ["main"], **choices})
    await branch(client, suba.app.answers()[0]["id"])
    copy = next(one for one in (await client.call("GET", "/bootstrap"))["conversations"] if one["id"] == "new")
    assert {name: copy[name] for name in choices} == choices
    assert (copy["agent"], copy["parent"], copy["origin"]) == ("assistant", suba.app.answers()[0]["id"], "app")
    assert suba.store.conversation("new").titled == 0  # type: ignore[union-attr]
    assert whole(suba.store, "new") == whole(suba.store, "main")


def test_a_database_from_before_the_copies(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:7])
        database = db.connect(file)
    database.execute("INSERT INTO agents (id, rev, position, name, backend) VALUES ('a', 1, 1, 'A', 'claude')")
    database.execute("INSERT INTO conversations (id, rev, agent_id, seed, created_at, active_at) VALUES ('c', 1, 'a', 'User: x', 1, 1)")
    database.execute("INSERT INTO messages (id, rev, conversation_id, position, role, kind, status, text, created_at, finished) "
                     "VALUES ('m', 1, 'c', 1, 'agent', 'copy', 'done', 'hello', 1, 1)")
    database.execute("INSERT INTO files (id, message_id, n, kind, name, mime, size, created_at) VALUES ('f', 'm', 0, 'image', 'x', 'y', 1, 1)")
    database.execute("INSERT INTO blocks (id, message_id, n, type, data, state, open) VALUES "
                     "('b', 'm', 0, 'buttons', '{\"options\": [\"A\"]}', '{\"option\": 0}', 0)")
    database.close()
    store = Store(file, print)
    message, conversation = store.message("m"), store.conversation("c")
    assert message is not None and message.source is None and message.rev == 1
    assert conversation is not None and conversation.seed == "User: x"
    assert [found["id"] for found in store.find_files("", "", None, 9)] == ["f"]
    assert [found.message_id for found in store.search("hello")] == ["m"]
    assert store.view(message)["source"] is None  # type: ignore[arg-type]
    # Nobody knows when its button was chosen: it is copied as it is.
    store.clone(conversation, [message], "new", conversation.seed, {"f": "g"})
    copied = store.blocks(store.messages("new")[0].id)[0]
    assert (copied.state, copied.open) == ({"option": 0}, 0)
    store.close()
