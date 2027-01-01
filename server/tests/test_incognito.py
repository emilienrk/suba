"""Conversations that leave nothing behind, and those that the user decides to keep."""

import asyncio
import json
from typing import Any

import pytest

from suba import incognito, push
from suba.config import BACKENDS

from .conftest import App, Harness
from .test_api import follow, refused
from .test_blocks import tool
from .test_push import FakeApple, paired, watched
from .test_rewind import anywhere

AGENTS = pytest.mark.parametrize("agent", BACKENDS)


class Screen:
    """The incognito screen: what it gets, and only in memory."""

    def __init__(self, suba: Harness) -> None:
        self.suba = suba
        self.messages: dict[str, dict[str, Any]] = {}
        self.over = False
        suba.app.on_incognito = self._receive

    def _receive(self, data: dict[str, Any]) -> None:
        for row in data.get("messages", ()):
            self.messages[row["id"]] = row
        for row in data.get("deleted", ()):
            self.messages.pop(row["id"], None)
            self.over = self.over or row["kind"] == "conversation"

    def texts(self) -> list[str]:
        return [row["text"] for row in sorted(self.messages.values(), key=lambda row: int(row["position"]))]

    async def answered(self, count: int = 1) -> list[str]:
        def found() -> bool:
            answers = [row for row in self.messages.values() if row["role"] == "agent"]
            return len(answers) == count and all(row["status"] == "done" for row in answers)
        await self.suba.until(found)
        return self.texts()


async def test_a_message_never_outlives_its_conversation(suba: Harness) -> None:
    await suba.start()
    client, screen = await suba.client(), Screen(suba)
    sent = "/conversations/ghost/messages?hold=1&incognito=1"
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.call("POST", sent, {"id": "one", "text": "SAY yes"})
    assert await screen.answered() == ["SAY yes", "yes"]
    await client.call("DELETE", "/incognito/ghost")
    await refused(client.call("POST", sent, {"id": "two", "text": "SAY no"}), "not_found", 404)
    assert suba.store.conversation("ghost") is None


@AGENTS
async def test_nothing_is_left(suba: Harness, agent: str) -> None:
    suba.configure("TOKEN=very-secret-value\n", mcp_servers={"mail": {"url": "https://mail.example"}})
    await suba.start(agent, secrets='["TOKEN"]')
    (suba.paths.workspace / "USER.md").write_text("Alex likes tea")
    client, screen = await suba.client(), Screen(suba)
    revision = suba.store.revision
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.say("SAY the word is zanzibar", "ghost")
    assert await screen.answered() == ["SAY the word is zanzibar", "the word is zanzibar"]
    await client.say("again", "ghost")
    await screen.answered(2)
    first, second = suba.calls()
    assert second["session"] and first["cwd"] == str(suba.paths.incognito / "ghost") and "TOKEN" not in first["env"]
    instructions = (suba.paths.incognito / "ghost" / "AGENTS.md").read_text()
    assert "This conversation is private" in instructions and "tea" not in instructions + first["prompt"]
    generated = " ".join(file.read_text() for file in (suba.paths.incognito / "ghost").rglob("*.*") if file.is_file())
    assert "mail.example" not in generated
    arguments = " ".join(first["args"])
    assert {"claude": "--tools Read,Glob,Grep,WebSearch,WebFetch", "codex": "--sandbox read-only",
            "agy": '"deny": ["command(*)", "write_file(*)"', "opencode": "--auto"}[agent] in arguments
    assert "dangerously" not in arguments
    # Nothing of it has a number, nor a place in the database: only the id of the CLI's session, to erase it.
    assert suba.store.conversation("ghost") is None and "ghost" not in suba.app.rows["conversations"]
    assert suba.store.expired() and await suba.service.search("zanzibar") == []
    changes = [event for event in suba.app.log if event.name == "change" and (event.id or 0) > revision]
    assert not any("messages" in event.data for event in changes)
    await client.call("DELETE", "/incognito/ghost")
    await suba.until(lambda: screen.over and not suba.store.expired())
    assert anywhere(suba, "zanzibar") == [] and not (suba.paths.incognito / "ghost").exists()
    await refused(client.call("GET", "/conversations/ghost/messages"), "not_found", 404)
    if agent == "claude":
        assert (suba.fakes / "purged").read_text().strip().endswith("incognito/ghost")


async def test_it_can_be_kept(suba: Harness) -> None:
    await suba.start()
    client, screen = await suba.client(), Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost"})
    message = await client.say("look", "ghost", files=[{"id": "photo", "name": "a.png", "size": 3, "kind": "image"}])
    upload = message["uploads"][0]
    await client.http.put("/files/photo/parts/0", content=b"png", headers={"Upload-Key": upload["key"]})
    await screen.answered()
    await client.say("HOLD it", "ghost")
    await suba.works(2)
    await refused(client.call("POST", "/incognito/ghost/keep"), "conflict", 409)
    suba.release("it")
    await screen.answered(2)
    await client.call("POST", "/incognito/ghost/keep")
    await suba.until(lambda: len(suba.app.messages("ghost")) == 4 and screen.over)
    assert suba.app.texts("ghost") == ["look", "ECHO - " + str(suba.paths.incognito / "ghost/files/photo/a.png"), "HOLD it", "HELD it"]
    assert (await client.http.get("/files/photo")).content == b"png" and not (suba.paths.incognito / "ghost").exists()
    assert [found.conversation_id for found in await suba.service.search("HELD")] == ["ghost"]
    await suba.exchange("still there?", conversation="ghost")
    call = suba.calls()[-1]
    assert call["session"] is None and "User: HOLD it\n\nclaude: HELD it" in call["prompt"]
    assert call["cwd"] == str(suba.paths.agent("assistant"))


async def test_kept_when_a_neutral_agent_has_taken_the_name(suba: Harness) -> None:
    """Its agent was deleted: the default one goes on, as elsewhere, and never a neutral one."""
    await suba.start()
    client, screen = await suba.client(), Screen(suba)
    await client.call("POST", "/agents", {"name": "Second"})
    await client.call("POST", "/incognito", {"id": "ghost", "agent": "second"})
    await client.say("SAY zanzibar", "ghost")
    await screen.answered()
    await client.call("DELETE", "/agents/second")
    await client.call("POST", "/agents", {"name": "Second", "neutral": True, "instructions": "SAY ready"})
    await client.call("POST", "/incognito/ghost/keep")
    row = await suba.until(lambda: suba.app.rows["conversations"].get("ghost"))
    assert row["agent"] == "assistant"


async def test_what_it_cannot_do(suba: Harness) -> None:
    await suba.start()
    client, screen = await suba.client(), Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost"})
    await refused(client.call("POST", "/incognito", {"id": "../x"}), "invalid", 400)
    await refused(client.call("POST", "/incognito", {"id": "y", "agent": "nope"}), "not_found", 404)
    for number, (call, expected) in enumerate((
            (tool("task", action="list"), "unknown tool 'task'"), (tool("history", query="x"), "unknown tool"),
            (tool("send", text="x"), "unknown tool"), (tool("show", type="secret", name="KEY"), "it has no secrets"),
            (tool("show", type="checklist", items=["a"]), "Shown.")), 1):
        await client.say(call, "ghost")
        assert expected in (await screen.answered(number))[-1]
    answer = next(row["id"] for row in screen.messages.values() if row["role"] == "agent")
    await refused(client.call("POST", f"/messages/{answer}/branch", {"conversation": "x"}), "conflict", 409)
    await refused(client.call("GET", f"/messages/{answer}/speech"), "not_found", 404)
    await refused(client.call("POST", "/incognito/nope/keep"), "not_found", 404)


async def test_going_back_works_there_too(suba: Harness) -> None:
    await suba.start()
    client, screen = await suba.client(), Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost"})
    first = await client.say("my cat is called Pixel", "ghost")
    await screen.answered()
    second = await client.say("zanzibar", "ghost")
    await screen.answered(2)
    last = max(screen.messages.values(), key=lambda row: int(row["position"]))
    await client.call("DELETE", f"/messages/{second['id']}?through={last['id']}")
    await suba.until(lambda: len(screen.messages) == 2 and first["id"] in screen.messages)
    await client.say("what is its name?", "ghost")
    await screen.answered(2)
    assert suba.calls()[-1]["session"] and "zanzibar" not in suba.calls()[-1]["prompt"]


async def test_it_ends_when_nobody_looks(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(incognito, "_CHECK_S", 0.05)
    monkeypatch.setattr(incognito, "ALONE_S", 0.3)
    await suba.start()
    client, app = await suba.client(), App()
    app.epoch = suba.app.epoch
    reader = asyncio.create_task(follow(client, app))
    await suba.until(lambda: suba.service._events.is_reading(client.device))
    await client.call("POST", "/incognito", {"id": "ghost"})
    await asyncio.sleep(0.6)
    assert "ghost" in suba.suba.incognito.rooms
    reader.cancel()
    await suba.until(lambda: not suba.suba.incognito.rooms)


async def test_it_ends_even_while_another_device_looks(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(incognito, "_CHECK_S", 0.05)
    monkeypatch.setattr(incognito, "ALONE_S", 0.3)
    await suba.start()
    phone, mac = await suba.client(), await suba.client()
    apps = [App(), App()]
    for app in apps:
        app.epoch = suba.app.epoch
    readers = [asyncio.create_task(follow(client, app)) for client, app in zip((phone, mac), apps, strict=True)]
    await suba.until(lambda: all(suba.service._events.is_reading(client.device) for client in (phone, mac)))
    await phone.call("POST", "/incognito", {"id": "of-the-phone"})
    await mac.call("POST", "/incognito", {"id": "of-the-mac"})
    readers[0].cancel()
    await suba.until(lambda: "of-the-phone" not in suba.suba.incognito.rooms)
    assert "of-the-mac" in suba.suba.incognito.rooms
    readers[1].cancel()


async def test_a_crash_leaves_nothing_either(suba: Harness) -> None:
    await suba.start()
    client, screen = await suba.client(), Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.say("SAY zanzibar", "ghost")
    await screen.answered()
    # As if the server had been killed: its folder and the CLI's session are still there.
    copy = {path: path.read_bytes() for path in (suba.home / ".claude").rglob("*") if path.is_file()}
    expired = suba.store.expired()
    await suba.stop()
    for path, content in copy.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
    (suba.paths.incognito / "ghost").mkdir(parents=True)
    (suba.paths.incognito / "ghost" / "x.txt").write_text("zanzibar")
    await suba.start()
    for backend, cli_id, folder in expired:
        suba.store._db.execute("INSERT OR IGNORE INTO expired_sessions VALUES (?, ?, ?)", (backend, cli_id, folder))
    suba.suba.eraser.wake()
    await suba.until(lambda: not suba.store.expired())
    assert anywhere(suba, "zanzibar") == []


async def test_an_app_that_arrives_gets_it_whole(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    screen = Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.say("hello", "ghost")
    await screen.answered()
    late, seen = App(), []
    late.epoch, late.on_incognito = suba.app.epoch, seen.append  # type: ignore[assignment]
    reader = asyncio.create_task(follow(client, late))
    await suba.until(lambda: seen)
    assert [message["text"] for message in seen[0]["messages"]] == ["hello", "ECHO hello"]
    reader.cancel()


async def test_its_notifications_say_nothing(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    apple = FakeApple(suba, monkeypatch)
    await suba.start()
    client, screen = await paired(suba), Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost"})
    message = await client.say("SAY zanzibar", "ghost")
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    await screen.answered()
    await suba.until(lambda: apple.alerts() and apple.activities() and apple.activities()[-1]["event"] == "end")
    assert apple.alerts()[0]["aps"]["alert"] == {"loc-key": "HIDDEN_ANSWER"}
    assert "zanzibar" not in json.dumps([payload for _, payload in apple.sent])
    assert apple.activities()[-1]["content-state"]["hidden"] is True


async def test_one_that_was_seen_at_once_does_not_ring(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(push, "READ_S", 0.4)
    apple = FakeApple(suba, monkeypatch)
    await suba.start()
    await paired(suba)
    screen = Screen(suba)
    async with watched(suba, "ghost") as mac:
        await mac.call("POST", "/incognito", {"id": "ghost"})
        await mac.say("SAY seen", "ghost")
        await screen.answered()
        await suba.until(lambda: suba.suba.incognito.rooms["ghost"].notifier._tasks)
        await mac.call("PUT", "/shown", {"conversation": None})
        await suba.until(lambda: not suba.suba.incognito.rooms["ghost"].notifier._tasks)
    assert not apple.alerts()


async def test_one_that_is_on_a_screen_does_not_ring(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(push, "READ_S", 0.05)
    monkeypatch.setattr(push, "_SHOWN_S", 0.05)
    apple = FakeApple(suba, monkeypatch)
    await suba.start()
    await paired(suba)
    screen = Screen(suba)
    async with watched(suba, "ghost") as mac:
        await mac.call("POST", "/incognito", {"id": "ghost"})
        await mac.say("SAY seen", "ghost")
        await screen.answered()
        await asyncio.sleep(0.2)
        assert not apple.alerts()
        # Nothing says that it was read, but it was on the screen: it does not ring once the user has left.
        await mac.call("PUT", "/shown", {"conversation": None})
        await asyncio.sleep(0.2)
        assert not apple.alerts()
        await mac.say("SAY not seen", "ghost")
        await suba.until(apple.alerts)
        # Closed while it waits for the user to leave: nothing is left to ring about.
        await mac.call("PUT", "/shown", {"conversation": "ghost"})
        notifier = suba.suba.incognito.rooms["ghost"].notifier
        await mac.say("SAY closed", "ghost")
        await suba.until(lambda: notifier._tasks)
        await mac.call("DELETE", "/incognito/ghost")
        await suba.until(lambda: not notifier._tasks)
        assert len(apple.alerts()) == 1
