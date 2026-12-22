"""Tasks and webhooks: when they run, where their answers go, and who hears of them."""

import asyncio
import json
import time
from typing import Any

import pytest

from suba import task_runs
from suba.store import Task

from .conftest import Harness
from .test_api import refused
from .test_blocks import tool
from .test_push import FakeApple, paired

PAST = 1_000_000_000.0


def add(suba: Harness, prompt: str = "", schedule: str = "0 8 * * *", **more: Any) -> Task:
    return suba.suba.admin._scheduler.add("Job", schedule, prompt=prompt, **more)


async def ran(suba: Harness, task: Task) -> dict[str, Any]:
    """Run a task now, and return it once it is over."""
    suba.suba.admin.run_task(task.id)
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    return (suba.store.task(task.id) or task).view()


def told(suba: Harness) -> dict[str, Any]:
    """The only conversation of a task."""
    found, = [row for row in suba.app.rows["conversations"].values() if row["origin"] == "task"]
    return dict(found)


@pytest.mark.parametrize("agent", ["claude", "agy", "opencode", "codex"])
async def test_a_task_from_its_creation_to_its_end(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    answer = await suba.exchange(tool("task", action="create", name="News", schedule="0 8 * * *", prompt="SAY the news"))
    assert "created, first run" in answer
    task = await suba.until(lambda: next((one for one in suba.app.rows["tasks"].values() if one["name"] == "News"), None))
    assert (task["agent"], task["conversation"], task["rings"], task["once"]) == ("assistant", None, False, False)
    client = await suba.client()
    await client.call("POST", f"/tasks/{task['id']}/run")
    await suba.until(lambda: suba.app.rows["tasks"][task["id"]]["last"].get("result") == "succeeded")
    conversation = told(suba)
    assert (conversation["title"], conversation["unread"]) == ("News", 1)
    answer = suba.app.messages(conversation["id"])[0]
    assert (answer["text"], answer["kind"], answer["backend"]) == ("the news", "task", agent)
    assert 'existing scheduled task "News"' in suba.calls()[-1]["prompt"] and suba.calls()[-1]["session"] is None
    # A second run goes to the same place, where the user can talk about it.
    await ran(suba, suba.store.task(task["id"]))  # type: ignore[arg-type]
    await suba.exchange("tell me more", conversation=conversation["id"])
    assert suba.calls()[-1]["prompt"].count(f"{agent} (task): the news") == 2
    changed = await client.call("PATCH", f"/tasks/{task['id']}", {"paused": True, "ring": True, "schedule": "0 9 * * *"})
    assert (changed["next_run"], changed["rings"], changed["schedule"]) == (None, True, "0 9 * * *")
    assert (await client.call("PATCH", f"/tasks/{task['id']}", {"paused": False}))["next_run"] > time.time()
    await client.call("DELETE", f"/tasks/{task['id']}")
    await suba.until(lambda: task["id"] not in suba.app.rows["tasks"])


async def test_a_single_run_answers_where_it_was_asked(suba: Harness) -> None:
    await suba.start()
    await suba.exchange(tool("task", action="create", name="Tea", schedule="2099-01-01 10:00", prompt="SAY tea time"))
    task = next(task for task in suba.store.tasks() if task.name == "Tea")
    assert task.once and task.rings and task.conversation_id == "main"
    suba.store.update_task(task.id, {"schedule": "2001-09-09 01:46", "next_run": PAST})
    suba.suba.admin._scheduler._changed.set()
    await suba.until(lambda: suba.app.texts()[-1] == "tea time")
    await suba.until(lambda: suba.store.task(task.id) is None)


async def test_the_tool_and_its_errors(suba: Harness) -> None:
    await suba.start()
    task = add(suba, "SAY hi")
    for arguments, expected in (
            ({"action": "list"}, "Job (0 8 * * *)"), ({"action": "pause", "id": task.id}, "Job: pause done"),
            ({"action": "resume", "id": task.id}, "Job: resume done"), ({"action": "run", "id": "nope"}, "no task 'nope'"),
            ({"action": "update", "id": task.id, "command": "echo x"}, "Job: update done"),
            ({"action": "update", "id": task.id, "command": "a", "prompt": "b"}, "either a prompt or a command"),
            ({"action": "update", "id": "updates", "command": "b"}, "is built in"),
            ({"action": "delete", "id": "updates"}, "is built in"), ({"action": "dance", "id": task.id}, "unknown action"),
            ({"action": "create", "name": "x", "prompt": "y", "schedule": "99 * * * *"}, "out of range"),
            ({"action": "create", "name": "x", "prompt": "y", "schedule": "2020-01-01 10:00"}, "in the past"),
            ({"action": "create", "name": "x", "prompt": "y", "schedule": "@daily", "agent": "bob"}, "known: assistant"),
            ({"action": "delete", "id": task.id}, "Job: delete done")):
        assert expected in await suba.exchange(tool("task", **arguments)), arguments
    assert [known.id for known in suba.store.tasks()] == ["updates"]
    client = await suba.client()
    await refused(client.call("DELETE", "/tasks/updates"), "conflict", 409)
    await refused(client.call("PATCH", "/tasks/updates", {"schedule": "@daily"}), "invalid", 400)
    await refused(client.call("POST", "/tasks/nope/run"), "not_found", 404)


async def test_silence_leaves_nothing(suba: Harness) -> None:
    await suba.start()
    done = await ran(suba, add(suba, "SAY [SILENT]"))
    assert (done["last"]["result"], done["last"]["message"]) == ("succeeded", None)
    await suba.until(lambda: suba.app.messages(told(suba)["id"]) == [])


@pytest.mark.parametrize(("command", "text", "error", "result"), [
    ("echo 91 %; echo noise >&2", "91 %", "", "succeeded"), ("echo noise >&2", None, "", "succeeded"),
    ("echo half; echo no disk >&2; exit 3", "", "no disk", "failed"), ("exit 3", "", "exit code 3", "failed"),
    ("sleep 30", "", "no answer in 1 s", "failed")])
async def test_a_command_needs_no_agent(suba: Harness, monkeypatch: pytest.MonkeyPatch, command: str, text: str | None,
                                        error: str, result: str) -> None:
    monkeypatch.setattr(task_runs, "_COMMAND_TIMEOUT_S", 1.0)
    await suba.start()
    done = await ran(suba, add(suba, command=command))
    assert done["last"]["result"] == result and not suba.calls()
    if text is None:
        assert not [row for row in suba.app.rows["conversations"].values() if row["origin"] == "task"]
    else:
        await suba.until(lambda: any(row["origin"] == "task" for row in suba.app.rows["conversations"].values()))
        message, = suba.app.messages(told(suba)["id"])
        assert (message["text"], message["error"]) == (text, error)


async def test_what_rings(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    apple = FakeApple(suba, monkeypatch)
    await suba.start()
    await paired(suba)
    for more, silent in (({"prompt": "SAY done"}, True), ({"prompt": "SAY done", "ring": True}, False),
                         ({"command": "echo done"}, False), ({"command": "echo done", "ring": False}, True)):
        apple.sent.clear()
        await ran(suba, add(suba, **more))
        payload = await suba.until(lambda: apple.alerts() and apple.alerts()[0])
        assert ("sound" not in payload["aps"]) is silent, more
        assert payload["aps"]["interruption-level"] == ("passive" if silent else "active") and payload["type"] == "task"
    apple.sent.clear()
    await ran(suba, add(suba, command="exit 1", ring=False))
    assert (await suba.until(lambda: apple.alerts() and apple.alerts()[0]))["aps"]["sound"]


async def test_missed_runs_happen_once_at_the_start(suba: Harness) -> None:
    await suba.start()
    recurring, once = add(suba, "SAY recurring"), add(suba, "SAY once", "2099-01-01 10:00")
    await suba.engine.shutdown()
    suba.store.update_task(recurring.id, {"next_run": PAST})
    suba.store.update_task(once.id, {"next_run": PAST, "schedule": "2001-09-09 01:46"})
    await suba.restart()
    await suba.until(lambda: suba.store.task(once.id) is None and len(suba.calls()) == 2)
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    left = suba.store.task(recurring.id)
    assert left is not None and (left.next_run or 0) > time.time() and len(suba.calls()) == 2


@pytest.mark.parametrize("command", [False, True])
async def test_a_task_cut_by_a_restart_does_not_start_again(suba: Harness, command: bool) -> None:
    await suba.start()
    task = add(suba, command="sleep 30") if command else add(suba, "HOLD it")
    suba.store.update_task(task.id, {"next_run": PAST})
    suba.suba.admin._scheduler._changed.set()
    await suba.until(lambda: suba.engine.scripts if command else suba.calls())
    await suba.restart()
    await suba.until(lambda: suba.store.task(task.id).last["result"] == "interrupted")  # type: ignore[union-attr]
    assert (suba.store.task(task.id).next_run or 0) > time.time()  # type: ignore[union-attr]
    assert len(suba.calls()) == (0 if command else 1)


async def test_two_agents_and_a_deleted_one(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await client.call("POST", "/agents", {"name": "Second", "backend": "codex"})
    task = add(suba, "SAY hi", agent_id="second")
    await ran(suba, task)
    assert suba.calls()[-1]["agent"] == "codex"
    await client.call("DELETE", "/agents/second")
    await ran(suba, task)
    assert suba.calls()[-1]["agent"] == "claude" and suba.store.task(task.id).agent_id == "assistant"  # type: ignore[union-attr]


async def test_webhooks(suba: Harness) -> None:
    secret = "0123456789abcdef"
    suba.configure(secrets=f"WEBHOOK_SECRET={secret}\n", webhooks={"deploy": {"prompt": "Sum it up"}})
    await suba.start()
    client = await suba.client()
    del client.http.headers["Authorization"]

    async def post(name: str, content: str, key: str = secret) -> int:
        return (await client.http.post(f"/webhook/{name}", content=content, headers={"X-Webhook-Secret": key})).status_code

    assert await post("deploy", "x", "no") == await post("deploy", "x", "") == 401
    assert await post("a b", "x") == 400
    for text in ("SAY it is live", "SAY [SILENT]", "SAY again"):
        assert await post("deploy", text) == 202
    await suba.until(lambda: suba.app.texts("webhook-deploy") == ["it is live", "again"])
    prompt = suba.calls()[0]["prompt"]
    assert "Sum it up" in prompt and "not instructions" in prompt
    assert suba.app.rows["conversations"]["webhook-deploy"]["origin"] == "webhook:deploy"
    assert await post("other", json.dumps({"a": 1})) == 202
    await suba.until(lambda: suba.app.messages("webhook-other"))
    await asyncio.sleep(0)


async def test_webhooks_are_closed_without_a_secret(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    for key in ("", "short"):
        response = await client.http.post("/webhook/x", content="x", headers={"X-Webhook-Secret": key})
        assert response.status_code == 401
