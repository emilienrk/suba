"""Going back to a message, continuing elsewhere, commands, and the sessions that the CLIs keep."""

import itertools
import json
import random
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from suba.config import BACKENDS
from suba.engine import Brief
from suba.rewind import Rewind, TurnAfter
from suba.service import Refused
from suba.store import Message, Store

from .conftest import Harness
from .test_api import refused

AGENTS = pytest.mark.parametrize("agent", BACKENDS)


def anywhere(suba: Harness, word: str) -> list[Path]:
    """The files that hold a word, here and in the four CLIs' own folders."""
    suba.store.checkpoint()
    return [file for root in (suba.paths.home, suba.home) for file in root.rglob("*")
            if file.is_file() and not file.is_symlink() and word.encode() in file.read_bytes()]


@AGENTS
async def test_going_back_leaves_nothing_of_what_followed(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    await suba.exchange("my cat is called Pixel")
    await suba.exchange("SAY the word is zanzibar")
    await suba.exchange("and then?")
    assert anywhere(suba, "zanzibar")
    first, last = suba.app.messages()[2]["id"], suba.app.messages()[-1]["id"]
    await client.call("DELETE", f"/messages/{first}?through={last}")
    await suba.until(lambda: len(suba.app.messages()) == 2)
    await suba.until(lambda: not suba.store.expired())
    assert anywhere(suba, "zanzibar") == []
    await suba.exchange("what is its name?")
    call = suba.calls()[-1]
    assert "zanzibar" not in call["prompt"]
    if agent == "claude":  # its session was cut there: it still knows what it read
        assert call["session"] and "Pixel" not in call["prompt"]
        kept = (suba.home / ".claude/projects/folder" / f"{call['session']}.jsonl").read_text()
        assert "Pixel" in kept and "what is its name?" in kept
    else:
        assert call["session"] is None and "User: my cat is called Pixel" in call["prompt"]


async def test_when_claude_cannot_cut_its_session(suba: Harness) -> None:
    await suba.start()
    for text in ("my cat is called Pixel", "zanzibar"):
        await suba.exchange(text)
    suba.mode("claude", "no-cut")
    messages = [message["id"] for message in suba.app.messages()]
    await suba.service.go_back(messages[2], messages[3])
    await suba.until(lambda: not suba.store.expired())
    assert anywhere(suba, "zanzibar") == []
    await suba.exchange("what is its name?")
    assert suba.calls()[-1]["session"] is None and "Pixel" in suba.calls()[-1]["prompt"]


async def test_a_question_goes_with_its_answer(suba: Harness) -> None:
    await suba.start()
    for text in ("one", "two", "three"):
        await suba.exchange(text)
    ids = [message["id"] for message in suba.app.messages()]
    await suba.service.go_back(ids[3], ids[4])  # the answer to "two", and the question "three"
    await suba.until(lambda: len(suba.app.messages()) == 2)
    assert suba.app.texts() == ["one", "ECHO one"]


async def test_going_back_stops_the_turn(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("one")
    suba.app.say("HOLD it")
    await suba.works(2)
    question, answer = (message["id"] for message in suba.app.messages()[2:])
    await suba.service.go_back(question, answer)
    await suba.until(lambda: len(suba.app.messages()) == 2 and not suba.engine.workers)


async def test_what_came_after_the_screen(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    for text in ("one", "two", "three"):
        await suba.exchange(text)
    ids = [message["id"] for message in suba.app.messages()]
    await refused(client.call("DELETE", f"/messages/{ids[2]}?through={ids[3]}"), "conflict", 409)
    await refused(client.call("DELETE", f"/messages/{ids[3]}?through={ids[2]}"), "invalid", 400)
    # The result of a task stays: the user has not seen it yet.
    agent = suba.store.default_agent()
    assert agent is not None
    await suba.engine.background(agent, "task", lambda: Brief("main", "SAY the news"))
    await client.call("DELETE", f"/messages/{ids[4]}?through={ids[5]}")
    await suba.until(lambda: len(suba.app.messages()) == 5)
    assert suba.app.texts()[-1] == "the news"
    await suba.exchange("next")
    assert "the news" in suba.calls()[-1]["prompt"] and "three" not in suba.calls()[-1]["prompt"]


@pytest.mark.parametrize("seed", range(12))
async def test_what_is_left_is_known_and_nothing_else(tmp_path: Path, seed: int) -> None:
    """Random turns with several CLIs, late tasks, and returns. A session is modelled by what it was told."""
    dice, names = random.Random(seed), (f"id{number}" for number in itertools.count())
    store = Store(tmp_path / "data.db", lambda event: None)
    store.add_agent("a", "A", "claude")
    store.add_conversation("c", "a", "Title")
    sessions: dict[str, list[str]] = {}  # cli session -> ids of the messages, in the order they were told
    tasks: list[Message] = []

    class Cli:
        def __init__(self, name: str) -> None:
            self.name = name

        async def cut(self, cli_id: str, anchor: str, folder: Path) -> str | None:
            if self.name != "claude" or dice.random() < 0.1:
                return None
            copy, known = next(names), sessions[cli_id]
            sessions[copy] = known[:known.index(anchor) + 1]
            return copy

    async def stop(conversation: str, among: set[str]) -> None:
        raise AssertionError("nothing runs")

    engine: Any = SimpleNamespace(
        backends={name: Cli(name) for name in BACKENDS}, stop=stop, attachments=SimpleNamespace(remove=lambda files: None),
        agents=SimpleNamespace(folder=lambda agent: tmp_path, forget=lambda conversation: None))
    eraser: Any = SimpleNamespace(held=set(), wake=lambda: None)
    rewind = Rewind(store, engine, eraser)
    returns = 0

    for _ in range(150):
        messages = store.messages("c")
        if messages and dice.random() < 0.25:
            first = dice.choice(messages)
            through = messages[-1] if dice.random() < 0.8 else dice.choice(messages)
            if first.position <= through.position and all(message.finished for message in messages):
                try:
                    await rewind.delete(first, through)
                    returns += 1
                except TurnAfter:
                    pass
        if dice.random() < 0.3:
            tasks.append(store.begin(next(names), "c", "task", "claude", None))
        if tasks and dice.random() < 0.5:
            task = tasks.pop(dice.randrange(len(tasks)))
            if store.message(task.id):
                store.finish(task, "done", "result")
        for _ in range(dice.randint(1, 2)):
            store.receive(next(names), "c", "text")
        backend = dice.choice(["claude", "claude", "codex", "agy"])
        taken = store.take("c", next(names), backend, None)
        assert taken is not None
        session = store.session("c", "a", backend)
        prompt = [*store.missed(taken.answer, session), *store.turn_messages(taken.answer.id)]
        given = store.revision
        if session is None:
            store.open_session("c", "a", backend, next(names))
            session = store.session("c", "a", backend)
            assert session is not None
            sessions[session.cli_id] = []
        known = sessions[session.cli_id]
        assert not {message.id for message in prompt} & set(known), "told twice"
        known += [*(message.id for message in prompt), taken.answer.id]
        store.given(taken.answer.id, session.id, given, {})
        # What it knows is what is left in the conversation, and nothing that was deleted.
        left = {message.id for message in store.messages("c") if message.finished is not None}
        assert set(known) == left | {taken.answer.id}
        store.finish(taken.answer, "done", "text", anchor=taken.answer.id)
    assert returns > 10
    store.close()


# ── elsewhere ──


@pytest.mark.parametrize(("agent", "copied"), [("claude", True), ("opencode", True), ("codex", True), ("agy", False)])
async def test_a_new_conversation_from_the_last_answer(suba: Harness, agent: str, copied: bool) -> None:
    await suba.start(agent)
    client = await suba.client()
    await suba.exchange("my cat is called Pixel")
    answer = suba.app.answers()[-1]["id"]
    made = await client.call("POST", f"/messages/{answer}/branch", {"conversation": "new"})
    assert [message["kind"] for message in made["messages"]] == ["copy", "copy"]
    assert await client.call("POST", f"/messages/{answer}/branch", {"conversation": "new"}) == made
    assert await suba.exchange("and now?", conversation="new") == "ECHO and now?"
    call = suba.calls()[-1]
    assert ("User: my cat is called Pixel" in call["prompt"]) is not copied
    assert bool(call["session"]) is copied and call["prompt"].count("ECHO my cat") == (0 if copied else 1)
    own = suba.store.session("new", "assistant", agent)
    old = suba.store.session("main", "assistant", agent)
    assert own is not None and old is not None and own.cli_id != old.cli_id
    await suba.exchange("still there?")
    assert suba.calls()[-1]["session"] == old.cli_id and "and now" not in suba.calls()[-1]["prompt"]
    # Deleting the old one does not hurt the new one.
    await client.call("POST", "/conversations/delete", {"ids": ["main"]})
    await suba.exchange("again", conversation="new")
    assert suba.calls()[-1]["session"] == own.cli_id
    await refused(client.call("POST", f"/messages/{answer}/branch", {"conversation": "x"}), "not_found", 404)


async def test_a_new_conversation_from_an_older_answer(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("my cat is called Pixel")
    await suba.exchange("zanzibar")
    await suba.service.branch(suba.app.answers()[0]["id"], "claude-branch")
    await suba.exchange("so?", conversation="claude-branch")
    call = suba.calls()[-1]
    assert call["session"] and "Pixel" not in call["prompt"]
    text = (suba.home / ".claude/projects/folder" / f"{call['session']}.jsonl").read_text()
    assert "Pixel" in text and "zanzibar" not in text
    # opencode cannot cut: a copy would know too much.
    suba.store._db.execute("UPDATE agents SET backend = 'opencode'")
    for text in ("one", "second"):
        await suba.exchange(text, conversation="open")
    await suba.service.branch(suba.app.answers("open")[0]["id"], "open-branch")
    await suba.exchange("so?", conversation="open-branch")
    prompt = suba.calls()[-1]["prompt"]
    assert suba.calls()[-1]["session"] is None and "User: one\n\nopencode: ECHO one" in prompt and "second" not in prompt


async def test_a_side_conversation_while_the_first_one_works(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    answer = suba.app.answers()[0]["id"]
    suba.app.say("HOLD it")
    await suba.works(2)
    with pytest.raises(Refused, match="that is over"):
        await suba.service.branch(suba.app.answers()[1]["id"], "x")
    await suba.service.branch(answer, "side")
    assert await suba.exchange("quick question", conversation="side") == "ECHO quick question"
    assert "do not touch its work in progress" in suba.calls()[-1]["prompt"]
    assert suba.app.answers()[1]["status"] == "running"
    suba.release("it")
    await suba.ends()
    await suba.exchange("another", conversation="side")
    assert "in progress" not in suba.calls()[-1]["prompt"]


# ── commands ──


def add_skill(suba: Harness) -> None:
    skill = suba.paths.skills / "backup" / "SKILL.md"
    skill.parent.mkdir(parents=True)
    skill.write_text("---\nname: backup\ndescription: Copy  the\n  disks\n---\nDo it.")


async def test_the_list_of_commands(suba: Harness) -> None:
    await suba.start()
    add_skill(suba)
    client = await suba.client()

    async def names(backend: str) -> list[str]:
        found = (await client.call("GET", "/commands", params={"backend": backend}))["commands"]
        assert {"name": "backup", "description": "Copy the disks", "skill": True} in found
        return [one["name"] for one in found]

    assert await names("claude") == ["compact", "code-review", "security-review", "goal", "backup"]
    assert await names("codex") == ["code-review", "security-review", "goal", "backup"]
    await refused(client.call("GET", "/commands?backend=gpt"), "not_found", 404)
    suba.store._db.execute("UPDATE agents SET terminal = 0")
    assert (await client.call("GET", "/commands", params={"backend": "claude"}))["commands"] == []


@AGENTS
async def test_a_command(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    add_skill(suba)
    await suba.exchange("/backup the NAS")
    assert suba.calls()[-1]["prompt"].endswith("Use the skill backup. the NAS")
    assert suba.app.texts()[0] == "/backup the NAS"
    (suba.paths.workspace / "MEMORY.md").write_text("The server is called Nova")
    await suba.exchange("/goal tidy up")
    if agent in ("claude", "agy"):
        assert suba.calls()[-1]["prompt"] == "/goal tidy up"  # with anything else around it, it would be a mere text
    else:
        assert "Work on this goal" in suba.calls()[-1]["prompt"] and "Nova" in suba.calls()[-1]["prompt"]
    await suba.exchange("/etc/hosts is broken")
    prompt = suba.calls()[-1]["prompt"]
    assert prompt.endswith("/etc/hosts is broken") and prompt.startswith("(")
    assert ("Nova" in prompt) is (agent in ("claude", "agy"))  # what the command could not carry


async def test_a_command_never_shares_its_turn(suba: Harness) -> None:
    suba.configure(parallel=1)
    await suba.start()
    await suba.exchange("hello")
    suba.app.say("HOLD it", conversation="other")
    await suba.works(2)
    for text in ("one", "two", "/compact", "three"):
        suba.app.say(text)
    suba.release("it")
    await suba.ends()
    prompts = [call["prompt"] for call in suba.calls()[2:]]
    assert len(prompts) == 3 and "1. one" in prompts[0] and prompts[1] == "/compact" and prompts[2].endswith("three")
    # Nor does it join the turn at work.
    suba.app.say("HOLD that")
    await suba.works(6)
    suba.app.say("/goal x")
    suba.release("that")
    await suba.ends()
    assert suba.calls()[-1]["prompt"] == "/goal x" and json.dumps(suba.calls()[-2]).count("/goal") == 0
