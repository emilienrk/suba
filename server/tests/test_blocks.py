"""What an agent shows and asks, and what the user answers."""

import asyncio
import json
from typing import Any

import pytest

from suba import asking, blocks

from .conftest import Harness
from .test_api import refused


def tool(name: str, /, **arguments: Any) -> str:
    return f"TOOL {name} {json.dumps(arguments)}"


async def block(suba: Harness, conversation: str = "main") -> dict[str, Any]:
    """The last block shown."""
    def last() -> dict[str, Any] | None:
        found = [block for message in suba.app.messages(conversation) for block in message.get("blocks", ())]
        return found[-1] if found else None
    found: dict[str, Any] = await suba.until(last)
    return found


@pytest.mark.parametrize("agent", ["claude", "agy", "opencode", "codex"])
async def test_a_question_answered_by_a_button(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    suba.app.say(tool("ask_user", question="Which colour?", options=["Red", "Blue"]))
    shown = await block(suba)
    assert (shown["type"], shown["open"], shown["text"]) == ("question", True, "Which colour?\n• Red\n• Blue")
    assert suba.app.answers()[0]["status"] == "running"
    await client.call("POST", f"/blocks/{shown['id']}", {"option": 1})
    assert (await suba.ends())["text"] == "Blue"
    closed = await block(suba)
    assert (closed["open"], closed["state"]) == (False, {"option": 1})
    await refused(client.call("POST", f"/blocks/{shown['id']}", {"option": 0}), "conflict", 409)
    await suba.exchange("next")
    assert "Which colour" not in suba.calls()[-1]["prompt"] and len(suba.app.messages()) == 4


async def test_a_question_stays_open_after_ten_minutes(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(asking, "WAIT_S", 0.2)
    await suba.start()
    client = await suba.client()
    assert "Nobody answered within 10 minutes" in await suba.exchange(tool("ask_user", question="Delete it?"))
    shown = await block(suba)
    assert shown["open"]
    await client.call("POST", f"/blocks/{shown['id']}", {"text": "yes, delete it"})
    assert (await suba.ends())["text"] == "ECHO yes, delete it"
    prompt = suba.calls()[-1]["prompt"]
    assert "Delete it?\n→ yes, delete it" in prompt and suba.app.messages()[2]["role"] == "user"


async def test_a_question_survives_a_restart(suba: Harness) -> None:
    await suba.start()
    suba.app.say(tool("ask_user", question="Go on?", options=["Yes"]))
    shown = await block(suba)
    await suba.restart()
    await suba.until(lambda: suba.app.answers()[0]["status"] == "interrupted")
    suba.service.answer_block(shown["id"], {"option": 0})
    assert (await suba.ends())["text"] == "ECHO Yes" and suba.calls()[-1]["session"]


async def test_stopping_closes_the_question(suba: Harness) -> None:
    await suba.start()
    suba.app.say(tool("ask_user", question="Go on?", options=["Yes"]))
    await block(suba)
    await suba.service.stop("main")
    await suba.ends("stopped")
    assert not (await block(suba))["open"]


async def test_a_message_ends_the_wait(suba: Harness) -> None:
    suba.mode("claude", "steer")  # reads the messages that come during its work
    suba.release("steer")
    await suba.start()
    suba.app.say(tool("ask_user", question="Which one?"))
    await block(suba)
    suba.app.say("forget it, do the other thing")
    answer = await suba.ends()
    assert "sent a message, which you will get now" in answer["text"] and "forget it" in answer["text"]
    assert not (await block(suba))["open"]


async def test_questions_of_two_conversations_do_not_mix(suba: Harness) -> None:
    await suba.start()
    for name in ("a", "b"):
        suba.app.say(tool("ask_user", question=f"For {name}?", options=[f"Yes {name}"]), conversation=name)
    shown = {name: await block(suba, name) for name in ("a", "b")}
    for name in ("b", "a"):
        suba.service.answer_block(shown[name]["id"], {"option": 0})
        assert (await suba.ends(conversation=name))["text"] == f"Yes {name}"


async def test_a_checked_item_comes_with_the_next_message(suba: Harness) -> None:
    await suba.start()
    assert (await suba.exchange(tool("show", type="checklist", title="Shopping", items=["Milk", "Bread"]))).startswith("Shown.")
    shown = await block(suba)
    for done in ([0], [1, 0], [1]):
        suba.service.answer_block(shown["id"], {"done": done})
    assert len(suba.calls()) == 1
    await suba.exchange("done")
    assert "Shopping\n[ ] Milk\n[x] Bread" in suba.calls()[-1]["prompt"] and (await block(suba))["open"]
    await suba.exchange("next")
    assert "Shopping" not in suba.calls()[-1]["prompt"]


@pytest.mark.parametrize("agent", ["claude", "codex"])
async def test_a_checked_item_is_not_lost_with_the_message_that_brought_it(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    await suba.exchange(tool("show", type="checklist", title="Shopping", items=["Milk", "Bread"]))
    suba.mode(agent, "steer")
    suba.app.say("first")
    await suba.works(2)
    suba.service.answer_block((await block(suba))["id"], {"done": [1]})
    second = suba.app.say("second")
    if agent == "claude":  # it never reads it
        await suba.until(lambda: suba.app.rows["messages"].get(second, {}).get("turn"))
        await suba.service.stop("main")
    else:  # it runs out of quota during its pause
        suba.mode(agent, "quota")
        suba.release("steer")
    await suba.ends("stopped" if agent == "claude" else "failed")
    suba.mode(agent, "ok")
    await suba.exchange("third")
    assert "User: second" in suba.calls()[-1]["prompt"] and "Shopping\n[ ] Milk\n[x] Bread" in suba.calls()[-1]["prompt"]


async def test_buttons_come_with_what_was_said_before_them(suba: Harness) -> None:
    await suba.start()
    for end in ("SAY", "SAY TITLE: Tidying"):
        suba.app.say(tool("show", type="buttons", options=["All", "Nothing"]) + f"\n{end}")
        answer = await suba.ends()
        assert answer["text"] == "Looking." and "text" not in [step.kind for step in suba.store.steps(answer["id"])]
    assert await suba.exchange(tool("show", type="buttons", options=["All"]) + "\nSAY Which one?") == "Which one?"


async def test_a_button_and_a_form_wake_the_agent(suba: Harness) -> None:
    await suba.start()
    await suba.exchange(tool("show", type="buttons", options=["Now", "Tonight"]))
    suba.service.answer_block((await block(suba))["id"], {"option": 1})
    assert (await suba.ends())["text"] == "ECHO Tonight"
    fields = [{"id": "who", "label": "Name", "required": True}, {"id": "size", "label": "Size", "type": "choice", "options": ["S", "M"]},
              {"id": "news", "label": "News", "type": "toggle"}, {"id": "n", "label": "Count", "type": "number"}]
    await suba.exchange(tool("show", type="form", title="Order", submit="Send", fields=fields))
    shown = await block(suba)
    for wrong in ({}, {"values": {}}, {"values": {"who": "A", "size": "XL"}}, {"values": {"who": "A", "x": 1}},
                  {"values": {"who": "A", "n": "3"}}, {"values": {"who": 3}}):
        with pytest.raises(ValueError):
            suba.service.answer_block(shown["id"], wrong)
    suba.service.answer_block(shown["id"], {"values": {"who": "Alex", "size": "M", "news": True}})
    await suba.ends()
    assert "Order\n- Name: Alex\n- Size: M\n- News: yes\n- Count: (empty)" in suba.calls()[-1]["prompt"]


async def test_a_secret_goes_to_the_file_and_nowhere_else(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await suba.exchange(tool("show", type="secret", name="NAS_PASSWORD", why="To mount the disk"))
    shown = await block(suba)
    answer = await client.call("POST", f"/blocks/{shown['id']}", {"value": "hunter2-hunter2"})
    assert answer["blocks"][0]["state"] == {"saved": True}
    await suba.ends()
    assert suba.calls()[-1]["env"]["NAS_PASSWORD"] == "hunter2-hunter2"
    assert [message["kind"] for message in suba.app.messages()] == ["chat", "chat", "event", "chat"]
    suba.store.checkpoint()
    for file in suba.paths.home.rglob("*"):
        if file.is_file() and file != suba.paths.env:
            assert b"hunter2-hunter2" not in file.read_bytes(), file
    assert "cannot be the name" in await suba.exchange(tool("show", type="secret", name="PATH"))


async def test_a_secret_next_to_buttons_waits_for_them(suba: Harness) -> None:
    await suba.start()
    suba.app.say("HOLD it")
    await suba.works()
    answer = suba.app.answers()[0]["id"]
    secret = suba.store.add_block(answer, "secret", blocks.check("secret", {"name": "KEY"}))
    buttons = suba.store.add_block(answer, "buttons", blocks.check("buttons", {"options": ["Tonight"]}))
    suba.release("it")
    await suba.ends()
    suba.service.answer_block(secret, {"value": "12345678"})
    assert len(suba.calls()) == 1
    suba.service.answer_block(buttons, {"option": 0})
    await suba.ends()
    assert "KEY: given" in suba.calls()[-1]["prompt"] and suba.calls()[-1]["env"]["KEY"] == "12345678"


async def test_an_album_and_a_chart(suba: Harness) -> None:
    await suba.start()
    picture = suba.paths.home / "a.png"
    picture.write_bytes(b"png")
    assert await suba.exchange(tool("show", type="album", files=[str(picture)], caption="Holidays")) == "Shown."
    message = suba.app.answers()[-1]
    assert message["blocks"][0]["data"]["files"] == [message["files"][0]["id"]]
    chart = {"type": "chart", "kind": "bar", "unit": "GB", "x": ["Mon", "Tue"], "series": [{"name": "Disk", "values": [1, 2.5]}]}
    assert await suba.exchange(tool("show", **chart)) == "Shown."
    assert (await block(suba))["text"] == "Disk: Mon: 1 GB, Tue: 2.5 GB"


@pytest.mark.parametrize(("arguments", "problem"), [
    ({"type": "map"}, "unknown type 'map'"), ({"type": "question", "question": "x"}, "unknown type"), ({}, "unknown type ''"),
    ({"type": "buttons", "options": []}, "at least one"), ({"type": "buttons", "options": ["x"] * 9}, "8 at most"),
    ({"type": "checklist"}, "items"), ({"type": "checklist", "items": ["x"], "colour": "red"}, "unknown key colour"),
    ({"type": "chart", "kind": "bar", "x": ["a"], "series": [{"name": "s", "values": [1, 2]}]}, "as many values as x"),
    ({"type": "form", "fields": [{"id": "a", "label": "A", "type": "choice"}]}, "options go with"),
    ({"type": "form", "fields": [{"id": "a", "label": "A", "type": "colour"}]}, "expected one of"),
    ({"type": "album", "files": ["relative.png"]}, "not absolute")])
async def test_a_wrong_block_is_explained_to_the_agent(suba: Harness, arguments: dict[str, Any], problem: str) -> None:
    await suba.start()
    assert problem in await suba.exchange(tool("show", **arguments))
    assert not suba.app.answers()[-1]["blocks"]


async def test_the_iphone_as_a_tool(suba: Harness) -> None:
    await suba.start(phone=1)
    ask = tool("iphone", action="add_reminder", title="Call Alex", start="2026-12-23T18:00")
    assert "none is paired" in await suba.exchange(ask)
    client = await suba.client()
    for number, (answer, expected) in enumerate((({"result": {"id": 3}}, "Done. The iPhone answered: {'id': 3}"),
                                                ({"refused": True}, "The user refused."), ({"error": "no list"}, "could not do it: no list"))):
        suba.app.say(ask)
        shown = await suba.until(lambda number=number: next(
            (one for message in suba.app.answers() for one in message["blocks"] if one["open"]), None))
        assert shown["data"]["title"] == "Call Alex" and shown["type"] == "phone"
        await client.call("POST", f"/blocks/{shown['id']}", answer)
        assert expected in (await suba.ends())["text"]
    assert "iphone" in (suba.paths.agent("assistant") / "AGENTS.md").read_text()
    suba.store._db.execute("UPDATE agents SET phone = 0")
    assert "unknown tool" in await suba.exchange(ask)
    await asyncio.sleep(0)


@pytest.mark.parametrize(("data", "problem"), [
    ({"action": "add_reminder", "title": "Pills", "start": "2027-01-04T20:00", "repeat": "FREQ=DAILY"}, ""),
    ({"action": "add_reminder", "title": "Bins", "start": "2027-01-04", "repeat": "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH;UNTIL=20271231"}, ""),
    ({"action": "change_reminder", "id": "r", "title": "Pills", "repeat": "none"}, ""),
    ({"action": "complete_reminder", "id": "r", "title": "Pills"}, ""),
    ({"action": "add_reminder", "title": "Pills", "repeat": "FREQ=DAILY"}, "give start too"),
    ({"action": "add_reminder", "title": "Pills", "start": "2027-01-04", "repeat": "every day"}, "expected a rule"),
    ({"action": "add_reminder", "title": "Pills", "start": "2027-01-04", "repeat": "FREQ=DAILY;COUNT=3"}, "expected a rule"),
    ({"action": "add_reminder", "title": "Pills", "start": "2027-01-04", "repeat": "FREQ=DAILY;FREQ=WEEKLY"}, "expected a rule"),
    ({"action": "add_event", "title": "Gym", "start": "2027-01-04", "repeat": "FREQ=DAILY"}, "only for add_reminder"),
    ({"action": "delete_reminder", "id": "r"}, "the id and the title"), ({"action": "complete_reminder", "title": "Pills"}, "the id and the title"),
    ({"action": "change_reminder", "id": "r", "title": "Pills"}, "give what changes")])
def test_what_is_asked_of_the_reminders(data: dict[str, str], problem: str) -> None:
    if not problem:
        assert blocks.check("phone", data) == {**blocks.check("phone", {"action": "location"}), **data}
        return
    with pytest.raises(ValueError, match=problem):
        blocks.check("phone", data)


@pytest.mark.parametrize(("given", "kept"), [
    ("RRULE:FREQ=WEEKLY;BYDAY=MO;INTERVAL=2", "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO"), ("freq=daily;", "FREQ=DAILY"),
    ("FREQ=DAILY;UNTIL=20271231T225959Z", "FREQ=DAILY;UNTIL=20271231"), ("none", "")])
def test_a_rule_written_otherwise(given: str, kept: str) -> None:
    data = {"action": "add_reminder", "title": "Pills", "start": "2027-01-04", "repeat": given}
    assert blocks.check("phone", data)["repeat"] == kept
