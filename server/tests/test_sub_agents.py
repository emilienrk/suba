"""An agent that gives missions to sub-agents: itself, in other conversations, whose results wake it once."""

import asyncio
import json
import subprocess
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest

from suba import asking, comeback, db, engine, reports
from suba.service import ModelChoices, Refused
from suba.store import Store
from suba.usage import Window

from .conftest import Harness

LIVE = pytest.mark.parametrize("backend", ["claude", "codex", "agy", "opencode"])


def ask(action: str, **more: object) -> str:
    return f"TOOL delegate {json.dumps({'action': action, **more})}"


def subs(suba: Harness) -> dict[str, str]:
    """The ids of the sub-agents, by title."""
    return {one["title"]: one["id"] for one in suba.app.rows["conversations"].values() if one["chief"] == "main"}


async def begin(suba: Harness, backend: str = "claude", **choices: object) -> None:
    await suba.start(backend, delegate=1, **choices)


async def launch(suba: Harness, **missions: str) -> dict[str, str]:
    """A chief that starts these sub-agents, and ends its turn."""
    calls = len(suba.calls())
    suba.app.say("\n".join([*(ask("start", title=title, text=text) for title, text in missions.items()), "SAY launched"]))
    assert (await suba.ends())["text"] == "launched"
    await suba.works(calls + 1 + len(missions))
    return subs(suba)


def prompts_of(suba: Harness, needle: str) -> list[str]:
    return [call["prompt"] for call in suba.calls() if needle in call["prompt"]]


def woken(suba: Harness) -> list[str]:
    """What the chief was told each time that its sub-agents woke it."""
    return prompts_of(suba, "None of your sub-agents is at work any more")


async def quiet(suba: Harness) -> None:
    await suba.until(lambda: not suba.engine.workers)


# ── those of the CLI itself ──


def own_agents_are_closed(suba: Harness, backend: str) -> bool:
    """What the last call of the CLI could do, by the means of each."""
    call, folder = suba.calls()[-1], suba.paths.agent("assistant")
    if backend == "claude":
        return "Agent" in call["args"][call["args"].index("--disallowedTools") + 1].split(",")
    if backend == "codex":
        return "agents.enabled=false" in call["args"]
    if backend == "opencode":
        rules = json.loads((folder / ".opencode/opencode.json").read_text())["permissions"]
        return {"action": "subagent", "resource": "*", "effect": "deny"} in rules
    if not (hooks := folder / ".agents/hooks.json").exists():
        return False
    group = json.loads(hooks.read_text())["suba"]["PreToolUse"][0]
    said = subprocess.run(["sh", "-c", group["hooks"][0]["command"]], env=call["env"], capture_output=True, text=True).stdout
    return group["matcher"] == "invoke_subagent" and bool(said) and json.loads(said)["decision"] == "deny"


@LIVE
async def test_they_are_closed_with_the_right_and_only_then(suba: Harness, backend: str) -> None:
    await suba.start(backend)
    for allowed in (False, True, False):
        suba.service.change_agent("assistant", {"delegate": allowed})
        await suba.exchange("hello")
        assert own_agents_are_closed(suba, backend) == allowed


@pytest.mark.parametrize(("backend", "command"), [("claude", "/code-review"), ("agy", "/swarm tidy up")])
async def test_a_command_of_the_cli_keeps_them(suba: Harness, backend: str, command: str) -> None:
    await begin(suba, backend)
    await suba.exchange(command)
    assert suba.calls()[-1]["prompt"] == command and not own_agents_are_closed(suba, backend)


# ── to start one ──


@LIVE
async def test_two_missions_wake_their_chief_once(suba: Harness, backend: str) -> None:
    await begin(suba, backend)
    found = await launch(suba, Security="HOLD a\nSAY no hole found", Style="HOLD b\nSAY all is neat")
    assert [answer["text"] for answer in suba.app.answers()] == ["launched"]
    row = suba.app.rows["conversations"][found["Security"]]
    answer = suba.app.answers()[0]["id"]
    assert (row["agent"], row["origin"], row["launched_by"], row["backend"]) == ("assistant", "agent", answer, backend)
    # It only knows its mission, and who gave it.
    mission = prompts_of(suba, "HOLD a\nSAY no hole found")[-1]
    assert "You are a sub-agent here" in mission and "launched" not in mission and "TITLE:" not in mission
    assert suba.app.messages(found["Security"])[0]["sender"] == "main"
    suba.release("a")
    await suba.ends(conversation=found["Security"])
    await suba.until(lambda: len(suba.app.messages()) == 3)
    assert suba.app.messages()[-1]["status"] == "waiting" and not woken(suba) and "main" not in suba.engine.workers
    suba.release("b")
    await suba.until(lambda: len(suba.app.answers()) == 2)
    await suba.ends()
    (told,) = woken(suba)
    assert f'"Security" (id {found["Security"]}) finished' in told and "no hole found" in told and "all is neat" in told
    assert "User: " not in told.split("(What your sub-agents did.")[1]
    await quiet(suba)
    assert len(woken(suba)) == 1 and len(suba.calls()) == 4


async def test_the_engine_is_that_of_the_chief_or_the_one_that_is_asked_for(suba: Harness) -> None:
    await begin(suba, models='{"claude": "opus", "codex": "gpt-x"}', effort="high")
    suba.service.send("main", "first", ask("start", title="Same", text="SAY one"), choice={"model": "claude-opus-5"})
    await quiet(suba)
    for title, more in (("Other", {"backend": "codex"}), ("Named", {"backend": "opencode", "model": "test/two", "effort": "low"})):
        await suba.exchange(ask("start", title=title, text="SAY two", **more))
    await quiet(suba)
    chosen = {one.title: (one.backend, one.model, one.effort) for one in suba.store.sub_agents("main")}
    assert chosen == {"Same": ("claude", "claude-opus-5", "high"), "Other": ("codex", "gpt-x", "high"),
                      "Named": ("opencode", "test/two", "low")}
    assert [call["agent"] for call in suba.calls() if call["prompt"].endswith("\nSAY two")] == ["codex", "opencode"]
    assert "has no 'nope'" in await suba.exchange(ask("start", title="A", text="b", backend="codex", model="nope"))
    suba.configure(backends={"codex": {"enabled": False}})
    await suba.restart()
    assert "not installed" in await suba.exchange(ask("start", title="A", text="b", backend="codex"))


async def test_the_usual_effort_of_the_chief_stays_with_its_model(suba: Harness) -> None:
    await begin(suba)
    suba.service.change_settings({"model_choices": {
        "claude": ModelChoices(effort="max"), "codex": ModelChoices(efforts={"gpt-x": "low"})}})
    await suba.exchange(ask("start", title="Other", text="SAY two", backend="codex", model="gpt-x"))
    await quiet(suba)
    assert suba.store.sub_agents("main")[0].effort is None
    assert 'model_reasoning_effort="low"' in " ".join(next(one for one in suba.calls() if one["agent"] == "codex")["args"])


async def test_the_right_is_off_until_the_user_gives_it(suba: Harness) -> None:
    await suba.start()
    assert not suba.service.agent("assistant")["delegate"]
    assert await suba.exchange(ask("start", title="A", text="b")) == "unknown tool 'delegate'"
    suba.service.change_agent("assistant", {"delegate": True})
    assert "Started" in await suba.exchange(ask("start", title="A", text="SAY b"))
    assert "gives missions to sub-agents" in suba.calls()[1]["prompt"]  # its session is told
    await quiet(suba)
    # The CLI still has the tool that it was started with: only the call tells.
    suba.app.say(f"HOLD it\n{ask('list')}")
    await suba.works(5)
    suba.service.change_agent("assistant", {"delegate": False})
    suba.release("it")
    assert (await suba.ends())["text"] == "unknown tool 'delegate'"


async def test_only_the_user_gives_the_right(suba: Harness) -> None:
    await suba.start(suba=1)
    refused = await suba.exchange('TOOL agents {"action": "change", "id": "assistant", "delegate": true}')
    assert "only the user gives or takes back the right to sub-agents" in refused


async def test_a_sub_agent_has_none(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, Nested=ask("start", title="Deeper", text="SAY no"))
    assert "you are a sub-agent yourself" in (await suba.ends(conversation=found["Nested"]))["text"]
    await quiet(suba)
    assert list(subs(suba)) == ["Nested"] and len(suba.app.rows["conversations"]) == 2


async def test_not_in_a_private_conversation_nor_from_a_webhook(suba: Harness) -> None:
    suba.configure(secrets="WEBHOOK_SECRET=a-long-enough-one", webhooks={"hook": {"prompt": ask("start", title="A", text="b")}})
    await begin(suba)
    client = await suba.client()
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.say(ask("start", title="A", text="b"), "ghost")
    room = suba.suba.incognito.rooms["ghost"]
    await suba.until(lambda: any(one.finished and one.role == "agent" for one in room.store.messages("ghost")))
    assert room.store.messages("ghost")[-1].text == "unknown tool 'delegate'"
    await client.call("POST", "/webhook/hook", {}, headers={"X-Webhook-Secret": "a-long-enough-one"})
    await suba.until(lambda: suba.app.answers("webhook-hook"))
    suba.app.say(ask("start", title="A", text="b"), "webhook-hook")  # the user too: the payload is still there
    assert "comes from outside" in (await suba.ends(conversation="webhook-hook"))["text"]
    assert not [one for one in suba.app.rows["conversations"].values() if one["chief"]]


async def test_an_engine_that_cannot_be_kept_from_the_web(suba: Harness) -> None:
    await begin(suba, web=0)
    assert "agy cannot be kept from it" in await suba.exchange(ask("start", title="A", text="b", backend="agy"))
    assert "Started" in await suba.exchange(ask("start", title="A", text="SAY b", backend="codex"))


async def test_what_is_refused(suba: Harness) -> None:
    await begin(suba)
    for problem, wrong in (("unknown action", ask("dance")), ("title: from 1", ask("start", text="b")),
                           ("the mission is empty", ask("start", title="A", text=" ")), ("no sub-agent 'x'", ask("write", id="x", text="y")),
                           ("title: not for write", ask("write", id="x", title="y")), ("expected str", ask("start", title="A", text=["b"])),
                           ("from: a number", ask("read", id="x", **{"from": "y"}))):
        said = await suba.exchange(wrong)
        assert problem in said or "no sub-agent 'x'" in said, said


# ── how many at once ──


async def test_four_at_work_and_no_more(suba: Harness) -> None:
    suba.configure(parallel=8)
    await begin(suba)
    names = ("a", "b", "c", "d")
    await launch(suba, **{name: f"HOLD {name}" for name in names})
    assert "4 sub-agents are at work already" in await suba.exchange(ask("start", title="e", text="SAY e"))
    suba.release("a")
    await suba.ends(conversation=subs(suba)["a"])
    assert "Started" in await suba.exchange(ask("start", title="e", text="SAY e"))
    for name in names:
        suba.release(name)
    await quiet(suba)
    assert len(woken(suba)) == 1


async def test_the_last_place_is_for_the_user(suba: Harness) -> None:
    suba.configure(parallel=3)
    await begin(suba)
    found = await launch(suba, a="HOLD a", b="HOLD b")
    await suba.exchange(ask("start", title="c", text="HOLD c"))
    third = subs(suba)["c"]
    await suba.until(lambda: suba.app.messages(third))
    assert await suba.exchange("SAY still there", "other") == "still there"
    assert not suba.app.answers(third)
    suba.release("a")
    await suba.until(lambda: suba.app.answers(third))
    for name in ("b", "c"):
        suba.release(name)
    await quiet(suba)
    assert (await suba.ends(conversation=found["b"]))["text"] == "HELD b" and len(woken(suba)) == 1


async def test_with_a_single_place_nothing_is_stuck(suba: Harness) -> None:
    suba.configure(parallel=1)
    await begin(suba)
    suba.app.say("\n".join([ask("start", title="a", text="SAY one"), ask("start", title="b", text="SAY two"), "SAY launched"]))
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    assert "one" in woken(suba)[0] and "two" in woken(suba)[0] and len(suba.calls()) == 4


async def test_places_are_given_in_order_and_come_back() -> None:
    places, inside = engine.Places(2), list[str]()

    async def turn(name: str, sub_agent: bool, over: asyncio.Event) -> None:
        async with places.one(sub_agent):
            inside.append(name)
            await over.wait()

    overs = {name: asyncio.Event() for name in ("sub", "second sub", "user", "late")}
    tasks = {name: asyncio.create_task(turn(name, "sub" in name, over)) for name, over in overs.items()}
    await asyncio.sleep(0)
    await asyncio.sleep(0)
    assert inside == ["sub", "user"]
    tasks["second sub"].cancel()
    await asyncio.gather(tasks["second sub"], return_exceptions=True)
    overs["sub"].set()
    await tasks["sub"]
    await asyncio.sleep(0)
    assert inside == ["sub", "user", "late"]
    for name in ("user", "late"):
        overs[name].set()
        await tasks[name]
    assert places._free == 2 and not places._waiting


# ── what comes back ──


@LIVE
async def test_a_result_never_cuts_the_chief(suba: Harness, backend: str) -> None:
    await begin(suba, backend)
    found = await launch(suba, Quick="HOLD quick\nSAY the result")
    calls = len(suba.calls())
    suba.app.say("HOLD chief")
    await suba.works(calls + 1)
    suba.release("quick")
    await suba.ends(conversation=found["Quick"])
    await suba.until(lambda: suba.store.queued("main"))
    process = next(iter(suba.engine._turns.values())).turn.run
    assert not process.pause_requested and suba.app.answers()[-1]["status"] == "running" and not woken(suba)
    suba.release("chief")
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    assert [answer["text"] for answer in suba.app.answers()][1] == "HELD chief"
    assert len(woken(suba)) == 1 and "the result" in woken(suba)[0]


async def test_a_quick_one_waits_for_those_that_come_after_it(suba: Harness) -> None:
    await begin(suba)
    suba.app.say("\n".join([ask("start", title="Quick", text="SAY quick result"), "HOLD chief", ask("start", title="Slow", text="HOLD slow"),
                            "SAY launched"]))
    await suba.until(lambda: suba.store.queued("main"))
    suba.release("chief")
    await suba.ends()
    await suba.until(lambda: suba.app.answers(subs(suba)["Slow"]))
    assert not woken(suba)
    suba.release("slow")
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    assert len(woken(suba)) == 1 and "quick result" in woken(suba)[0] and "HELD slow" in woken(suba)[0]


async def test_what_the_user_asks_meanwhile_gives_the_first_results(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="SAY first result", b="HOLD b")
    await suba.ends(conversation=found["a"])
    assert await suba.exchange("SAY so far so good") == "so far so good"
    assert "first result" in suba.calls()[-1]["prompt"] and not woken(suba)
    suba.release("b")
    await suba.until(lambda: woken(suba))
    assert "first result" not in woken(suba)[0] and "HELD b" in woken(suba)[0]
    await quiet(suba)
    assert len(woken(suba)) == 1


async def test_a_long_result_is_cut_and_can_be_read(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(reports, "_REPORT_CHARS", 50)
    await begin(suba)
    found = await launch(suba, Long=f"SAY {'x' * 60}THE END")
    await suba.until(lambda: woken(suba))
    await suba.ends()
    assert "THE END" not in woken(suba)[0] and "with the action read" in woken(suba)[0]
    assert (await suba.exchange(ask("read", id=found["Long"], **{"from": 50}))).endswith("THE END")


async def test_a_result_is_not_a_command_nor_the_users_words(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, Slash="HOLD s\nSAY /compact", Mission="/compact everything")
    suba.release("s")
    await suba.until(lambda: woken(suba))
    await suba.ends()
    assert woken(suba)[0].startswith("(") and "/compact" in woken(suba)[0]
    assert [call["prompt"][0] for call in suba.calls()] == ["("] * len(suba.calls())
    # Neither in the preview of the chief, nor twice in a search: it is found where it was said.
    assert "finished its mission" not in suba.app.rows["conversations"]["main"]["preview"]
    assert {one.conversation_id for one in await suba.service.search("compact") if one.message_id} == {
        "main", found["Slash"], found["Mission"]}
    assert not [one for one in await suba.service.search("finished its mission") if one.message_id]


async def test_a_failure_is_a_result_and_running_it_again_gives_another(suba: Harness) -> None:
    await begin(suba)
    suba.mode("codex", "quota")
    await suba.exchange(ask("start", title="Fails", text="SAY at last", backend="codex"))
    fails = subs(suba)["Fails"]
    failed = await suba.ends("failed", conversation=fails)
    await suba.until(lambda: woken(suba))
    assert "failed: quota" in woken(suba)[0] and "Quota exceeded" in woken(suba)[0]
    await quiet(suba)
    suba.mode("codex", "ok")
    suba.service.retry(failed["id"])
    await suba.until(lambda: len(woken(suba)) == 2)
    assert "at last" in woken(suba)[1]


async def test_the_return_of_a_quota_goes_on_with_the_mission(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(comeback, "_CHECK_S", 0.05)
    await begin(suba)

    async def usage(reported: object) -> list[Window]:
        return [Window("5 h", 100, time.time() + 3600)]

    monkeypatch.setattr(suba.engine.backends["codex"], "usage", usage)
    suba.mode("codex", "quota")
    await suba.exchange(ask("start", title="Later", text="SAY it came", backend="codex"))
    await suba.until(lambda: any(answer["retry_at"] for answer in suba.app.answers(subs(suba)["Later"])))
    await quiet(suba)
    assert "failed: quota" in woken(suba)[0]
    suba.mode("codex", "ok")
    suba.store._db.execute("UPDATE messages SET retry_at = 1 WHERE retry_at IS NOT NULL")
    await suba.until(lambda: len(woken(suba)) == 2)
    assert "it came" in woken(suba)[1]


# ── what the user does with them ──


@LIVE
async def test_a_message_of_the_user_joins_the_mission(suba: Harness, backend: str) -> None:
    await begin(suba, backend)
    suba.app.say(f"HOLD chief\n{ask('start', title='Helped', text='SAY done')}\nSAY launched")
    await suba.works(1)
    suba.mode(backend, "steer")  # for the sub-agent: it works until it gets the message
    suba.release("chief")
    await suba.works(2)
    helped = subs(suba)["Helped"]
    suba.app.say("SAY the tests too", conversation=helped)
    await suba.until(lambda: "SAY the tests too" in suba.app.texts(helped))
    suba.release("steer")
    answer = await suba.ends(conversation=helped)
    assert "the tests too" in answer["text"] and len(suba.app.answers(helped)) == 1
    assert [message["sender"] for message in suba.app.messages(helped)[:2]] == ["main", None]
    await suba.until(lambda: woken(suba))
    assert "the tests too" in woken(suba)[0]


async def test_a_talk_after_the_mission_wakes_nobody(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, Expert="SAY my result")
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    calls = len(suba.calls())
    assert await suba.exchange("SAY because of the cache", conversation=found["Expert"]) == "because of the cache"
    await quiet(suba)
    assert suba.calls()[-1]["session"] and len(suba.calls()) == calls + 1  # it still knows its mission
    assert await suba.exchange("SAY noted") == "noted"
    heard = suba.calls()[-1]["prompt"]
    assert "The user wrote to your sub-agent" in heard and "User: SAY because of the cache" in heard
    assert len(woken(suba)) == 1
    # Its chief writes to it again: that is another mission.
    suba.app.say(f"{ask('write', id=found['Expert'], text='SAY second result')}\nSAY asked")
    await suba.until(lambda: len(woken(suba)) == 2)
    assert "second result" in woken(suba)[1] and "because of the cache" not in woken(suba)[1]


async def test_a_late_answer_to_a_question_goes_on_with_the_mission(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(asking, "WAIT_S", 0.1)
    await begin(suba)
    found = await launch(suba, Asks='TOOL ask_user {"question": "Which one?", "options": ["x", "y"]}')
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    block = suba.app.answers(found["Asks"])[0]["blocks"][0]
    suba.service.answer_block(block["id"], {"text": "SAY the last one"})
    await suba.until(lambda: len(woken(suba)) == 2)
    assert "the last one" in woken(suba)[1]


async def test_a_reminder_of_a_sub_agent_goes_to_its_chief(suba: Harness) -> None:
    await begin(suba)
    await launch(suba, Reminds='TOOL task {"action": "create", "name": "Call", "schedule": "2099-01-01 10:00", "text": "Call"}')
    await suba.until(lambda: woken(suba))
    assert [task.conversation_id for task in suba.store.tasks() if not task.builtin] == ["main"]


async def test_stopping_one_does_not_hold_the_others(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="SAY useful", b="HOLD b\nSAY resumed")
    await suba.until(lambda: suba.store.waiting_reports("main"))
    await suba.service.stop(found["b"])
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    assert "useful" in woken(suba)[0] and '"b", id' in woken(suba)[0] and "was stopped before the end" in woken(suba)[0]
    # Resumed, it goes on with its mission.
    suba.service.resume(suba.app.answers(found["b"])[-1]["id"])
    await suba.until(lambda: len(woken(suba)) == 2)
    await quiet(suba)
    assert f"(id {found['b']}) finished" in woken(suba)[1]


async def test_one_that_is_stopped_alone_only_leaves_a_note(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="HOLD a")
    await suba.service.stop(found["a"])
    await quiet(suba)
    assert not woken(suba) and len(suba.app.answers()) == 1
    await suba.exchange("SAY what about it?")
    assert suba.calls()[-1]["prompt"].count("was stopped before the end") == 1


async def test_a_mission_stopped_before_it_began(suba: Harness) -> None:
    suba.configure(parallel=2)
    await begin(suba)
    suba.app.say("\n".join([ask("start", title="a", text="HOLD a"), ask("start", title="b", text="SAY b"), "SAY launched"]))
    await suba.ends()
    await suba.service.stop(subs(suba)["b"])
    assert not suba.app.answers(subs(suba)["b"])
    suba.release("a")
    await suba.until(lambda: woken(suba))
    assert '"b", id' in woken(suba)[0] and "HELD a" in woken(suba)[0]


async def test_stopping_the_chief_stops_them_all(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="HOLD a", b="HOLD b", c="SAY c")
    await suba.until(lambda: suba.store.waiting_reports("main"))
    calls = len(suba.calls())
    await suba.service.stop("main")
    await quiet(suba)
    assert [suba.app.answers(found[name])[-1]["status"] for name in "abc"] == ["stopped", "stopped", "done"]
    assert len(suba.calls()) == calls and len(suba.app.answers()) == 1  # nothing woke it
    await suba.exchange("SAY where were we?")
    heard = suba.calls()[-1]["prompt"]
    assert heard.count("was stopped before the end") == 2 and "claude: c" in heard


async def test_deleting_the_chief_deletes_them(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="HOLD a", b="SAY b")
    await suba.exchange("SAY hello", conversation="other")
    await suba.service.delete("main")
    await suba.until(lambda: list(suba.app.rows["conversations"]) == ["other"])
    await quiet(suba)
    assert all(suba.store.conversation(one) is None for one in found.values())


async def test_one_that_is_deleted_leaves_its_chief_alone(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="HOLD a", b="SAY kept")
    await suba.until(lambda: suba.store.waiting_reports("main"))
    await suba.service.delete(found["a"])
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    assert "kept" in woken(suba)[0] and list(subs(suba)) == ["b"]


async def test_going_back_before_the_launch_takes_them_away(suba: Harness) -> None:
    await begin(suba)
    await suba.exchange("SAY before")
    await launch(suba, a="HOLD a", b="SAY b")
    await suba.until(lambda: suba.store.waiting_reports("main"))
    question, answer = suba.app.messages()[2], suba.app.answers()[1]
    await suba.service.go_back(question["id"], answer["id"])
    await quiet(suba)
    assert not subs(suba) and [message["text"] for message in suba.app.messages()] == ["SAY before", "before"]


async def test_they_are_locked_archived_and_given_away_with_their_chief(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="SAY a")
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    suba.service.add_agent({"name": "Second"})
    suba.service.change_conversations(["main"], {"locked": True, "archived": True, "agent": "second", "title": "Mine"})
    one = suba.store.conversation(found["a"])
    assert one and (one.locked, one.archived, one.agent_id, one.title, one.backend) == (1, 1, "second", "a", "claude")
    with pytest.raises(Refused, match="that of its chief"):
        suba.service.change_conversations([found["a"]], {"agent": "assistant"})


async def test_only_a_question_rings(suba: Harness) -> None:
    heard: list[tuple[str, str]] = []
    await begin(suba)
    suba.engine.notify = lambda kind, message_id, block_id="", *, silent=False: heard.append(
        (kind, suba.store.message(message_id).conversation_id))  # type: ignore[union-attr]
    found = await launch(suba, a='TOOL ask_user {"question": "Which one?", "options": ["x", "y"]}')
    await suba.until(lambda: len(heard) == 2)
    assert sorted(heard) == [("done", "main"), ("question", found["a"])]
    block = suba.app.answers(found["a"])[0]["blocks"][0]
    suba.service.answer_block(block["id"], {"option": 1})
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    assert heard[2:] == [("done", "main")]
    await suba.exchange("SAY more", conversation=found["a"])
    await quiet(suba)
    assert heard[3:] == [("done", found["a"])]  # the user waits for that one
    assert suba.store.unread() == 1  # only its chief counts


# ── the server stops, or comes from before ──


async def test_a_result_survives_a_restart(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="SAY kept safe", b="HOLD b\nSAY after all")
    await suba.until(lambda: suba.store.waiting_reports("main"))
    await suba.restart()
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    assert "kept safe" in woken(suba)[0] and '"b", id' in woken(suba)[0]
    cut = suba.app.answers(found["b"])[-1]
    assert cut["status"] == "interrupted" and len(woken(suba)) == 1
    await suba.restart()  # it is not told twice
    await quiet(suba)
    suba.release("b")
    suba.service.resume(cut["id"])
    await suba.until(lambda: len(woken(suba)) == 2)
    await quiet(suba)
    assert len(woken(suba)) == 2 and "kept safe" not in woken(suba)[1]


async def test_a_crash_between_the_end_and_the_wake(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await begin(suba)
    await launch(suba, a="HOLD a\nSAY just in time")
    wake: Callable[[str], None] = suba.engine.wake
    monkeypatch.setattr(suba.engine, "wake", lambda conversation: None if conversation == "main" else wake(conversation))
    suba.release("a")
    await suba.until(lambda: suba.store.queued("main"))
    await suba.restart()
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    assert len(woken(suba)) == 1 and "just in time" in woken(suba)[0]


async def test_a_crash_before_the_end_tells_that_it_was_cut(suba: Harness) -> None:
    await begin(suba)
    found = await launch(suba, a="SAY a")
    await suba.until(lambda: woken(suba))
    await quiet(suba)
    # As the process would leave it: at work, with nothing said to the chief.
    suba.store._db.execute("UPDATE messages SET status = 'running', finished = NULL WHERE conversation_id = ? AND role = 'agent'", (found["a"],))
    suba.store._db.execute("DELETE FROM messages WHERE sender = ?", (found["a"],))
    await suba.restart()
    await quiet(suba)
    await suba.exchange("SAY well?")
    assert suba.calls()[-1]["prompt"].count("was stopped before the end") == 1


async def test_what_fails_after_the_end_changes_nothing_to_it(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await begin(suba)

    def broken(*arguments: object, **more: object) -> None:
        raise RuntimeError("no network")

    found = await launch(suba, a="HOLD a\nSAY fine")
    monkeypatch.setattr(suba.engine, "notify", broken)
    suba.release("a")
    await suba.until(lambda: woken(suba))
    assert (await suba.ends())["status"] == "done" and (await suba.ends(conversation=found["a"]))["text"] == "fine"


def test_a_database_from_before(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:12])
        database = db.connect(file)
    database.execute("INSERT INTO agents (id, rev, position, name, backend) VALUES ('a', 1, 1, 'A', 'claude')")
    database.execute("INSERT INTO conversations (id, rev, agent_id, title, created_at, active_at) VALUES ('c', 1, 'a', 'C', 1.0, 1.0)")
    database.execute("INSERT INTO messages (id, rev, conversation_id, position, role, status, text, created_at, finished) "
                     "VALUES ('m', 1, 'c', 1, 'user', 'done', 'hello', 1.0, 1)")
    after = database.execute("SELECT rev FROM clock").fetchone()[0]
    database.close()
    store = Store(file, print)
    moved: Any = store.changes(after)
    assert [row["delegate"] for row in moved.data["agents"]] == [False]
    conversation, message = store.conversation("c"), store.message("m")
    assert conversation and message and conversation.chief is None and conversation.launched_by is None
    assert store.view(message)["sender"] is None and store.view(conversation)["preview"] == "hello"
    assert not store.sub_agents("c") and not store.on_mission("c")
