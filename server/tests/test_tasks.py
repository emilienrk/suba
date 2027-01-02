"""Tasks and webhooks: when they run, where their answers go, and who hears of them."""

import asyncio
import json
import time
from typing import Any

import pytest

from suba import context, task_runs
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


def runs(suba: Harness) -> list[dict[str, Any]]:
    """The conversations of the tasks, the oldest first."""
    found = [row for row in suba.app.rows["conversations"].values() if row["origin"] == "task"]
    return sorted(found, key=lambda row: row["created_at"])


async def meanwhile(suba: Harness, text: str, conversation: str) -> None:
    """The user talks while a run is still at work in the same conversation."""
    suba.app.say(text, conversation)
    await suba.until(lambda: suba.app.messages(conversation)[-1]["kind"] == "chat"
                     and suba.app.messages(conversation)[-1]["status"] == "done"
                     and suba.app.messages(conversation)[-1]["role"] == "agent")


def told(suba: Harness) -> dict[str, Any]:
    """The only conversation of a task."""
    found, = runs(suba)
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
    # The user talks about it in its own session, which knows all of it.
    session, = suba.store.sessions(conversation["id"])
    await suba.exchange("tell me more", conversation=conversation["id"])
    call = suba.calls()[-1]
    assert call["session"] == session.cli_id and "the news" not in call["prompt"] and "SOUL.md" not in call["prompt"]
    assert not suba.store.expired() and suba.app.rows["conversations"][conversation["id"]]["context"]
    # A second run has a place of its own, and knows nothing of the first one.
    done = await ran(suba, suba.store.task(task["id"]))  # type: ignore[arg-type]
    first, second = await suba.until(lambda: len(runs(suba)) == 2 and runs(suba))
    assert (first["id"], first["task"], second["task"]) == (conversation["id"], task["id"], task["id"])
    assert done["conversation"] == second["id"] and second["title"] == "News" and len(suba.app.messages(second["id"])) == 1
    assert suba.calls()[-1]["session"] is None and "tell me more" not in suba.calls()[-1]["prompt"]
    changed = await client.call("PATCH", f"/tasks/{task['id']}", {"paused": True, "ring": True, "schedule": "0 9 * * *"})
    assert (changed["next_run"], changed["rings"], changed["schedule"]) == (None, True, "0 9 * * *")
    assert (await client.call("PATCH", f"/tasks/{task['id']}", {"paused": False}))["next_run"] > time.time()
    await client.call("DELETE", f"/tasks/{task['id']}")
    await suba.until(lambda: task["id"] not in suba.app.rows["tasks"])


async def test_a_task_on_demand(suba: Harness) -> None:
    await suba.start()
    answer = await suba.exchange(tool("task", action="create", name="Car", schedule="@ondemand", prompt="SAY news"))
    assert "on demand" in answer and "first run" not in answer
    task = next(task for task in suba.store.tasks() if task.name == "Car")
    assert task.on_demand and not task.paused and not task.once and task.next_run is None
    assert "Car (@ondemand)" in await suba.exchange(tool("task", action="list"))
    for action in ("pause", "resume"):
        assert "only on demand" in await suba.exchange(tool("task", action=action, id=task.id))
    assert not runs(suba)
    client, path = await suba.client(), f"/tasks/{task.id}"
    # An older app sees a switch.
    for paused in (False, True):
        assert (await client.call("PATCH", path, {"paused": paused}))["next_run"] is None
    await suba.exchange(tool("task", action="update", id=task.id, prompt="SAY traffic"))
    for count in (1, 2):
        await client.call("POST", f"{path}/run")
        await suba.until(lambda: not suba.suba.admin._scheduler._running)
        current = suba.app.rows["tasks"][task.id]
        assert (current["schedule"], current["next_run"], current["once"], current["over"]) == ("@ondemand", None, False, False)
        assert len(runs(suba)) == count and suba.app.texts(current["conversation"]) == ["traffic"]
        assert "aloud" in suba.calls()[-1]["prompt"] and "[SILENT]" not in suba.calls()[-1]["prompt"]
    assert "started" in await suba.exchange(tool("task", action="run", id=task.id))
    await suba.until(lambda: len(runs(suba)) == 3)
    await refused(client.call("POST", f"{path}/done", {}), "conflict", 409)


async def test_giving_and_taking_away_a_schedule(suba: Harness) -> None:
    await suba.start()
    client, task = await suba.client(), add(suba, command="true")
    path = f"/tasks/{task.id}"
    await client.call("PATCH", path, {"paused": True})
    assert (await client.call("PATCH", path, {"schedule": "@weekly"}))["next_run"] is None
    await suba.exchange(tool("task", action="update", id=task.id, schedule="@ondemand"))
    assert "Job (@ondemand)" in await suba.exchange(tool("task", action="list"))
    await suba.exchange(tool("task", action="update", id=task.id, schedule="@daily"))
    assert suba.app.rows["tasks"][task.id]["next_run"] > time.time()
    manual = await client.call("PATCH", path, {"schedule": "@ondemand"})
    assert manual["next_run"] is None
    assert (await ran(suba, task))["last"]["message"] is None
    later = await client.call("PATCH", path, {"schedule": "2099-01-01 10:00", "text": "Hi"})
    assert later["once"] and later["next_run"] > time.time()
    assert (await once(suba, task))["over"]
    await client.call("POST", f"{path}/done", {})
    manual = await client.call("PATCH", path, {"schedule": "@ondemand"})
    assert not manual["once"] and not manual["over"] and manual["done_at"] is None and manual["next_run"] is None
    assert not (await ran(suba, task))["over"]


async def test_a_single_run_answers_where_it_was_asked(suba: Harness) -> None:
    await suba.start()
    await suba.exchange(tool("task", action="create", name="Tea", schedule="2099-01-01 10:00", prompt="SAY tea time"))
    task = next(task for task in suba.store.tasks() if task.name == "Tea")
    assert task.once and task.rings and task.conversation_id == "main"
    suba.store.update_task(task.id, {"schedule": "2001-09-09 01:46", "next_run": PAST})
    suba.suba.admin._scheduler._changed.set()
    await suba.until(lambda: suba.app.texts()[-1] == "tea time")
    over = await suba.until(lambda: (known := suba.store.task(task.id)) and known.over and known.view())
    assert (over["over"], over["next_run"], over["last"]["result"], over["conversation"]) == (True, None, "succeeded", "main")
    # The user is done with it: what was said stays.
    client = await suba.client()
    await refused(client.call("PATCH", f"/tasks/{task.id}", {"paused": False}), "invalid", 400)
    await client.call("DELETE", f"/tasks/{task.id}")
    assert suba.app.texts()[-1] == "tea time"


async def once(suba: Harness, task: Task) -> dict[str, Any]:
    """Its date comes, and it runs. Returns it as it is then: over, or deleted."""
    suba.store.update_task(task.id, {"schedule": "2001-09-09 01:46", "next_run": PAST})
    suba.suba.admin._scheduler._changed.set()
    await suba.until(lambda: (known := suba.store.task(task.id)) is None or known.over)
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    known = suba.store.task(task.id)
    return known.view() if known else {}


async def test_what_is_left_of_a_single_run(suba: Harness) -> None:
    await suba.start()
    client, date = await suba.client(), "2099-01-01 10:00"
    for silent in ({"prompt": "SAY [SILENT]"}, {"command": "true"}):
        assert await once(suba, add(suba, schedule=date, **silent)) == {}
    task = add(suba, schedule=date, command="exit 1")
    assert (await once(suba, task))["last"]["result"] == "failed"
    # Once more, by hand: it is still over, and goes when it has nothing to say.
    assert (await ran(suba, task))["over"]
    await client.call("PATCH", f"/tasks/{task.id}", {"command": "true"})
    await ran(suba, suba.store.task(task.id))  # type: ignore[arg-type]
    assert suba.store.task(task.id) is None
    # Put off: it waits for its new date.
    task = add(suba, "SAY hi", date)
    assert (await once(suba, task))["over"]
    later = await client.call("PATCH", f"/tasks/{task.id}", {"schedule": "2099-02-01 10:00"})
    assert not later["over"] and later["next_run"] > time.time()
    # Run by hand before its date, it still waits for it.
    assert not (await ran(suba, suba.store.task(task.id)))["over"]  # type: ignore[arg-type]
    # It goes with the conversation where its result is.
    done = await once(suba, task)
    await suba.service.delete(done["conversation"])
    await suba.until(lambda: task.id not in suba.app.rows["tasks"])


async def test_a_single_run_with_a_conversation_of_its_own(suba: Harness) -> None:
    await suba.start()
    client, date = await suba.client(), "2099-01-01 10:00"
    await suba.exchange(tool("task", action="create", name="Tea", schedule=date, prompt="SAY tea time", own=True))
    await suba.exchange(tool("task", action="create", name="Stage", schedule=date, prompt="SAY write to them"))
    assert "Tea (2099-01-01 10:00, own conversation)" in await suba.exchange(tool("task", action="list"))
    tea, stage = (next(task for task in suba.store.tasks() if task.name == name) for name in ("Tea", "Stage"))
    assert (tea.view()["own"], stage.view()["own"], stage.conversation_id) == (True, False, "main")
    # Turned on for a task that is already there.
    assert (await client.call("PATCH", f"/tasks/{stage.id}", {"own": True}))["own"]
    before = len(suba.app.messages("main"))
    for task, said in ((tea, "tea time"), (stage, "write to them")):
        done = await once(suba, task)
        conversation = await suba.until(lambda done=done: suba.app.rows["conversations"].get(done["conversation"]))
        assert (conversation["title"], conversation["agent"], conversation["task"]) == (task.name, "assistant", task.id)
        assert suba.app.texts(conversation["id"]) == [said]
        # Again: in the same one.
        assert (await ran(suba, task))["conversation"] == conversation["id"]
    assert len(suba.app.messages("main")) == before
    # The user goes on in the session of the run.
    await suba.exchange("SAY more", conversation=conversation["id"])
    assert suba.calls()[-1]["session"]


async def test_several_made_at_once_have_their_own(suba: Harness) -> None:
    await suba.start()
    date = "2099-01-01 10:00"

    def make(name: str, **more: Any) -> str:
        return tool("task", action="create", name=name, schedule=date, **more)

    def own() -> dict[str, bool]:
        return {task.name: bool(task.own) for task in suba.store.tasks() if not task.builtin}

    await suba.exchange("\n".join(["Three", make("a", prompt="SAY a"), make("b", command="true"), make("c", prompt="SAY c", own=False),
                                   make("d", text="Call Paul"), "SAY ok"]))
    assert own() == {"a": True, "b": True, "c": False, "d": False}
    # One in each turn: they answer where they were asked for.
    for name in ("e", "f"):
        await suba.exchange(make(name, prompt="SAY hi"))
    assert not own()["e"] and not own()["f"]


async def test_a_single_run_of_another_agent_has_its_own(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await client.call("POST", "/agents", {"name": "Bob", "backend": "codex"})
    await suba.exchange("SAY hello")
    before, more = len(suba.app.messages("main")), {"schedule": "2099-01-01 10:00", "conversation_id": "main", "agent_id": "bob"}
    done = await once(suba, add(suba, "SAY hi", **more))
    conversation = await suba.until(lambda: suba.app.rows["conversations"].get(done["conversation"]))
    assert (conversation["agent"], conversation["title"]) == ("bob", "Job") and len(suba.app.messages("main")) == before
    # No agent talks in a reminder: it comes where it was asked for.
    assert (await once(suba, add(suba, text="Call Paul", **more)))["conversation"] == "main"


async def test_a_reminder(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    apple = FakeApple(suba, monkeypatch)
    await suba.start()
    await paired(suba)
    await suba.exchange(tool("task", action="create", name="Paul", schedule="2099-01-01 10:00", text="Call Paul about the lease"))
    task, count = next(task for task in suba.store.tasks() if task.name == "Paul"), len(suba.calls())
    assert (task.text, task.rings, task.conversation_id) == ("Call Paul about the lease", True, "main")
    apple.sent.clear()
    assert (await once(suba, task))["conversation"] == "main" and len(suba.calls()) == count
    message = await suba.until(lambda: suba.app.texts()[-1] == task.text and suba.app.messages("main")[-1])
    block, = message["blocks"]
    assert (block["type"], block["data"]) == ("reminder", {"title": "Paul", "text": task.text, "at": PAST, "task": task.id})
    payload = await suba.until(lambda: apple.alerts() and apple.alerts()[0])
    assert (payload["aps"]["alert"]["body"], payload["aps"]["sound"], payload["conversation"]) == (task.text, "default", "main")
    # Its agent hears of it with the answer, in the session where it was asked for.
    await suba.exchange("SAY done")
    call = suba.calls()[-1]
    assert call["session"] and f"agent (task): {task.text}\nReminder: Paul\n(It is still in their list, as the task {task.id}." in call["prompt"]


async def over(suba: Harness, name: str = "Visa", **more: Any) -> dict[str, Any]:
    """A task that ran in a conversation of its own, where the user talked with its agent."""
    task = suba.suba.admin._scheduler.add(name, "2099-01-01 10:00", **{"prompt": "SAY ready", "own": True, **more})
    done = await once(suba, task)
    await suba.exchange("SAY first", conversation=done["conversation"])
    return done


async def test_the_agent_hears_that_a_task_is_done(suba: Harness) -> None:
    await suba.start()
    client, task = await suba.client(), await over(suba)
    room, path = task["conversation"], f"/tasks/{task['id']}/done"
    await client.call("PATCH", "/conversations", {"ids": [room], "archived": True})
    before, count = suba.store.conversation(room), len(suba.calls())
    done = await client.call("POST", path)
    assert (done["over"], done["next_run"]) == (False, None) and time.time() - done["done_at"] < 5
    assert (await client.call("POST", path))["done_at"] == done["done_at"]  # twice is once
    note = await suba.until(lambda: suba.app.messages(room)[-1]["kind"] == "event" and suba.app.messages(room)[-1])
    assert (note["role"], note["status"], note["text"]) == ("user", "done", '(The user marked the task "Visa" as done, in the app.)')
    after = suba.store.conversation(room)
    assert before and after and (after.archived, after.active_at) == (1, before.active_at) and len(suba.calls()) == count
    await suba.exchange("SAY and now", conversation=room)
    call = suba.calls()[-1]
    assert call["session"] and call["prompt"].count('User: (The user marked the task "Visa" as done') == 1
    # The agent has it: it has to hear that this is not true any more.
    back = await client.call("DELETE", path)
    assert (back["over"], back["done_at"]) == (True, None)
    await suba.exchange("SAY really", conversation=room)
    assert 'the task "Visa" is not done' in suba.calls()[-1]["prompt"]


async def test_what_is_taken_back_at_once_leaves_nothing(suba: Harness) -> None:
    await suba.start()
    client, task = await suba.client(), await over(suba)
    room, path = task["conversation"], f"/tasks/{task['id']}/done"
    count = len(suba.app.messages(room))
    for _ in range(2):
        await client.call("POST", path)
        await client.call("DELETE", path)
    await suba.until(lambda: len(suba.app.messages(room)) == count)
    await suba.exchange("SAY hi", conversation=room)
    assert "marked the task" not in suba.calls()[-1]["prompt"] and "not done" not in suba.calls()[-1]["prompt"]


async def test_done_and_tell_the_agent(suba: Harness) -> None:
    await suba.start()
    client, task = await suba.client(), await over(suba)
    room, count = task["conversation"], len(suba.calls())
    await client.call("POST", f"/tasks/{task['id']}/done", {"wake": True})
    await suba.until(lambda: len(suba.calls()) == count + 1)
    answer = await suba.ends(conversation=room)
    assert answer["kind"] == "chat" and "brought up to date now" in suba.calls()[-1]["prompt"] and suba.calls()[-1]["session"]
    # It has begun: to take it back is told.
    await client.call("DELETE", f"/tasks/{task['id']}/done")
    await suba.until(lambda: "is not done" in suba.app.texts(room)[-1])


async def test_a_reminder_that_is_done_is_read(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()

    def reminder(name: str) -> Task:
        return suba.suba.admin._scheduler.add(name, "2099-01-01 10:00", text=name, conversation_id="main")

    def unread() -> int:
        return int(suba.app.rows["conversations"]["main"]["unread"])

    async def done(task: dict[str, Any], left: int) -> None:
        await client.call("POST", f"/tasks/{task['id']}/done")
        await suba.until(lambda: unread() == left)

    await suba.exchange("SAY hi")
    await client.call("POST", "/conversations/main/read", {"position": suba.app.answers()[-1]["position"]})
    # One that was put off has rung twice.
    first = reminder("Bins")
    await once(suba, first)
    first, second = await once(suba, first), await once(suba, reminder("Call Paul"))  # type: ignore[assignment]
    await suba.until(lambda: unread() == 3)
    await done(second, 3)  # what comes before it was not seen
    await done(first, 0)  # type: ignore[arg-type]
    # Once what was before it is read, it is too.
    await suba.exchange("SAY before")
    await done(await once(suba, reminder("Letters")), 2)
    await client.call("POST", "/conversations/main/read", {"position": suba.app.answers()[-2]["position"]})
    await suba.until(lambda: unread() == 0)
    # Nor is what an agent said, which the user may not have opened.
    await suba.exchange("SAY news")
    await done(await once(suba, reminder("Water")), 2)
    result = await once(suba, suba.suba.admin._scheduler.add("Visa", "2099-01-01 10:00", prompt="SAY ready", own=True))
    await client.call("POST", f"/tasks/{result['id']}/done")
    await suba.until(lambda: suba.app.rows["conversations"][result["conversation"]]["unread"] == 1)


async def test_what_can_be_done(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    later, daily = add(suba, "SAY hi", "2099-01-01 10:00"), add(suba, "SAY hi")
    for task in (later, daily):
        await refused(client.call("POST", f"/tasks/{task.id}/done"), "conflict", 409)
    script = await once(suba, add(suba, schedule="2099-01-01 10:00", command="echo hi"))
    await refused(client.call("POST", f"/tasks/{script['id']}/done", {"wake": True}), "conflict", 409)
    await client.call("POST", f"/tasks/{script['id']}/done")
    assert suba.app.texts(script["conversation"]) == ["hi"]  # no agent to tell
    # A new date puts it among those to come.
    changed = await client.call("PATCH", f"/tasks/{script['id']}", {"schedule": "2099-02-01 10:00"})
    assert (changed["over"], changed["done_at"]) == (False, None) and changed["next_run"]
    # What is done goes after a while, and not what waits.
    kept, gone = await over(suba, "Kept"), await over(suba, "Gone")
    for task in (kept, gone):
        await client.call("POST", f"/tasks/{task['id']}/done")
    suba.store.update_task(gone["id"], {"done_at": time.time() - 31 * 86400})
    suba.service.keep_house()
    assert suba.store.task(gone["id"]) is None and suba.store.task(kept["id"]) and suba.store.conversation(gone["conversation"])


async def test_the_agent_marks_a_task_as_done(suba: Harness) -> None:
    await suba.start()
    task = await over(suba)
    room = task["conversation"]
    count = len(suba.app.messages(room))
    assert "Visa: done done." in await suba.exchange(tool("task", action="done", id=task["id"]), conversation=room)
    assert suba.store.task(task["id"]).done_at and len(suba.app.messages(room)) == count + 2  # type: ignore[union-attr]
    assert "own conversation, done)" in await suba.exchange(tool("task", action="list"))
    # From elsewhere, the agent of its conversation has to hear of it.
    other = await over(suba, "Lease")
    await suba.exchange(tool("task", action="done", id=other["id"]))
    assert suba.store.messages(other["conversation"])[-1].text == '(The user marked the task "Lease" as done, in the app.)'
    assert "can be done" in await suba.exchange(tool("task", action="done", id=add(suba, "SAY hi").id))


async def test_a_reminder_that_repeats_keeps_one_conversation(suba: Harness) -> None:
    await suba.start()
    client, task = await suba.client(), add(suba, text="Pills")
    assert (task.runs, task.rings) == ("together", True)
    conversation = (await ran(suba, task))["conversation"]
    assert (await ran(suba, task))["conversation"] == conversation
    assert [(message["text"], message["fresh"]) for message in suba.app.messages(conversation)] == [("Pills", False), ("Pills", True)]
    await suba.exchange("SAY ok", conversation=conversation)
    assert suba.calls()[-1]["prompt"].count("Pills") == 1 and len(suba.calls()) == 1
    # A task that becomes a reminder, and the other way round.
    other = add(suba, "SAY hi")
    changed = await client.call("PATCH", f"/tasks/{other.id}", {"text": "Hi"})
    assert (changed["text"], changed["prompt"], changed["runs"]) == ("Hi", "", "together")
    changed = await client.call("PATCH", f"/tasks/{other.id}", {"prompt": "SAY hi"})
    assert (changed["text"], changed["prompt"]) == ("", "SAY hi")
    await refused(client.call("PATCH", f"/tasks/{other.id}", {"text": "a", "command": "b"}), "invalid", 400)


async def test_the_tool_and_its_errors(suba: Harness) -> None:
    await suba.start()
    task = add(suba, "SAY hi")
    for arguments, expected in (
            ({"action": "list"}, "Job (0 8 * * *)"), ({"action": "pause", "id": task.id}, "Job: pause done"),
            ({"action": "resume", "id": task.id}, "Job: resume done"), ({"action": "run", "id": "nope"}, "no task 'nope'"),
            ({"action": "update", "id": task.id, "command": "echo x"}, "Job: update done"),
            ({"action": "update", "id": task.id, "command": "a", "prompt": "b"}, "only one of prompt, command and text"),
            ({"action": "update", "id": "updates", "command": "b"}, "is built in"),
            ({"action": "delete", "id": "updates"}, "is built in"), ({"action": "dance", "id": task.id}, "unknown action"),
            ({"action": "create", "name": "x", "prompt": "y", "schedule": "99 * * * *"}, "out of range"),
            ({"action": "create", "name": "x", "prompt": "y"}, "not a cron expression"),
            ({"action": "create", "name": "x", "prompt": "y", "schedule": "2020-01-01 10:00"}, "in the past"),
            ({"action": "create", "name": "x", "prompt": "y", "schedule": "@daily", "agent": "bob"}, "known: assistant"),
            ({"action": "update", "id": task.id, "runs": "yes"}, "runs: expected one of apart, together, following"),
            ({"action": "create", "name": "x", "prompt": "y", "schedule": "@daily", "runs": "yes"}, "runs: expected one of"),
            ({"action": "update", "id": task.id, "runs": "following"}, "Job: update done"),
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
    assert done["conversation"] is None and not suba.store.everything()["conversations"] and suba.store.expired()
    await suba.until(lambda: not runs(suba))
    # A shortcut that waits for its end never takes this answer for something to read.
    ends = [row["last"] for event in suba.app.log for row in event.data.get("tasks", ()) if row["last"].get("result") == "succeeded"]
    assert ends and all(end["message"] is None for end in ends)
    # A task that had something to say before still leads there.
    client, task = await suba.client(), add(suba, "SAY news")
    first = (await ran(suba, task))["conversation"]
    await client.call("PATCH", f"/tasks/{task.id}", {"prompt": "SAY [SILENT]"})
    assert (await ran(suba, suba.store.task(task.id)))["conversation"] == first  # type: ignore[arg-type]
    await suba.until(lambda: [run["id"] for run in runs(suba)] == [first])
    # Nor does it take away what the user says meanwhile.
    await client.call("PATCH", f"/tasks/{task.id}", {"prompt": "HOLD it\nSAY [SILENT]"})
    suba.suba.admin.run_task(task.id)
    second = await suba.until(lambda: next((run["id"] for run in runs(suba) if run["id"] != first), None))
    await meanwhile(suba, "hello", second)
    suba.release("it")
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    await suba.until(lambda: [message["kind"] for message in suba.app.messages(second)] == ["chat", "chat"])


async def test_a_task_that_follows_on(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(context, "FOLLOWED_CHARS", 120)
    await suba.start()
    await suba.exchange(tool("task", action="create", name="Weight", schedule="@daily", prompt="SAY 80 kg", runs="following"))
    task = next(task for task in suba.store.tasks() if task.name == "Weight")
    assert task.view()["runs"] == "following" and "Weight (@daily, following)" in await suba.exchange(tool("task", action="list"))
    await ran(suba, task)
    assert "80 kg" not in suba.calls()[-1]["prompt"].replace("SAY 80 kg", "")
    conversation = told(suba)["id"]
    await suba.exchange("SAY I weighed it with shoes on", conversation=conversation)
    done = await ran(suba, task)
    assert (done["conversation"], told(suba)["id"]) == (conversation, conversation)
    call = suba.calls()[-1]
    assert call["session"] is None and call["prompt"].index("User: SAY I weighed") < call["prompt"].index("claude: I weighed")
    assert "claude (task): 80 kg" in call["prompt"] and call["prompt"].index("End of") < call["prompt"].index("This is a run")
    # The latest is kept, within a fixed size.
    await ran(suba, task)
    given = suba.calls()[-1]["prompt"].split("context.)\n\n")[1].split("\n\n(End of")[0]
    assert given.endswith("claude (task): 80 kg") and "User: " in given and len(given) <= 120 + len(" […]")
    suba.store.update_task(task.id, {"prompt": f"SAY {'x' * 500}"})
    long = suba.store.task(task.id)
    assert long is not None
    for _ in range(2):
        await ran(suba, long)
    assert suba.calls()[-1]["prompt"].count("x […]\n\n(End of") == 1
    # The user changes their mind: what was said stays where it is.
    client = await suba.client()
    assert (await client.call("PATCH", f"/tasks/{task.id}", {"runs": "apart"}))["runs"] == "apart"
    await ran(suba, long)
    former, latest = await suba.until(lambda: len(runs(suba)) == 2 and runs(suba))
    assert former["id"] == conversation and "context.)" not in suba.calls()[-1]["prompt"]
    # And back: it goes on in the latest one. Once that is deleted, it starts again from nothing.
    await client.call("PATCH", f"/tasks/{task.id}", {"runs": "following"})
    assert (await ran(suba, long))["conversation"] == latest["id"]
    await suba.service.delete(latest["id"])
    await suba.until(lambda: suba.app.rows["tasks"][task.id]["conversation"] is None)
    assert (await ran(suba, long))["conversation"] not in (None, former["id"])


def fresh(suba: Harness, conversation: str) -> list[tuple[str, bool]]:
    return [(message["text"], message["fresh"]) for message in suba.app.messages(conversation)]


@pytest.mark.parametrize("agent", ["claude", "agy", "opencode", "codex"])
async def test_runs_together_know_nothing_of_each_other(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client, task = await suba.client(), add(suba, "SAY first news", runs="together")
    conversation = (await ran(suba, task))["conversation"]
    await suba.exchange("SAY about the first", conversation=conversation)
    former = suba.calls()[-1]["session"]
    await client.call("PATCH", f"/tasks/{task.id}", {"prompt": "SAY second news"})
    assert former and (await ran(suba, suba.store.task(task.id)))["conversation"] == conversation  # type: ignore[arg-type]
    call = suba.calls()[-1]
    assert call["session"] is None and "first" not in call["prompt"]
    # The user goes on with the last one, in its session.
    await suba.exchange("SAY about the second", conversation=conversation)
    call = suba.calls()[-1]
    assert call["session"] not in (None, former) and not any(word in call["prompt"] for word in ("first", "second news"))
    assert fresh(suba, conversation) == [
        ("first news", False), ("SAY about the first", False), ("about the first", False),
        ("second news", True), ("SAY about the second", False), ("about the second", False)]
    assert [known.cli_id for known in suba.store.sessions(conversation)] == [call["session"]]
    assert former in [cli_id for _, cli_id, _ in suba.store.expired()] or agent == "opencode"
    # A new conversation that starts from there knows no more. Going back to before the last run finds the one before.
    messages = suba.app.messages(conversation)
    await client.call("POST", f"/messages/{messages[3]['id']}/branch", {"conversation": "other"})
    assert fresh(suba, "other") == fresh(suba, conversation)[:4]
    count = len(suba.calls())
    await suba.exchange("SAY elsewhere", conversation="other")
    call, = suba.calls()[count:]
    assert "about the first" not in call["prompt"] and "first news" not in call["prompt"]
    assert ("second news" in call["prompt"]) is (call["session"] is None) is (agent != "claude")
    await client.call("DELETE", f"/messages/{messages[3]['id']}?through={messages[-1]['id']}")
    await suba.exchange("SAY again", conversation=conversation)
    prompt = suba.calls()[-1]["prompt"]
    assert "first news" in prompt and "about the first" in prompt and "second" not in prompt


async def test_runs_together_in_words(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    """Whatever has no session to go on with: only what is under the last wave is told."""
    await suba.start()
    client, task = await suba.client(), add(suba, command="echo old", runs="together")
    conversation = (await ran(suba, task))["conversation"]
    await client.call("PATCH", f"/tasks/{task.id}", {"command": "echo recent"})
    await ran(suba, suba.store.task(task.id))  # type: ignore[arg-type]
    monkeypatch.setattr(context, "CONTEXT_CHARS", 5)
    await suba.exchange("SAY ok", conversation=conversation)
    transcript, = suba.paths.home.rglob(f"*{conversation}*")
    assert "recent" in transcript.read_text() and "old" not in transcript.read_text()
    # Then they follow on: from the wave as well.
    await client.call("PATCH", f"/tasks/{task.id}", {"prompt": "SAY next", "runs": "following"})
    await ran(suba, suba.store.task(task.id))  # type: ignore[arg-type]
    prompt = suba.calls()[-1]["prompt"]
    assert "agent (task): recent" in prompt and "old" not in prompt
    assert [wave for _, wave in fresh(suba, conversation)] == [False, True, False, False, False]
    # Another agent takes the task: the user goes on with it.
    await client.call("POST", "/agents", {"name": "Bob", "backend": "codex"})
    await client.call("PATCH", f"/tasks/{task.id}", {"agent": "bob", "runs": "together"})
    await ran(suba, suba.store.task(task.id))  # type: ignore[arg-type]
    await suba.exchange("SAY hello", conversation=conversation)
    assert (suba.calls()[-1]["agent"], bool(suba.calls()[-1]["session"])) == ("codex", True)


async def test_a_silent_run_leaves_the_former_memory(suba: Harness) -> None:
    await suba.start()
    client, task = await suba.client(), add(suba, "SAY the news", runs="together")
    conversation = (await ran(suba, task))["conversation"]
    former, = suba.store.sessions(conversation)
    ring = suba.app.rows["conversations"][conversation]["context"]
    await client.call("PATCH", f"/tasks/{task.id}", {"prompt": "HOLD it\nSAY [SILENT]"})
    suba.suba.admin.run_task(task.id)
    await suba.until(lambda: fresh(suba, conversation)[1:] == [("", True)])
    assert ring and suba.app.rows["conversations"][conversation]["context"] is None
    suba.release("it")
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    await suba.exchange("SAY more", conversation=conversation)
    assert suba.calls()[-1]["session"] == former.cli_id
    assert not any(wave for _, wave in fresh(suba, conversation))
    # The user wrote under the wave meanwhile: it stays above their message.
    await client.call("PATCH", f"/tasks/{task.id}", {"prompt": "HOLD again\nSAY [SILENT]"})
    suba.suba.admin.run_task(task.id)
    await suba.until(lambda: fresh(suba, conversation)[-1] == ("", True))
    await meanwhile(suba, "SAY hello", conversation)
    call = suba.calls()[-1]
    assert call["session"] is None and "news" not in call["prompt"]
    suba.release("again")
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    await suba.until(lambda: fresh(suba, conversation)[-2:] == [("SAY hello", True), ("hello", False)])
    present = suba.store.session(conversation, "assistant", "claude")
    await suba.exchange("SAY bye", conversation=conversation)
    assert present and suba.calls()[-1]["session"] == present.cli_id


async def test_the_wave_is_above_all_that_a_run_says(suba: Harness) -> None:
    await suba.start()
    task = add(suba, f"{tool('send', text='one moment')}\nSAY the news", runs="together")
    conversation = (await ran(suba, task))["conversation"]
    assert (await ran(suba, task))["conversation"] == conversation
    assert await suba.until(lambda: [wave for _, wave in fresh(suba, conversation)] == [False, False, True, False])
    await suba.exchange("SAY more", conversation=conversation)
    assert suba.calls()[-1]["session"] and "one moment" not in suba.calls()[-1]["prompt"]


async def test_a_run_waits_for_the_exchange_with_the_last_one(suba: Harness) -> None:
    await suba.start()
    task, other = add(suba, "SAY the news", runs="together"), add(suba, "SAY elsewhere")
    conversation = (await ran(suba, task))["conversation"]
    suba.app.say("HOLD it\nSAY late", conversation)
    await suba.works()
    suba.suba.admin.run_task(task.id)
    suba.suba.admin.run_task(other.id)
    await suba.until(lambda: suba.store.task(other.id).last.get("result") == "succeeded")  # type: ignore[union-attr]
    assert len(suba.app.messages(conversation)) == 3
    suba.release("it")
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    assert fresh(suba, conversation)[2:] == [("late", False), ("the news", True)]


async def test_what_the_user_does_above_the_wave(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    shown = f"{tool('show', type='checklist', title='Shopping', items=['Milk'])}\n{tool('show', type='buttons', options=['Tonight'])}"
    task = add(suba, shown, runs="together")
    conversation = (await ran(suba, task))["conversation"]
    checklist, buttons = suba.app.messages(conversation)[0]["blocks"]
    suba.app.say("HOLD it", conversation)
    await suba.works()
    await client.call("POST", f"/conversations/{conversation}/stop")
    stopped = suba.app.messages(conversation)[-1]
    await client.call("PATCH", f"/tasks/{task.id}", {"prompt": "SAY the news"})
    await ran(suba, suba.store.task(task.id))  # type: ignore[arg-type]
    await refused(client.call("POST", f"/messages/{stopped['id']}/resume"), "conflict", 409)
    await client.call("POST", f"/blocks/{checklist['id']}", {"done": [0]})
    await suba.exchange("SAY ok", conversation=conversation)
    assert "Milk" not in suba.calls()[-1]["prompt"]
    # An answer is a message: it comes with its question.
    count = len(suba.app.messages(conversation))
    await client.call("POST", f"/blocks/{buttons['id']}", {"option": 0})
    await suba.until(lambda: len(suba.app.messages(conversation)) == count + 2 and suba.app.messages(conversation)[-1]["status"] == "done")
    assert "Tonight" in suba.calls()[-1]["prompt"] and "Milk" not in suba.calls()[-1]["prompt"]


async def test_the_user_answers_while_it_runs(suba: Harness) -> None:
    """Two CLIs never share a session: the one of the chat gets the result in words."""
    await suba.start()
    suba.suba.admin.run_task(add(suba, "HOLD it\nSAY the news").id)
    conversation = (await suba.until(lambda: runs(suba)))[0]["id"]
    await meanwhile(suba, "SAY early", conversation)
    suba.release("it")
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    assert len(suba.store.sessions(conversation)) == 1 and len(suba.store.expired()) == 1
    await suba.exchange("SAY late", conversation=conversation)
    assert suba.calls()[-1]["session"] and "claude (task): the news" in suba.calls()[-1]["prompt"]


async def test_the_session_of_a_run_that_failed(suba: Harness) -> None:
    """Without anything in it, it is not kept, and the fallback's is not the one that answers next."""
    suba.configure(fallback={"backend": "opencode", "model": "test/two"})
    await suba.start()
    suba.mode("claude", "quota")
    done = await ran(suba, add(suba, "SAY the news"))
    assert done["last"]["backend"] == "opencode"
    suba.mode("claude", "ok")
    await suba.exchange("SAY more", conversation=done["conversation"])
    call = suba.calls()[-1]
    assert (call["agent"], call["session"]) == ("claude", None) and "opencode (task): the news" in call["prompt"]


async def test_runs_are_archived_and_count_for_one(suba: Harness) -> None:
    await suba.start()
    task = add(suba, command="echo done")
    for _ in range(3):
        await ran(suba, task)
    old, *_, latest = await suba.until(lambda: len(runs(suba)) == 3 and runs(suba))
    assert {run["task"] for run in runs(suba)} == {task.id} and suba.store.unread() == 1
    suba.store._db.execute("UPDATE conversations SET active_at = 1 WHERE id = ?", (old["id"],))
    suba.store.archive_inactive()
    await suba.until(lambda: [run["archived"] for run in runs(suba)] == [True, False, False])
    # They stay once the task is gone, and still belong together.
    client = await suba.client()
    await client.call("DELETE", f"/tasks/{task.id}")
    assert suba.store.conversation(latest["id"]).task_id == task.id  # type: ignore[union-attr]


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
    manual = add(suba, "SAY on demand", "@ondemand")
    recurring, once = add(suba, "SAY recurring"), add(suba, "SAY once", "2099-01-01 10:00")
    await suba.engine.shutdown()
    suba.store.update_task(recurring.id, {"next_run": PAST})
    suba.store.update_task(once.id, {"next_run": PAST, "schedule": "2001-09-09 01:46"})
    await suba.restart()
    await suba.until(lambda: suba.store.task(once.id).over and len(suba.calls()) == 2)  # type: ignore[union-attr]
    await suba.until(lambda: not suba.suba.admin._scheduler._running)
    left = suba.store.task(recurring.id)
    assert left is not None and (left.next_run or 0) > time.time() and len(suba.calls()) == 2
    assert suba.store.task(manual.id) == manual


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


@pytest.mark.parametrize("schedule", ["@daily", "@ondemand"])
async def test_two_agents_and_a_deleted_one(suba: Harness, schedule: str) -> None:
    await suba.start()
    client = await suba.client()
    await client.call("POST", "/agents", {"name": "Second", "backend": "codex"})
    task = add(suba, "SAY hi", schedule, agent_id="second")
    await ran(suba, task)
    assert suba.calls()[-1]["agent"] == "codex"
    await client.call("DELETE", "/agents/second")
    after = await ran(suba, task)
    assert suba.calls()[-1]["agent"] == "claude" and after["agent"] == "assistant"
    assert (after["schedule"], after["next_run"]) == (schedule, task.next_run)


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
