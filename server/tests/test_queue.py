"""What the user writes for later: it waits for the end of the answer, unless they let it join."""

from typing import Any

import pytest

from suba.attachments import NewFile
from suba.service import Refused

from .conftest import Harness
from .test_api import refused


async def at_work(suba: Harness, agent: str = "claude") -> None:
    """The agent works until `suba.release("it")`."""
    await suba.start(agent)
    suba.app.say("HOLD it")
    await suba.works()


def message(suba: Harness, identifier: str) -> dict[str, Any]:
    return suba.app.rows["messages"][identifier]


@pytest.mark.parametrize("agent", ["claude", "codex", "agy", "opencode"])
async def test_held_messages_share_the_next_turn(suba: Harness, agent: str) -> None:
    await at_work(suba, agent)
    held = [suba.app.say("one", hold=True), suba.app.say("two", hold=True)]
    await suba.until(lambda: all(suba.app.rows["messages"].get(one, {}).get("held") for one in held))
    assert {message(suba, one)["status"] for one in held} == {"queued"}
    suba.release("it")
    await suba.ends()
    first, second = suba.calls()  # never paused
    assert "one" not in first["prompt"] and "1. one" in second["prompt"] and "2. two" in second["prompt"]
    answers = suba.app.answers()
    assert [one["id"] for one in suba.app.messages()] == ["m1", answers[0]["id"], *held, answers[1]["id"]]
    assert not any(message(suba, one)["held"] for one in held)


async def test_without_work_nothing_waits(suba: Harness) -> None:
    await suba.start()
    suba.app.say("SAY hello", hold=True)
    assert (await suba.ends())["text"] == "hello"


@pytest.mark.parametrize("agent", ["claude", "codex"])
async def test_a_held_message_joins_with_those_before_it(suba: Harness, agent: str) -> None:
    suba.mode(agent, "steer")
    await suba.start(agent)
    suba.app.say("first")
    await suba.works()
    one, two, three = (suba.app.say(text, hold=True) for text in ("one", "two", "three"))
    assert suba.service.join(two)["held"] is False
    suba.release("steer")
    suba.mode(agent, "ok")  # for the next turn
    await suba.ends()
    answers = suba.app.answers()
    assert [one["id"] for one in suba.app.messages()] == ["m1", one, two, answers[0]["id"], three, answers[1]["id"]]
    assert message(suba, two)["turn"] == answers[0]["id"] and message(suba, three)["turn"] == answers[1]["id"]
    # Again, once an agent has it: nothing happens.
    calls = len(suba.calls())
    assert suba.service.join(two)["turn"] == answers[0]["id"]
    await suba.ends()
    assert len(suba.calls()) == calls


async def test_joining_an_answer_that_has_just_ended_opens_the_next_turn(suba: Harness,
                                                                         monkeypatch: pytest.MonkeyPatch) -> None:
    await at_work(suba)
    held = suba.app.say("SAY later", hold=True)
    turn = next(iter(suba.engine._turns.values())).turn

    async def ended(text: str, sent: str) -> bool:
        suba.release("it")
        return False

    monkeypatch.setattr(turn, "send", ended)
    suba.service.join(held)
    await suba.until(lambda: len(suba.app.answers()) == 2)
    assert (await suba.ends())["text"] == "later" and message(suba, held)["turn"] == suba.app.answers()[1]["id"]


async def test_a_held_message_can_be_taken_back_until_an_agent_has_it(suba: Harness) -> None:
    await at_work(suba)
    gone, kept = suba.app.say("gone", hold=True), suba.app.say("SAY kept", hold=True)
    suba.service.delete_message(gone)
    suba.release("it")
    await suba.until(lambda: len(suba.app.answers()) == 2)
    assert (await suba.ends())["text"] == "kept" and "gone" not in str(suba.calls())
    with pytest.raises(Refused, match="already has"):
        suba.service.delete_message(kept)


async def test_a_held_message_outlives_a_restart(suba: Harness) -> None:
    await at_work(suba)
    held = suba.app.say("SAY after", hold=True)
    file = NewFile("report", "report.txt", 5, "document", "text/plain", {})
    suba.service.send("main", "late", "read it", files=[file], hold=True)  # its file never comes
    await suba.restart()
    await suba.until(lambda: len(suba.app.answers()) == 2)
    assert (await suba.ends())["text"] == "after"
    assert [one["status"] for one in suba.app.answers()] == ["interrupted", "done"]
    assert message(suba, held)["held"] is False and message(suba, "late")["held"] is True


async def test_a_stop_empties_the_queue(suba: Harness) -> None:
    await at_work(suba)
    held = suba.app.say("later", hold=True)
    await suba.service.stop("main")
    await suba.ends("stopped")
    assert (message(suba, held)["status"], message(suba, held)["held"], len(suba.calls())) == ("stopped", False, 1)
    await suba.exchange("SAY next")
    assert "User: later" in suba.calls()[-1]["prompt"]


async def test_what_comes_after_a_held_message_waits_with_it(suba: Harness) -> None:
    await at_work(suba)
    suba.app.say("one", hold=True)
    second = suba.app.say("two")  # an older app
    await suba.until(lambda: suba.app.rows["messages"].get(second, {}).get("held"))
    suba.release("it")
    await suba.until(lambda: len(suba.app.answers()) == 2)
    await suba.ends()
    assert "1. one" in suba.calls()[1]["prompt"] and "2. two" in suba.calls()[1]["prompt"]


async def asks_after(suba: Harness) -> str:
    """The agent works, a message waits for its end, and then it asks something. Returns the message."""
    await suba.start()
    suba.app.say("HOLD it")
    await suba.works()
    held = suba.app.say("before", hold=True)
    answer = suba.app.answers()[0]["id"]
    suba.engine.spawn(ask(suba, answer))
    await suba.until(lambda: suba.service._asking.asks("main"))
    return held


async def ask(suba: Harness, answer: str) -> None:
    await suba.service._asking.ask(answer, "main", "question", {"question": "Which one?", "options": []})


async def test_an_agent_that_asks_gets_the_message(suba: Harness) -> None:
    before = await asks_after(suba)
    now = suba.app.say("the blue one", hold=True)
    await suba.until(lambda: message(suba, now)["turn"])
    suba.release("it")
    await suba.ends()
    [answer] = suba.app.answers()
    assert {message(suba, before)["turn"], message(suba, now)["turn"]} == {answer["id"]} and len(suba.calls()) == 1


async def test_joining_ends_the_wait_for_an_answer(suba: Harness) -> None:
    held = await asks_after(suba)
    suba.service.join(held)
    assert not suba.service._asking.asks("main")
    suba.release("it")
    await suba.ends()
    assert len(suba.app.answers()) == 1


async def test_what_never_joins_is_not_held(suba: Harness) -> None:
    await at_work(suba)
    command = suba.app.say("/compact", hold=True)
    await suba.until(lambda: command in suba.app.rows["messages"])
    assert not message(suba, command)["held"]
    suba.release("it")
    await suba.until(lambda: len(suba.calls()) == 2)
    await suba.ends()
    assert suba.calls()[-1]["prompt"] == "/compact"


async def test_what_waits_stays_under_what_the_agent_sends(suba: Harness) -> None:
    await at_work(suba)
    held = suba.app.say("SAY after", hold=True)
    answer = suba.store.message(suba.app.answers()[0]["id"])
    assert answer is not None
    sent = suba.store.say(answer, "On my way", [])
    await suba.until(lambda: sent in suba.app.rows["messages"])
    assert [one["id"] for one in suba.app.messages()] == ["m1", sent, answer.id, held]
    suba.release("it")
    await suba.until(lambda: len(suba.app.answers()) == 3)
    await suba.ends()
    assert suba.app.messages()[-1]["text"] == "after"


async def test_the_api(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await client.call("POST", "/conversations/main/messages", {"id": "a", "text": "HOLD it"})
    await suba.works()
    for _ in range(2):  # sent twice, it is received once
        sent = await client.call("POST", "/conversations/main/messages?hold=1", {"id": "b", "text": "SAY b"})
        assert (sent["status"], sent["held"]) == ("queued", True)
    assert (await client.call("POST", "/messages/b/join"))["held"] is False
    await refused(client.call("POST", "/messages/nothing/join"), "not_found", 404)
    suba.release("it")
    await suba.ends()
    assert (await client.call("POST", "/messages/b/join"))["status"] == "done"
