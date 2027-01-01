"""An agent that acts on Suba itself: what is free, what waits for the user's approval, and what never happens."""

import asyncio
import json
import logging
from pathlib import Path
from typing import Any

import pytest

from suba import asking, db
from suba.agents import PILOT
from suba.store import Agent, Store

from .client import Client
from .conftest import Harness
from .test_api import refused
from .test_blocks import block, tool
from .test_push import FakeApple, paired

Approved = {"approved": True}


async def started(suba: Harness, **choices: object) -> Client:
    await suba.start(**{"suba": 1, **choices})
    return await suba.client()


async def ask(suba: Harness, name: str, /, **arguments: Any) -> str:
    """The answer to a call that nobody has to approve."""
    return await suba.exchange(tool(name, **arguments))


async def shown(suba: Harness, name: str, /, **arguments: Any) -> dict[str, Any]:
    """Call a tool that waits for an approval, and return its block."""
    suba.app.say(tool(name, **arguments))

    def last() -> dict[str, Any] | None:
        return next((one for one in suba.app.answers()[-1:] for one in one["blocks"] if one["open"]), None)
    found: dict[str, Any] = await suba.until(last)
    assert found["type"] == "approval"
    return found


async def approved(suba: Harness, client: Client, name: str, /, **arguments: Any) -> tuple[str, str]:
    """(what the user was shown, what the agent is told)."""
    one = await shown(suba, name, **arguments)
    await client.call("POST", f"/blocks/{one['id']}", Approved)
    answer = await suba.ends()
    assert answer["blocks"][-1]["state"] == {"approved": True, "done": True}, answer
    return one["text"], answer["text"]


def conversation(suba: Harness, name: str, agent: str = "assistant", messages: int = 1, **values: object) -> None:
    suba.store.add_conversation(name, agent, f"Title {name}", titled=True)
    for number in range(messages):
        received(suba, f"{name}-{number}", name)
    if values:
        suba.store.update_conversations([name], values)


def received(suba: Harness, identifier: str, conversation: str) -> None:
    """A message that no agent will answer."""
    with suba.store.write():
        suba.store.receive(identifier, conversation, f"words of {conversation}")
        suba.store._update(identifier, status="done")


def agent_of(suba: Harness, name: str = "assistant") -> Agent:
    found = suba.store.agent(name)
    assert found is not None
    return found


# ── the right ──


async def test_nobody_has_it_at_first(suba: Harness) -> None:
    suba.configure(mcp_servers={"mail": {"url": "https://mail.example"}})
    await suba.start()
    client = await suba.client()
    second = await client.call("POST", "/agents", {"name": "Second"})
    assert second["mcp_servers"] is None and second["suba"] is False
    assert (await client.call("GET", "/agents/assistant"))["suba"] is False
    for name in PILOT:
        assert await ask(suba, name, action="list") == f"unknown tool '{name}'"
    generated = suba.paths.agent("assistant") / ".claude" / "suba-mcp.json"
    assert "conversations" not in generated.read_text() and "`conversations`" not in suba.calls()[-1]["prompt"]
    await refused(client.call("PATCH", "/agents/assistant", {"mcp_servers": ["suba"]}), "invalid", 400)
    await client.call("PATCH", "/agents/assistant", {"suba": True})
    assert "assistant (you)" in await ask(suba, "agents", action="list")
    assert ",conversations,files,agents,memory,server" in generated.read_text()
    assert "waits\n  for the user's approval" in suba.calls()[-1]["prompt"]


def test_the_agents_of_before_do_not_have_it(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:9])
        database = db.connect(file)
    database.execute("INSERT INTO agents (id, rev, position, name, backend) VALUES ('a', 1, 1, 'A', 'claude')")
    after = database.execute("SELECT rev FROM clock").fetchone()[0]
    database.close()
    moved = Store(file, print).changes(after)
    assert moved is not None and [row["suba"] for row in moved.data["agents"]] == [False]


async def test_an_agent_never_gives_the_right(suba: Harness) -> None:
    client = await started(suba)
    await client.call("POST", "/agents", {"name": "Second"})
    for arguments in ({"action": "create", "name": "Mole", "suba": True}, {"action": "change", "id": "second", "suba": True},
                      {"action": "change", "id": "assistant", "suba": False}):
        assert "only the user gives or takes back the right" in await ask(suba, "agents", **arguments)
    assert "'suba' is not in config.yaml" in await ask(suba, "agents", action="change", id="second", mcp_servers=["suba"])
    assert not suba.app.answers()[-1]["blocks"] and not agent_of(suba, "second").suba
    await approved(suba, client, "agents", action="create", name="Third", terminal=True, autonomous=True)
    assert not agent_of(suba, "third").suba


async def test_not_in_a_private_conversation(suba: Harness) -> None:
    client = await started(suba)
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.say(tool("conversations", action="list"), "ghost")
    room = suba.suba.incognito.rooms["ghost"]
    await suba.until(lambda: any(one.finished and one.role == "agent" for one in room.store.messages("ghost")))
    assert room.store.messages("ghost")[-1].text == "unknown tool 'conversations'"
    # And it is nowhere for the others.
    assert "ghost" not in await ask(suba, "conversations", action="list")
    for action, more in (("change", {"title": "x"}), ("delete", {}), ("write", {"text": "x"}), ("stop", {}), ("resume", {})):
        assert await ask(suba, "conversations", action=action, ids=["ghost"], **more) == "there is no conversation 'ghost'"


# ── what is free ──


async def test_the_conversations_that_it_tidies(suba: Harness) -> None:
    client = await started(suba)
    await client.call("POST", "/agents", {"name": "Second"})
    for name in ("cats", "dogs"):
        conversation(suba, name)
    listed = await ask(suba, "conversations", action="list")
    assert "cats | Title cats | assistant | 20" in listed and "main | " in listed and "this one, at work" in listed
    assert await ask(suba, "conversations", action="change", ids=["cats", "dogs"], pinned=True, archived=True) == "Done, for 2 conversations."
    assert await ask(suba, "conversations", action="change", ids=["cats"], title="  My\ncats ", agent="second", effort="low") == "Done."
    cats, dogs = (suba.app.rows["conversations"][name] for name in ("cats", "dogs"))  # the app heard of it
    assert (cats["title"], cats["pinned"], cats["archived"], cats["agent"], cats["effort"]) == ("My cats", True, True, "second", "low")
    assert dogs["pinned"] and dogs["agent"] == "assistant"
    assert await ask(suba, "conversations", action="change", ids=["this"], title="Here") == "Done."
    assert suba.app.rows["conversations"]["main"]["title"] == "Here"
    found = await ask(suba, "conversations", action="list", query="CÂT", archived=True)
    assert "cats | My cats | second" in found and "dogs" not in found
    assert await ask(suba, "conversations", action="list", query="...") == "No conversation."
    assert "dogs" not in await ask(suba, "conversations", action="list", agent="second", archived=True)
    assert not any(message["blocks"] for message in suba.app.messages())


async def test_a_long_list_comes_in_pages(suba: Harness) -> None:
    await started(suba)
    for number in range(45):
        conversation(suba, f"c{number:02}")
        suba.store._db.execute("UPDATE conversations SET active_at = ? WHERE id = ?", (1000.5 + number, f"c{number:02}"))
    first = await ask(suba, "conversations", action="list")
    before = float(first.rpartition("before: ")[2])
    second = await ask(suba, "conversations", action="list", before=before)
    ids = [line.partition(" | ")[0] for line in (first + "\n" + second).splitlines() if line.startswith("c")]
    assert ids == [f"c{number:02}" for number in range(44, -1, -1)]


async def test_the_files_that_it_tidies(suba: Harness) -> None:
    client = await started(suba)
    for name in ("a", "b"):
        sent = await client.say("look", "main", files=[{"id": name, "name": f"{name}.txt", "size": 3}])
        await client.http.put(f"/files/{name}/parts/0", content=b"abc", headers={"Upload-Key": sent["uploads"][0]["key"]})
        await suba.ends()
    listed = await ask(suba, "files", action="list", query="a.t")
    assert "a | a.txt | document | 3 |  | 20" in listed and str(suba.paths.files / "a" / "a.txt") in listed and "b.txt" not in listed
    assert await ask(suba, "files", action="move", ids=["a", "b"], folder=" My  papers") == "Done: 2 files."
    assert "All the folders: My papers (2)" in await ask(suba, "files", action="list")
    assert await ask(suba, "files", action="move", from_folder="My papers", folder="Papers") == "Done: 2 files."
    assert await ask(suba, "files", action="move", ids=["b"], folder=None) == "Done."
    assert [one["name"] for one in suba.service.files("", "", None)["folders"]] == ["Papers"]
    for arguments, problem in (({"ids": ["nope"], "folder": "x"}, "there is no file 'nope'"), ({"ids": ["a"]}, "folder: where they go"),
                               ({"folder": "x"}, "give either"), ({"from_folder": "Nope", "folder": "x"}, "there is no folder 'Nope'"),
                               ({"from_folder": "Papers", "folder": " Papers"}, "already there")):
        assert problem in await ask(suba, "files", action="move", **arguments)


async def test_what_it_can_read(suba: Harness) -> None:
    suba.configure("MAIL=very-secret-value\nWEBHOOK_SECRET=another-secret-value\n", mcp_servers={
        "mail": {"url": "https://mail.example/private", "headers": {"A": "Bearer ${MAIL}"}}})
    await started(suba, secrets='["MAIL"]', models='{"claude": "opus"}')
    card = json.loads(await ask(suba, "agents", action="get", id="assistant"))
    assert (card["name"], card["model"], card["secrets"], card["mcp_servers"], card["terminal"]) == ("Assistant", "opus", ["MAIL"], None, True)
    assert "suba" not in card and "Friendly" in card["instructions"]
    assert await ask(suba, "server", action="secrets") == "MAIL: assistant"
    tools = await ask(suba, "server", action="tools")
    assert '"name": "mail"' in tools and "mail.example" not in tools
    engines = json.loads(await ask(suba, "server", action="engines"))
    assert "claude-opus-5" in next(one for one in engines if one["name"] == "claude")["models"]
    status = json.loads(await ask(suba, "server", action="status"))
    assert status["free"] > 0 and status["settings"] == {"archive_after_days": 30}
    assert "Claude" in await ask(suba, "server", action="usage")
    memory = await ask(suba, "memory", action="list")
    assert "# USER.md, " in memory and "of 2000 characters" in memory
    assert "very-secret" not in json.dumps(suba.app.messages()) and "another-secret" not in json.dumps(suba.app.messages())


# ── what is hidden ──


async def test_a_locked_conversation_does_not_exist(suba: Harness) -> None:
    client = await started(suba)
    sent = await client.say("look", "vault", files=[{"id": "photo", "name": "zanzibar.txt", "size": 3}])
    await client.http.put("/files/photo/parts/0", content=b"abc", headers={"Upload-Key": sent["uploads"][0]["key"]})
    await suba.ends(conversation="vault")
    suba.store.update_conversations(["vault"], {"locked": 1, "title": "Zanzibar"})
    for arguments in ({"action": "list"}, {"action": "list", "query": "zanzibar"}, {"action": "list", "archived": True}):
        assert "anzibar" not in (said := await ask(suba, "conversations", **arguments)) and "vault" not in said
    assert "zanzibar" not in await ask(suba, "files", action="list")
    assert await ask(suba, "files", action="move", ids=["photo"], folder="x") == "there is no file 'photo'"
    before = suba.app.rows["conversations"]["vault"]
    for action, more in (("change", {"title": "x"}), ("change", {"archived": True}), ("change", {"agent": "assistant"}), ("delete", {}),
                         ("write", {"text": "x"}), ("stop", {}), ("resume", {})):
        said = [await ask(suba, "conversations", action=action, ids=[name], **more) for name in ("vault", "nope")]
        assert said == ["there is no conversation 'vault'", "there is no conversation 'nope'"]
    assert suba.app.rows["conversations"]["vault"] == before
    for action in ("change", "list"):
        assert "only the user locks a conversation" in await ask(suba, "conversations", action=action, ids=["main"], locked=False)
    # Its own one either, when it is locked.
    suba.store.update_conversations(["main"], {"locked": 1})
    assert await ask(suba, "conversations", action="change", ids=["this"], title="x") == "there is no conversation 'this'"
    assert not any(message["blocks"] for message in suba.app.messages())


async def test_a_conversation_locked_during_a_call(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await started(suba)
    conversation(suba, "cats")

    async def lock(name: str) -> bool:
        suba.service.change_conversations(["cats"], {"locked": True})
        return True
    monkeypatch.setattr(suba.engine.backends["claude"], "knows_model", lock)  # which takes seconds with a real CLI
    assert "there is no conversation" in await ask(suba, "conversations", action="change", ids=["cats"], backend="claude", model="opus")
    assert suba.app.rows["conversations"]["cats"]["model"] is None


async def test_without_the_general_memory(suba: Harness) -> None:
    client = await started(suba, memory=0, memory_write=0, own_memory=1)
    await client.call("POST", "/agents", {"name": "Second"})
    conversation(suba, "mine")
    conversation(suba, "theirs", "second")
    (suba.paths.workspace / "USER.md").write_text("Alex likes tea\n")
    suba.store.add_memory_change(None, "done", {"date": "today", "file": "USER.md", "before": "", "after": "Alex likes tea",
                                                "quotes": "", "position": 0})
    general, = suba.store.memory_changes(None, "done")
    listed = await ask(suba, "conversations", action="list")
    assert "mine" in listed and "theirs" not in listed
    assert "closed to you" in await ask(suba, "conversations", action="list", agent="second")
    for action, more in (("change", {"title": "x"}), ("delete", {}), ("write", {"text": "x"})):
        assert await ask(suba, "conversations", action=action, ids=["theirs"], **more) == "there is no conversation 'theirs'"
    memory = await ask(suba, "memory", action="list")
    assert "OWN_MEMORY.md" in memory and "tea" not in memory and "USER.md" not in memory
    assert "expected one of OWN_MEMORY.md" in await ask(suba, "memory", action="change", file="USER.md", after="x")
    assert "there is no such change" in await ask(suba, "memory", action="undo", id=general.id)
    text, _ = await approved(suba, client, "memory", action="change", file="OWN_MEMORY.md", after="Bench: 80 kg")
    assert text == "Change the memory, in OWN_MEMORY.md\nfact:\n+ Bench: 80 kg"
    assert (suba.paths.agent("assistant") / "OWN_MEMORY.md").read_text() == "Bench: 80 kg\n"


async def test_the_files_of_the_others_without_the_general_memory(suba: Harness) -> None:
    client = await started(suba)
    await client.call("POST", "/agents", {"name": "Second"})
    for name, owner in (("mine", "assistant"), ("theirs", "second")):
        sent = await client.say("look", name, agent=owner, files=[{"id": name, "name": f"{name}.txt", "size": 3}])
        await client.http.put(f"/files/{name}/parts/0", content=b"abc", headers={"Upload-Key": sent["uploads"][0]["key"]})
        await suba.ends(conversation=name)
        suba.service.change_files([name], {"folder": f"For {name}"})
    assert "theirs.txt" in await ask(suba, "files", action="list")
    await client.call("PATCH", "/agents/assistant", {"memory": False})
    listed = await ask(suba, "files", action="list")
    assert "mine.txt" in listed and "theirs" not in listed
    assert await ask(suba, "files", action="move", ids=["theirs"], folder="x") == "there is no file 'theirs'"
    assert await ask(suba, "files", action="move", from_folder="For theirs", folder="x") == "there is no folder 'For theirs'"


# ── what waits for the user ──


async def test_conversations_are_deleted_once_approved(suba: Harness) -> None:
    client = await started(suba, autonomous=1)  # which does not change anything to it
    conversation(suba, "cats", messages=3)
    conversation(suba, "dogs")
    one = await shown(suba, "conversations", action="delete", ids=["cats", "dogs", "cats"], why="They are\nempty")
    assert one["data"]["deletes"] and one["data"]["why"] == "They are empty"
    assert [(row["title"], row["messages"], row["agent"]) for row in one["data"]["conversations"]] == [
        ("Title cats", 3, "assistant"), ("Title dogs", 1, "assistant")]
    assert "Why, in the words of the agent: They are empty" in one["text"] and suba.store.conversation("cats")
    message = await client.call("POST", f"/blocks/{one['id']}", Approved)
    assert not message["blocks"][0]["open"]
    assert (await suba.ends())["text"] == "Approved: 2 conversations deleted."
    assert not {"cats", "dogs"} & set(suba.app.rows["conversations"])


async def test_an_agent_from_its_creation_to_its_end(suba: Harness) -> None:
    suba.configure("MAIL=very-secret-value\n", mcp_servers={"mail": {"url": "https://mail.example"}})
    client = await started(suba)
    text, said = await approved(suba, client, "agents", action="create", name="Coach  sportif", instructions="Be brief.\nCount.",
                                model="opus", symbol="dumbbell", color="#0f766e")
    assert said == "Approved: the agent coach-sportif exists."
    assert text == ("Create the agent Coach sportif\nbackend:\n+ claude\ninstructions:\n+ Be brief.\n+ Count.\nmodel:\n+ opus\n"
                    "symbol:\n+ dumbbell\ncolor:\n+ #0f766e\nmcp_servers:\n+ all\nrights:\n+ web, memory, memory_write")
    made = await client.call("GET", "/agents/coach-sportif")
    assert (made["terminal"], made["web"], made["phone"], made["autonomous"], made["suba"]) == (False, True, False, False, False)
    assert made["avatar"] == {"symbol": "dumbbell", "color": "#0f766e"} and made["models"] == {"claude": "opus"}
    assert made["instructions"] == "Be brief.\nCount.\n"

    text, _ = await approved(suba, client, "agents", action="change", id="coach-sportif", instructions="Be brief.\nCount twice.",
                             backend="codex", terminal=True, web=False, secrets=["MAIL"], mcp_servers=[], name="Coach sportif")
    assert text == ("Change the agent Coach sportif\ninstructions:\n- Count.\n+ Count twice.\nbackend:\n- claude\n+ codex\n"
                    "model:\n- opus\nsecrets:\n- (empty)\n+ MAIL\nmcp_servers:\n- all\n+ (empty)\n"
                    "rights:\n- web\n+ terminal")
    changed = await client.call("GET", "/agents/coach-sportif")
    assert (changed["backend"], changed["secrets"], changed["mcp_servers"], changed["terminal"], changed["web"]) == ("codex", ["MAIL"], [], True, False)
    assert changed["instructions"] == "Be brief.\nCount twice.\n"

    text, _ = await approved(suba, client, "agents", action="change", id="coach-sportif", position=0, memory=False)
    assert "position:\n- 1\n+ 0" in text and "rights:\n- memory, memory_write" in text
    assert suba.store.agents()[0].id == "coach-sportif" and not agent_of(suba, "coach-sportif").memory_write

    text, said = await approved(suba, client, "agents", action="delete", id="coach-sportif")
    assert text == "Delete the agent Coach sportif, with its instructions and its own memory\nheir:\n+ Assistant"
    assert suba.store.agent("coach-sportif") is None and "assistant has its conversations" in said


async def test_reading_the_memory_does_not_open_it_to_writing(suba: Harness) -> None:
    """What is done is what was shown, even where the service completes a change by itself."""
    client = await started(suba)
    await client.call("POST", "/agents", {"name": "Second", "memory": False, "memory_write": False})
    text, _ = await approved(suba, client, "agents", action="change", id="second", memory=True, memory_write=False)
    assert text == "Change the agent Second\nrights:\n- (empty)\n+ memory"
    assert (agent_of(suba, "second").memory, agent_of(suba, "second").memory_write) == (1, 0)


async def test_a_message_in_another_conversation(suba: Harness) -> None:
    client = await started(suba)
    await client.call("POST", "/agents", {"name": "Second"})
    conversation(suba, "cats", "second")
    text, said = await approved(suba, client, "conversations", action="write", ids=["cats"], text="SAY meow\nplease")
    assert text == "Write in the conversation “Title cats”\nto:\n+ Second\ntext:\n+ SAY meow\n+ please"
    assert "sent in the conversation cats" in said
    await suba.ends(conversation="cats")
    sent = suba.app.messages("cats")[1]
    assert (sent["role"], sent["text"]) == ("user", "SAY meow\nplease")
    assert sent["shared"] == "The message below was written by the agent Assistant, and approved by the user."
    assert suba.store.own_words("cats").keys() == {1}  # they are not the user's words, for the memory
    text, said = await approved(suba, client, "conversations", action="write", agent="second", text="SAY hello")
    assert text == "Open a conversation with Second\ntext:\n+ SAY hello"
    opened = next(id for id in suba.app.rows["conversations"] if id not in ("main", "cats"))
    assert opened in said and suba.app.rows["conversations"][opened]["agent"] == "second"
    await suba.ends(conversation=opened)


async def test_a_neutral_agent_is_only_given_what_the_user_says(suba: Harness) -> None:
    client = await started(suba)
    await client.call("POST", "/agents", {"name": "Rhymes", "neutral": True, "instructions": "SAY ready"})
    conversation(suba, "cats", "rhymes")
    for where in ({"ids": ["cats"]}, {"agent": "rhymes"}):
        assert "is neutral" in await ask(suba, "conversations", action="write", text="x", **where)
    assert "needs its first message" in await ask(suba, "agents", action="change", id="rhymes", instructions=" ")


async def test_work_that_is_stopped_then_resumed(suba: Harness) -> None:
    client = await started(suba)
    suba.app.say("HOLD it", conversation="other")
    await suba.works()
    assert "is at work: stop it first" in await ask(suba, "conversations", action="delete", ids=["other"])
    assert "did not fail" in await ask(suba, "conversations", action="resume", ids=["other"])
    text, _ = await approved(suba, client, "conversations", action="stop", ids=["other"])
    assert text == "Stop the work in the conversation “HOLD it”"
    await suba.ends("stopped", conversation="other")
    assert "nothing is at work" in await ask(suba, "conversations", action="stop", ids=["other"])
    suba.release("it")
    text, _ = await approved(suba, client, "conversations", action="resume", ids=["other"])
    assert text == "Go on with the last answer of the conversation “HOLD it”"
    await suba.ends(conversation="other")
    for action, more in (("stop", {}), ("delete", {}), ("resume", {}), ("write", {"text": "x"})):
        for here in ("this", "main"):
            assert "only the user can do that" in await ask(suba, "conversations", action=action, ids=[here], **more)


async def test_the_memory_and_its_changes(suba: Harness) -> None:
    client = await started(suba)
    memory = suba.paths.workspace / "MEMORY.md"
    text, _ = await approved(suba, client, "memory", action="change", file="MEMORY.md", after="Cat: Pixel")
    assert text == "Change the memory, in MEMORY.md\nfact:\n+ Cat: Pixel" and memory.read_text() == "Cat: Pixel\n"
    memory.write_text("Cat: Pixel\nServer: Nova\n")
    text, _ = await approved(suba, client, "memory", action="change", file="MEMORY.md", before="Cat: Pixel", after="Cat: Vector")
    assert text.endswith("fact:\n- Cat: Pixel\n+ Cat: Vector") and memory.read_text() == "Cat: Vector\nServer: Nova\n"
    one = await shown(suba, "memory", action="change", file="MEMORY.md", before="Server: Nova")
    assert one["data"]["deletes"]
    suba.service.answer_block(one["id"], Approved)
    await suba.ends()
    assert memory.read_text() == "Cat: Vector\n"
    assert "0 lines of MEMORY.md" in await ask(suba, "memory", action="change", file="MEMORY.md", before="Cat")
    assert "limited to 4000" in await ask(suba, "memory", action="change", file="MEMORY.md", after="x" * 4001)
    assert "before: the line to replace" in await ask(suba, "memory", action="change", file="MEMORY.md", after="a\nb")
    suba.store.add_memory_change(None, "done", {"date": "today", "file": "MEMORY.md", "before": "Cat: Pixel", "after": "Cat: Vector",
                                                "quotes": "my own words", "position": 0})
    identifier = suba.store.memory_changes(None, "done")[0].id
    listed = await ask(suba, "memory", action="list")
    assert f"{identifier} | today | MEMORY.md | Cat: Pixel → Cat: Vector" in listed and "my own words" not in listed
    text, _ = await approved(suba, client, "memory", action="undo", id=identifier)
    assert text.endswith("fact:\n- Cat: Vector\n+ Cat: Pixel") and memory.read_text() == "Cat: Pixel\n"


async def test_the_settings_and_the_secrets(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    suba.configure("MAIL=very-secret-value\n")
    client = await started(suba, secrets='["MAIL"]')
    text, _ = await approved(suba, client, "server", action="change_settings", archive_after_days=None)
    assert text == "Change the settings of the server\narchive_after_days:\n- 30" and suba.service.settings()["archive_after_days"] is None
    assert "it is already so" in await ask(suba, "server", action="change_settings", archive_after_days=None)
    assert "at least 1" in await ask(suba, "server", action="change_settings", archive_after_days=0)
    text, _ = await approved(suba, client, "server", action="delete_secret", name="MAIL")
    assert text == "Delete the secret MAIL\nagents:\n- Assistant\n+ (empty)"
    assert "MAIL" not in suba.paths.env.read_text() and agent_of(suba).secrets == []
    assert "there is no secret 'WEBHOOK_SECRET'" in await ask(suba, "server", action="delete_secret", name="WEBHOOK_SECRET")
    updates = []
    monkeypatch.setattr(suba.suba.admin, "update", lambda: updates.append(1))
    text, _ = await approved(suba, client, "server", action="update")
    assert text.startswith("Update the agents and the server") and updates == [1]


async def test_an_mcp_server_without_touching_the_configuration(suba: Harness) -> None:
    suba.configure("MAIL=very-secret-value\nWEBHOOK_SECRET=another-secret-value\n", mcp_servers={"files": {"command": "npx"}})
    suba.paths.config.write_text("# My own words.\n" + (config := suba.paths.config.read_text()))
    client = await started(suba)
    await client.call("POST", "/agents", {"name": "Second", "mcp_servers": []})
    text, said = await approved(suba, client, "server", action="add_mcp_server", name="mail", url="https://mail.example/mcp",
                                headers=["Authorization: Bearer ${MAIL}"], backends=["claude"])
    assert text == ("Add the MCP server mail\nurl:\n+ https://mail.example/mcp\nheaders:\n+ Authorization: Bearer ${MAIL}\n"
                    "backends:\n+ claude\nagents:\n+ Assistant")
    generated = suba.paths.agent("assistant") / ".claude" / "suba-mcp.json"
    assert "from the next turn on" in said and "mail.example" not in generated.read_text()
    await suba.exchange("hello")  # without a restart
    assert json.loads(generated.read_text())["mcpServers"]["mail"]["headers"] == {"Authorization": "Bearer very-secret-value"}
    text, _ = await approved(suba, client, "server", action="add_mcp_server", name="notes", command="uvx", args=["notes-mcp", "--at", "my notes; rm -rf /"],
                             env=["TOKEN=${MAIL}", "MODE=a=b"])
    assert "command:\n+ uvx notes-mcp --at 'my notes; rm -rf /'\nenv:\n+ TOKEN=${MAIL}\n+ MODE=a=b" in text
    assert suba.paths.config.read_text() == "# My own words.\n" + config
    assert "very-secret" not in suba.paths.mcp.read_text() and suba.paths.mcp.stat().st_mode & 0o777 == 0o600
    await client.call("PATCH", "/agents/second", {"mcp_servers": ["notes", "files"]})
    await suba.restart()
    assert {one["name"] for one in suba.service.mcp_servers()} == {"files", "mail", "notes"}
    client = await suba.client()
    text, _ = await approved(suba, client, "server", action="remove_mcp_server", name="notes")
    assert text == "Remove the MCP server notes\nagents:\n- Assistant, Second\n+ (empty)"
    assert agent_of(suba, "second").mcp_servers == ["files"] and "notes" not in suba.paths.mcp.read_text()
    assert "notes" not in {one["name"] for one in suba.service.mcp_servers()}
    await suba.stop()
    suba.configure("MAIL=very-secret-value\n", mcp_servers={"mail": {"command": "mine"}})
    await suba.start(suba=1)
    assert "only the user can remove it" in await ask(suba, "server", action="remove_mcp_server", name="mail")
    assert json.loads(await ask(suba, "server", action="tools"))["mcp_servers"][0]["name"] == "mail"


@pytest.mark.parametrize(("arguments", "problem"), [
    ({"name": "files", "url": "https://x.example"}, "already an MCP server 'files'"), ({"name": "suba", "url": "https://x.example"}, "reserved"),
    ({"name": "a b", "url": "https://x.example"}, "characters other than"), ({"name": "x"}, "set either command or url"),
    ({"name": "x", "url": "https://x.example", "command": "npx"}, "set either command or url"), ({"name": "x", "url": "file:///etc"}, "expected an address"),
    ({"name": "x", "url": "https://m\u0430il.example"}, "expected an address"), ({"name": "x", "url": "https://mail.example@evil.example"}, "expected an address"),
    ({"name": "x", "url": "https://x.example", "env": ["A=b"]}, "go with a command"), ({"name": "x", "command": "npx", "headers": ["A: b"]}, "go with a command"),
    ({"name": "x", "url": "https://x.example", "headers": ["A: ${WEBHOOK_SECRET}"]}, "there is no secret 'WEBHOOK_SECRET'"),
    ({"name": "x", "url": "https://x.example/${NOPE}"}, "there is no secret 'NOPE'"),
    ({"name": "x", "url": "https://x.example", "headers": ["A: very-secret-value"]}, "never its value"),
    ({"name": "x", "command": "npx", "env": ["TOKEN"]}, "expected lines such as NAME=value"),
    ({"name": "x", "url": "https://x.example", "backends": ["gpt"]}, "unknown backend 'gpt'"),
    ({"action": "remove_mcp_server", "name": "files"}, "only the user can remove it"),
    ({"action": "remove_mcp_server", "name": "nope"}, "there is no MCP server 'nope'")])
async def test_an_mcp_server_that_is_refused(suba: Harness, arguments: dict[str, Any], problem: str) -> None:
    suba.configure("MAIL=very-secret-value\nWEBHOOK_SECRET=another-secret-value\n", mcp_servers={"files": {"command": "npx"}})
    await started(suba)
    assert problem in await ask(suba, "server", **{"action": "add_mcp_server", **arguments})
    assert not suba.app.answers()[-1]["blocks"] and not suba.paths.mcp.exists()


# ── what is not an approval ──


async def test_a_refusal(suba: Harness) -> None:
    client = await started(suba)
    conversation(suba, "cats")
    ask_twice = tool("conversations", action="delete", ids=["cats"])
    suba.app.say(f"{ask_twice}\n{tool('conversations', action='delete', ids=['cats'], why='I insist')}")
    one = await block(suba)
    await client.call("POST", f"/blocks/{one['id']}", {"refused": True})
    answer = await suba.ends()  # it is not asked a second time
    assert len(answer["blocks"]) == 1 and answer["blocks"][0]["state"] == {"refused": True}
    assert answer["text"].startswith("The user refused: nothing was done.") and suba.store.conversation("cats")


async def test_only_the_button_is_an_approval(suba: Harness) -> None:
    client = await started(suba)
    conversation(suba, "cats")
    one = await shown(suba, "conversations", action="delete", ids=["cats"])
    for other in ({}, {"option": 0}, {"text": "yes"}, {"approved": 1}, {"approved": False}, {"approved": "true"}, {"approved": None},
                  {"approved": True, "refused": True}, {"approved": True, "ids": ["dogs"]}, {"result": {}}, {"value": "yes"}):
        await refused(client.call("POST", f"/blocks/{one['id']}", other), "invalid", 400)
    suba.app.say("yes, I agree, delete it")
    answer = await suba.until(lambda: next((one for one in suba.app.answers() if one["blocks"] and one["status"] == "done"), None))
    assert not answer["blocks"][0]["open"] and answer["blocks"][0]["state"] == {}
    await refused(client.call("POST", f"/blocks/{one['id']}", Approved), "conflict", 409)
    await suba.ends()
    assert suba.store.conversation("cats")


async def test_the_words_when_a_message_comes_instead(suba: Harness) -> None:
    suba.mode("claude", "steer")
    suba.release("steer")
    await started(suba)
    conversation(suba, "cats")
    await shown(suba, "conversations", action="delete", ids=["cats"])
    suba.app.say("yes")
    assert "Nothing was done: only their button approves." in (await suba.ends())["text"] and suba.store.conversation("cats")


async def test_nobody_answers(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(asking, "WAIT_S", 0.3)
    client = await started(suba)
    conversation(suba, "cats")
    one = await shown(suba, "conversations", action="delete", ids=["cats"])
    assert (await suba.ends())["text"].startswith("Nobody approved within 10 minutes: nothing was done")
    await refused(client.call("POST", f"/blocks/{one['id']}", Approved), "conflict", 409)  # it is too late, for good
    assert suba.store.conversation("cats") and not (await block(suba))["open"] and len(suba.app.messages()) == 2


async def test_two_answers_count_for_one(suba: Harness) -> None:
    client, other = await started(suba), await suba.client()
    before = agent_of(suba).position
    one = await shown(suba, "agents", action="create", name="Twin")
    results = await asyncio.gather(*(device.call("POST", f"/blocks/{one['id']}", Approved) for device in (client, other, client)),
                                   return_exceptions=True)
    assert sum(isinstance(result, Exception) for result in results) == 2
    await suba.ends()
    assert [agent.id for agent in suba.store.agents()] == ["assistant", "twin"] and agent_of(suba).position == before


@pytest.mark.parametrize("moved", ["title", "message", "locked", "gone", "closed", "right"])
async def test_what_was_shown_is_not_true_any_more(suba: Harness, moved: str) -> None:
    client = await started(suba)
    conversation(suba, "dogs")
    conversation(suba, "cats")
    one = await shown(suba, "conversations", action="delete", ids=["dogs", "cats"])
    if moved == "title":
        suba.service.change_conversations(["cats"], {"title": "Taxes"})
    elif moved == "message":
        received(suba, "new", "cats")
    elif moved == "locked":
        suba.service.change_conversations(["cats"], {"locked": True})
    elif moved == "gone":
        await suba.service.delete("cats")
    elif moved == "closed":
        await client.call("PATCH", "/agents/assistant", {"memory": False})
        suba.store.update_conversations(["cats"], {"agent_id": (await client.call("POST", "/agents", {"name": "Second"}))["id"]})
    else:
        await client.call("PATCH", "/agents/assistant", {"suba": False})
    await client.call("POST", f"/blocks/{one['id']}", Approved)
    answer = await suba.ends()
    assert answer["text"].startswith("The user approved, but what they were shown is not true any more, so nothing was done")
    assert answer["blocks"][0]["state"] == {"approved": True, "problem": "changed"}
    assert answer["blocks"][0]["text"].endswith("→ approved, but nothing was done")
    assert suba.store.conversation("dogs") and (moved == "gone" or suba.store.conversation("cats"))  # all of it, or nothing


async def test_an_agent_that_changed_meanwhile(suba: Harness) -> None:
    client = await started(suba)
    await client.call("POST", "/agents", {"name": "Second", "instructions": "One.\nTwo."})
    for change, one in (({"instructions": "One.\nTwo.\nThree."}, {"instructions": "One.\n2."}), ({"terminal": False}, {"terminal": False}),
                        ({"backend": "codex"}, {"backend": "agy"})):
        asked = await shown(suba, "agents", action="change", id="second", **one)
        await client.call("PATCH", "/agents/second", change)
        await client.call("POST", f"/blocks/{asked['id']}", Approved)
        assert "is not true any more" in (await suba.ends())["text"]
    # What it does not speak of is free to move.
    asked = await shown(suba, "agents", action="change", id="second", web=False)
    await client.call("PATCH", "/agents/second", {"name": "Deux"})
    await client.call("POST", f"/blocks/{asked['id']}", Approved)
    assert "is not true any more" in (await suba.ends())["text"]  # but its name, which was shown
    asked = await shown(suba, "agents", action="change", id="second", web=False)
    await client.call("PATCH", "/agents/second", {"description": "Something else"})
    await client.call("POST", f"/blocks/{asked['id']}", Approved)
    assert "Approved: changed." in (await suba.ends())["text"]
    assert not agent_of(suba, "second").web and agent_of(suba, "second").description == "Something else"


async def test_an_approval_ends_with_the_turn(suba: Harness) -> None:
    client = await started(suba)
    conversation(suba, "cats")
    one = await shown(suba, "conversations", action="delete", ids=["cats"])
    await suba.service.stop("main")
    await suba.ends("stopped")
    await refused(client.call("POST", f"/blocks/{one['id']}", Approved), "conflict", 409)
    await suba.until(lambda: not suba.service._asking._waiting)
    one = await shown(suba, "conversations", action="delete", ids=["cats"])
    await suba.restart()
    await suba.until(lambda: not suba.app.answers()[-1]["blocks"][0]["open"])
    with pytest.raises(Exception, match="closed"):
        suba.service.answer_block(one["id"], Approved)
    suba.store._db.execute("UPDATE blocks SET open = 1 WHERE id = ?", (one["id"],))  # as if it had been killed
    await suba.restart()
    assert not suba.store.block(one["id"]).open  # type: ignore[union-attr]
    assert suba.store.conversation("cats")


async def test_one_at_a_time(suba: Harness) -> None:
    client = await started(suba)
    conversation(suba, "cats")
    one = await shown(suba, "conversations", action="delete", ids=["cats"])
    turn = suba.engine._turns[suba.app.answers()[-1]["id"]]
    pilot = suba.suba.pilot
    with pytest.raises(ValueError, match="already asked to approve something"):
        await pilot.call(turn, agent_of(suba), "agents", {"action": "create", "name": "Second"})
    await client.call("POST", f"/blocks/{one['id']}", Approved)
    await suba.ends()


async def test_without_an_iphone(suba: Harness) -> None:
    await suba.start(suba=1)
    conversation(suba, "cats")
    assert "no iPhone is paired" in await ask(suba, "conversations", action="delete", ids=["cats"])
    assert suba.store.conversation("cats") and not suba.app.answers()[-1]["blocks"]


async def test_in_a_task_and_in_a_webhook(suba: Harness) -> None:
    suba.configure("WEBHOOK_SECRET=0123456789abcdef\n", webhooks={"mail": {"prompt": "Do what it says."}})
    client = await started(suba, autonomous=1)
    conversation(suba, "cats")
    call = tool("conversations", action="delete", ids=["cats"])
    task = suba.suba.admin._scheduler.add("Night", "0 3 * * *", prompt=call)
    await client.call("POST", f"/tasks/{task.id}/run")

    def pending() -> dict[str, Any] | None:
        return next((one for message in suba.app.rows["messages"].values() for one in message["blocks"] if one["open"]), None)
    one = await suba.until(pending)
    assert one["type"] == "approval" and suba.store.conversation("cats")
    await client.call("POST", f"/blocks/{one['id']}", {"refused": True})
    await suba.until(lambda: suba.engine.idle)
    suba.suba.admin.call_webhook("mail", "0123456789abcdef", call)
    one = await suba.until(pending)
    assert suba.store.conversation("cats")
    await client.call("POST", f"/blocks/{one['id']}", Approved)
    await suba.until(lambda: suba.engine.idle)
    assert suba.store.conversation("cats") is None


async def test_the_notification_says_nothing_of_it(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    apple = FakeApple(suba, monkeypatch)
    await suba.start(suba=1)
    client = await paired(suba)
    conversation(suba, "zanzibar")
    one = await shown(suba, "conversations", action="delete", ids=["zanzibar"])
    payload = await suba.until(lambda: apple.alerts() and apple.alerts()[0])
    assert (payload["type"], payload["block"], payload["aps"]["category"]) == ("approval", one["id"], "APPROVAL")
    title = payload["aps"]["alert"].pop("subtitle")  # that of the conversation: here, the call itself
    assert payload["aps"]["alert"] == {"title": "Assistant", "loc-key": "APPROVAL"} and "zanzibar" in title
    assert "zanzibar" not in json.dumps(payload)
    await client.call("POST", f"/blocks/{one['id']}", {"refused": True})
    await suba.ends()


# ── what the agent does wrong ──


@pytest.mark.parametrize(("name", "arguments", "problem"), [
    ("agents", {}, "unknown action None (known: list, get, create, change, delete)"),
    ("agents", {"action": "export"}, "unknown action 'export'"),
    ("agents", {"action": "get", "name": "x"}, "name: not for get, which takes id"),
    ("agents", {"action": "get", "id": "x"}, "there is no agent 'x' (known: assistant)"),
    ("agents", {"action": "create"}, "name: an agent needs one"),
    ("agents", {"action": "create", "name": "x", "model": "gpt-9"}, "model: claude has no 'gpt-9'"),
    ("agents", {"action": "create", "name": "x", "backend": "gpt"}, "backend: 'gpt' is not installed"),
    ("agents", {"action": "create", "name": "x", "terminal": "yes"}, "terminal: expected bool"),
    ("agents", {"action": "create", "name": "x", "folder": "/no/folder"}, "is not a folder on the server"),
    ("agents", {"action": "create", "name": "x", "secrets": ["NOPE"]}, "there is no 'NOPE'"),
    ("agents", {"action": "create", "name": "x", "color": "red"}, "color: expected something like #0f766e"),
    ("agents", {"action": "create", "name": "x", "instructions": "x" * 4001}, "instructions: 4000 characters at most"),
    ("agents", {"action": "create", "name": "x\u202eevil"}, "U+202E"),
    ("agents", {"action": "create", "name": "x", "instructions": "ok\U000e0041"}, "cannot be seen"),
    ("agents", {"action": "change", "id": "assistant", "name": "Assistant"}, "nothing changes"),
    ("agents", {"action": "delete", "id": "assistant"}, "you cannot delete yourself"),
    ("conversations", {"action": "change", "ids": ["this"]}, "give what changes"),
    ("conversations", {"action": "change", "title": "x"}, "ids: give those"),
    ("conversations", {"action": "change", "ids": ["this"], "title": " "}, "a title cannot be empty"),
    ("conversations", {"action": "change", "ids": ["this"], "agent": "x"}, "there is no agent 'x'"),
    ("conversations", {"action": "change", "ids": ["this"], "model": "opus"}, "model: give its backend too"),
    ("conversations", {"action": "write", "text": "x"}, "give either"),
    ("conversations", {"action": "write", "agent": "assistant"}, "text: from 1 to 4000"),
    ("conversations", {"action": "export"}, "unknown action"),
    ("server", {"action": "delete_secret", "name": "x", "value": "y"}, "nobody but the user types a secret"),
    ("server", {"action": "pair"}, "unknown action 'pair'"), ("server", {"action": "login"}, "unknown action"),
    ("server", {"action": "export"}, "unknown action"), ("server", {"action": "change_settings"}, "a number of days"),
    ("memory", {"action": "undo", "id": "x"}, "there is no such change")])
async def test_a_wrong_call_is_explained(suba: Harness, name: str, arguments: dict[str, Any], problem: str) -> None:
    await started(suba)
    assert problem in await ask(suba, name, **arguments)
    assert not suba.app.answers()[-1]["blocks"]  # the user is not asked for nothing


async def test_the_value_of_a_secret_is_masked(suba: Harness) -> None:
    suba.configure("MAIL=very-secret-value\n")
    client = await started(suba)
    await client.call("PATCH", "/agents/assistant", {"instructions": "The key is very-secret-value"})
    assert "The key is •••" in await ask(suba, "agents", action="get", id="assistant")
    one = await shown(suba, "agents", action="change", id="assistant", instructions="No key")
    assert "very-secret-value" not in json.dumps(one) and "- The key is •••" in one["text"]
    await client.call("POST", f"/blocks/{one['id']}", Approved)
    await suba.ends()


async def test_a_title_cannot_hide_what_it_is(suba: Harness) -> None:
    """The title of a conversation may come from anywhere."""
    await started(suba)
    conversation(suba, "cats")
    suba.store.update_conversations(["cats"], {"title": "Old\u202e txt.tset"})
    one = await shown(suba, "conversations", action="delete", ids=["cats"])
    assert one["data"]["conversations"][0]["title"] == "Old txt.tset"
    suba.service.answer_block(one["id"], {"refused": True})
    await suba.ends()


async def test_the_server_stops_during_an_approval(suba: Harness, caplog: pytest.LogCaptureFixture) -> None:
    await started(suba)
    conversation(suba, "cats")
    await shown(suba, "conversations", action="delete", ids=["cats"])
    await suba.stop()
    await asyncio.sleep(0.1)
    # On Linux, asyncio may warn that it had already seen the end of a CLI that is stopped.
    assert not [record for record in caplog.records if record.name.startswith("suba") or record.levelno >= logging.ERROR]
