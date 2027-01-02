"""The server itself: its memory, its quotas, the logins of its CLIs, its updates and its archive."""

import asyncio
import io
import json
import sqlite3
import tarfile
import time
from pathlib import Path
from typing import Any

import pytest

from suba import login, quotas, review, updates
from suba.store import Agent
from suba.turn import Turn
from suba.usage import Window

from . import trial
from .client import Client
from .conftest import Harness
from .test_api import refused


@pytest.fixture(autouse=True)
def quick(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(login, "QUIET_S", 0.1)


# ── memory ──


def typed(suba: Harness, count: int = 8, size: int = 400, conversation: str = "main") -> None:
    """A quiet conversation, long enough to be read again."""
    if suba.store.conversation(conversation) is None:
        suba.store.add_conversation(conversation, "assistant", "Title")
    for number in range(count):
        name = f"{conversation}-{suba.store.revision}"
        suba.store.receive(name, conversation, f"Pixel {number} " + "x" * size)
        suba.store._db.execute("UPDATE messages SET status = 'done' WHERE id = ?", (name,))
    suba.store._db.execute("UPDATE conversations SET active_at = ?", (time.time() - review.QUIET_S - 1,))


def proposes(suba: Harness, *changes: dict[str, Any]) -> None:
    (suba.fakes / "review.json").write_text(json.dumps(changes))


def change(after: str, before: str = "", quote: str = "Pixel 0", position: int = 1) -> dict[str, Any]:
    return {"file": "MEMORY.md", "before": before, "after": after, "evidence": [{"id": str(position), "quote": quote}]}


async def test_a_quiet_conversation_is_read_again(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await suba.exchange("hello", conversation="other")
    suba.store.add_conversation("main", "assistant", "Title")
    suba.store.receive("shared", "main", "", shared="not my words" * 50)
    suba.store._db.execute("UPDATE messages SET status = 'done' WHERE id = 'shared'")
    typed(suba)
    memory = suba.paths.workspace / "MEMORY.md"
    memory.write_text("old\n")
    proposes(suba, change("Cat: Pixel", "old", position=2))
    await suba.suba.admin._review.run(time.time())
    call = suba.calls()[-1]
    assert "not my words" not in call["prompt"] and "Pixel 7" in call["prompt"]
    assert "--permission-mode dontAsk --tools Read " in " ".join(call["args"]) and call["session"] is None
    assert memory.read_text() == "Cat: Pixel\n" and "main" not in suba.engine.workers
    view = await client.call("GET", "/memory")
    facts = {file["name"]: file["facts"] for file in view["files"]}
    assert facts["MEMORY.md"] == [{"text": "Cat: Pixel", "quotes": "“Pixel 0”"}]
    calls = len(suba.calls())
    typed(suba)
    await suba.suba.admin._review.run(time.time())
    assert len(suba.calls()) == calls + 1  # after each discussion
    await suba.suba.admin._review.run(time.time())
    assert len(suba.calls()) == calls + 1 and "Pixel 7" in json.loads(suba.calls()[-1]["prompt"].split("\n\n")[-1])["earlier"]
    memory.write_text("Cat: Pixel\nKeep this.\n")
    undone = await client.call("POST", f"/memory/changes/{view['changes'][0]['id']}/undo")
    assert memory.read_text() == "old\nKeep this.\n" and undone["changes"] == []
    await refused(client.call("POST", "/memory/changes/nope/undo"), "conflict", 409)


@pytest.mark.parametrize(("count", "size", "locked"), [(1, 0, 0), (8, 400, 1)])
async def test_what_is_not_read_again(suba: Harness, count: int, size: int, locked: int) -> None:
    await suba.start()
    typed(suba, count, size)
    suba.store._db.execute("UPDATE messages SET text = 'ok merci' WHERE length(text) < 10")
    suba.store._db.execute("UPDATE conversations SET locked = ?", (locked,))
    await suba.suba.admin._review.run(time.time())
    assert not suba.calls()


async def test_a_review_that_fails_gives_up_after_three_times(suba: Harness) -> None:
    await suba.start()
    typed(suba)
    (suba.fakes / "review.json").write_text("nonsense")
    for expected in (1, 2, 3, 3):
        await suba.suba.admin._review.run(time.time())
        await suba.suba.admin._review.run(time.time())  # not before six hours
        assert len(suba.calls()) == expected
        progress = json.loads(suba.store._db.execute("SELECT review FROM conversations").fetchone()[0])
        if "after" in progress:
            suba.store.set_review("main", {**progress, "after": 0})
    assert progress["through"] == 8


async def own_memory(suba: Harness, **rights: object) -> Client:
    """An agent that only writes in its own memory, with a quiet conversation."""
    await suba.start(memory_write=0, own_memory=1, **rights)
    client = await suba.client()
    await suba.exchange("hello", conversation="other")
    (suba.paths.workspace / "MEMORY.md").write_text("Server: Nova\n")
    typed(suba)
    return client


@pytest.mark.parametrize("reads", [True, False])
async def test_the_review_writes_where_the_agent_may(suba: Harness, reads: bool) -> None:
    client = await own_memory(suba, memory=reads)
    own = {**change("Bench: 80 kg"), "file": "OWN_MEMORY.md"}
    proposes(suba, change("Cat: Pixel"), own)
    await suba.suba.admin._review.run(time.time())
    assert ("Server: Nova" in suba.calls()[-1]["prompt"]) == reads
    assert (suba.paths.workspace / "MEMORY.md").read_text() == "Server: Nova\n"
    view = await client.call("GET", "/memory")
    assert view["changes"] == [] and [file["name"] for file in view["files"]] == ["USER.md", "MEMORY.md"]
    mine, = view["agents"]
    assert mine["id"] == "assistant" and mine["files"][0]["facts"][-1] == {"text": "Bench: 80 kg", "quotes": "“Pixel 0”"}
    undone = await client.call("POST", f"/memory/changes/{mine['changes'][0]['id']}/undo")
    assert undone["agents"][0]["changes"] == [] and "80 kg" not in undone["agents"][0]["files"][0]["text"]


async def test_no_review_without_a_memory_to_write_in(suba: Harness) -> None:
    await own_memory(suba)
    suba.store.update_agent("assistant", {"own_memory": False})
    calls = len(suba.calls())
    await suba.suba.admin._review.run(time.time())
    assert len(suba.calls()) == calls


async def test_a_right_withdrawn_during_the_review(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    typed(suba)
    proposes(suba, change("Cat: Pixel"))
    ask = suba.engine.ask

    async def withdraw(prompt: str, agent: Agent, *, light: bool) -> Turn:
        turn = await ask(prompt, agent, light=light)
        suba.store.update_agent("assistant", {"memory_write": False, "own_memory": True})
        return turn

    monkeypatch.setattr(suba.engine, "ask", withdraw)
    await suba.suba.admin._review.run(time.time())
    assert "Pixel" not in (suba.paths.workspace / "MEMORY.md").read_text()
    proposes(suba, {**change("Cat: Pixel"), "file": "OWN_MEMORY.md"})
    await suba.suba.admin._review.run(time.time())
    assert "Cat: Pixel" in (suba.paths.agent("assistant") / "OWN_MEMORY.md").read_text()


async def test_the_memory_of_an_agent_goes_with_it(suba: Harness) -> None:
    client = await own_memory(suba)
    await client.call("POST", "/agents", {"name": "Coach", "memory": False, "own_memory": True})
    view = await client.call("PATCH", "/memory", {"agent": "coach", "file": "OWN_MEMORY.md", "text": "Bench: 80 kg"})
    assert [(one["id"], one["files"][0]["text"]) for one in view["agents"]] == [
        ("assistant", "Nothing yet.\n"), ("coach", "Bench: 80 kg\n")]
    for body, code, status in (({"agent": "coach", "file": "MEMORY.md", "text": "x"}, "invalid", 400),
                               ({"file": "OWN_MEMORY.md", "text": "x"}, "invalid", 400),
                               ({"agent": "nobody", "file": "OWN_MEMORY.md", "text": "x"}, "not_found", 404),
                               ({"agent": "coach", "file": "OWN_MEMORY.md", "text": "x" * 8001}, "too_large", 413)):
        await refused(client.call("PATCH", "/memory", body), code, status)
    content = (await client.http.get("/export")).content
    with tarfile.open(fileobj=io.BytesIO(content)) as archive:
        assert "suba/agents/coach/OWN_MEMORY.md" in archive.getnames()
    kept = {"date": "", "file": "OWN_MEMORY.md", "before": "", "after": "x", "quotes": "",
            "position": 0}
    for agent in ("coach", None):
        suba.store.add_memory_change(agent, "done", kept)
    await client.call("DELETE", "/agents/coach")
    assert not suba.paths.agent("coach").exists()
    assert not suba.store.memory_changes("coach", "done") and len(suba.store.memory_changes(None, "done")) == 1


async def test_the_user_writes_the_memory(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await suba.exchange("hello")
    await client.call("PATCH", "/memory", {"file": "USER.md", "text": "Alex likes tea"})
    await suba.exchange("again")
    assert "Alex likes tea" in suba.calls()[-1]["prompt"]
    await refused(client.call("PATCH", "/memory", {"file": "SOUL.md", "text": "x"}), "invalid", 400)
    await refused(client.call("PATCH", "/memory", {"file": "USER.md", "text": "x" * 3000}), "too_large", 413)


# ── quotas ──


async def test_quotas(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await suba.exchange("hello")  # Claude only says it during a turn
    assert (await client.call("GET", "/usage"))["refreshing"]
    await suba.until(lambda: suba.store.setting("quotas"))
    usage = await client.call("GET", "/usage")
    found = {one["name"]: one for one in usage["backends"]}
    assert not usage["refreshing"] and abs(found["claude"]["at"] - time.time()) < 60
    assert found["claude"]["windows"] == [{"label": "5 h", "used": 42.0, "resets_at": 1893456000}]
    assert found["agy"]["windows"] == [{"label": "Gemini: weekly", "used": 27.0, "resets_at": None}]
    assert found["opencode"]["windows"] == [{"label": "Go · week", "used": 35.0, "resets_at": 1893456000.0}]
    assert [window["used"] for window in found["codex"]["windows"]] == [68.0, 0.0]


async def test_quotas_that_take_their_time(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    client = await suba.client()
    ready, calls = asyncio.Event(), []

    async def usage(reported: object) -> list[Window]:
        calls.append(reported)
        await ready.wait()
        raise RuntimeError("no such window")

    monkeypatch.setattr(suba.engine.backends["claude"], "usage", usage)
    for _ in range(3):
        assert (await client.call("GET", "/usage"))["refreshing"]
    await suba.until(lambda: calls)
    monkeypatch.setattr(quotas, "_FRESH_S", 0)
    assert (await client.call("GET", "/usage"))["refreshing"] and len(calls) == 1
    monkeypatch.setattr(quotas, "_FRESH_S", 60)
    ready.set()
    await suba.until(lambda: not suba.suba.admin._quotas._refreshing)
    found = await client.call("GET", "/usage")
    windows = {one["name"]: one["windows"] for one in found["backends"]}
    assert not found["refreshing"] and windows["claude"] == [] and windows["agy"]  # the others are not lost
    monkeypatch.setattr(suba.store, "set_setting", lambda *_: 1 / 0)
    monkeypatch.setattr(quotas, "_FRESH_S", 0)
    assert (await client.call("GET", "/usage"))["refreshing"]
    await suba.until(lambda: not suba.suba.admin._quotas._refreshing)


# ── logins ──


@pytest.mark.parametrize(("agent", "link"), [
    ("claude", "https://login.example/a?b_c=d_e"), ("agy", "https://login.example/agy")])
async def test_a_login_with_a_code_from_the_page(suba: Harness, agent: str, link: str) -> None:
    suba.mode(agent, "logged-out")
    await suba.start()
    client = await suba.client()
    await refused(client.call("POST", f"/backends/{agent}/login/code", {"code": "x"}), "conflict", 409)
    view = await client.call("POST", f"/backends/{agent}/login", {})
    assert view == {"status": "waiting", "problem": "", "link": link, "code": "", "takes_code": True}
    await client.call("POST", f"/backends/{agent}/login/code", {"code": "wrong"})
    await suba.until(lambda: suba.suba.admin.login(agent)["status"] == "failed")
    assert "wasn't accepted" in (await client.call("GET", f"/backends/{agent}/login"))["problem"]
    await client.call("POST", f"/backends/{agent}/login", {})
    await client.call("POST", f"/backends/{agent}/login/code", {"code": " good#code "})
    await suba.until(lambda: suba.suba.admin.login(agent)["status"] == "done")


@pytest.mark.parametrize(("agent", "account", "code"), [
    ("codex", None, "6VSI-GCVPT"), ("opencode", "GitHub Copilot", "F421-CE83")])
async def test_a_login_with_a_code_for_the_page(suba: Harness, agent: str, account: str | None, code: str) -> None:
    suba.mode(agent, "logged-out")
    await suba.start()
    client = await suba.client()
    view = await client.call("POST", f"/backends/{agent}/login", {"account": account})
    assert (view["code"], view["takes_code"], view["status"]) == (code, False, "waiting")
    (suba.fakes / "approved").touch()
    await suba.until(lambda: suba.suba.admin.login(agent)["status"] == "done")


async def test_a_login_that_is_cancelled_or_impossible(suba: Harness) -> None:
    suba.mode("claude", "logged-out")
    suba.mode("opencode", "old")
    await suba.start()
    client = await suba.client()
    await client.call("POST", "/backends/claude/login", {})
    process = suba.suba.admin._logins["claude"]
    await client.call("DELETE", "/backends/claude/login")
    assert process.over
    await refused(client.call("GET", "/backends/claude/login"), "not_found", 404)
    assert "too old" in (await client.call("POST", "/backends/opencode/login", {}))["problem"]
    await refused(client.call("POST", "/backends/gpt/login", {}), "not_found", 404)
    await refused(client.call("POST", "/backends/codex/login", {"account": "x"}), "invalid", 400)


# ── updates ──


async def test_updates_of_the_clis(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(updates, "_CLI_TIMEOUT_S", 0.5)
    suba.mode("claude", "updated")
    suba.mode("opencode", "old")
    suba.mode("codex", "update-waits")
    await suba.start()
    text = await suba.suba.admin._updates.nightly()
    found = {one["name"]: one for one in suba.suba.admin._updates.view()["results"]}
    assert (found["claude"]["before"], found["claude"]["after"], found["claude"]["problem"]) == ("2.1.351", "2.1.352", "")
    assert "your tool `task`" in suba.calls()[0]["prompt"] and found["opencode"]["problem"] == "outdated"
    assert found["codex"]["problem"] == "failed" and text.startswith("codex") and "opencode" not in text
    (suba.fakes / "claude-updated").unlink()
    suba.mode("claude", "updated-odd")
    assert "claude 2.1.351 → 2.1.352: broken. It sent events" in await suba.suba.admin._updates.nightly()
    (suba.fakes / "claude-updated").unlink()
    suba.mode("claude", "updated-no-tool")
    assert "claude 2.1.351 → 2.1.352: broken. No tool call" in await suba.suba.admin._updates.nightly()
    suba.suba.admin.run_task("updates")
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    message = await suba.until(lambda: next((row for row in suba.app.rows["messages"].values() if row["error"]), None))
    assert message["error"].startswith("codex") and suba.app.rows["tasks"]["updates"]["last"]["result"] == "failed"


@pytest.mark.parametrize(("broken", "touched"), [(False, True), (True, True), (False, False)])
async def test_the_update_of_suba(suba: Harness, monkeypatch: pytest.MonkeyPatch, broken: bool, touched: bool) -> None:
    commands: list[str] = []

    async def capture(command: list[str], *_: object, **__: object) -> tuple[int, str]:
        line = " ".join(command)
        commands.append(line)
        if "rev-parse" in line:
            return 0, "new" if any("pull" in earlier for earlier in commands) else "old"
        if "diff --quiet" in line:
            assert line.endswith(str(Path(updates.__file__).parents[2]))
            return int(touched), ""
        return (1, "no module named x") if broken and " -c " in line else (0, "")

    await suba.start()
    monkeypatch.setattr(updates, "capture", capture)
    monkeypatch.setenv("INVOCATION_ID", "x")
    for backend in suba.engine.backends.values():
        monkeypatch.setattr(backend.settings, "enabled", False)
    client = await suba.client()
    await client.call("POST", "/update")
    await suba.until(lambda: commands and not suba.suba.admin._updates.running)
    await suba.until(lambda: any("restart suba.service" in line for line in commands) or broken or not touched)
    status = (await client.call("GET", "/status"))["update"]
    assert status["results"][0]["problem"] == ("failed" if broken else "")
    assert any("reset --keep old" in line for line in commands) is broken
    restarts = touched and not broken
    assert status["steps"][-1] == "suba" and status["step"] == ("restarting" if restarts else "")
    again = updates.Updates(suba.engine, suba.paths).view()  # after a restart, what was done is still known
    assert again["results"] == status["results"] and again["at"] and again["step"] == ""
    assert any("restart" in line for line in commands) is (touched and not broken)


@pytest.mark.parametrize("fails", [False, True])
async def test_the_trial_server_leaves_the_repository_alone(suba: Harness, monkeypatch: pytest.MonkeyPatch, fails: bool) -> None:
    async def capture(command: list[str], *_: object, **__: object) -> tuple[int, str]:
        raise AssertionError(command)

    monkeypatch.setattr(updates, "capture", capture)
    monkeypatch.setattr(trial, "UPDATE_S", 0)
    monkeypatch.setattr(updates.Updates, "_update_suba", None)  # put back after the test
    trial.pretend_to_update(suba.fakes)
    await suba.start()
    if fails:
        suba.mode("suba", "update-fails\n")
    client = await suba.client()
    await client.call("POST", "/update")

    async def over() -> dict[str, Any]:
        while (view := (await client.call("GET", "/status"))["update"])["running"] or not view["results"]:
            await asyncio.sleep(0.01)
        return view["results"][-1]
    result = await asyncio.wait_for(over(), 10)
    assert (result["name"], result["problem"]) == ("suba", "failed" if fails else "")
    assert (result["before"] == result["after"]) is fails


# ── status and archive ──


async def test_status_and_export(suba: Harness) -> None:
    suba.configure("TOKEN=very-secret-value\n")
    await suba.start()
    client = await suba.client()
    await suba.exchange("zanzibar")
    task = suba.suba.admin._scheduler.add("Car", "@ondemand", prompt="Traffic")
    status = await client.call("GET", "/status")
    assert status["version"] and status["database"] > 0 and status["free"] > 0 and status["files"] == 0
    content = (await client.http.get("/export")).content
    with tarfile.open(fileobj=io.BytesIO(content)) as archive:
        names = archive.getnames()
        database = archive.extractfile("suba/data.db").read()  # type: ignore[union-attr]
    assert {"suba/data.db", "suba/config.yaml", "suba/workspace/USER.md", "suba/agents/assistant/SOUL.md"} <= set(names)
    assert not any(".env" in name for name in names)
    copy = suba.home / "copy.db"
    copy.write_bytes(database)
    saved = sqlite3.connect(copy)
    assert saved.execute("SELECT text FROM messages ORDER BY n").fetchone()[0] == "zanzibar"
    assert saved.execute("SELECT schedule, next_run FROM tasks WHERE id = ?", (task.id,)).fetchone() == ("@ondemand", None)
    saved.close()
