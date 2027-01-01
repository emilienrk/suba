"""Turns beside the chat, which the tasks and the webhooks will use."""

import asyncio

import pytest

from suba.engine import Brief
from suba.service import ModelChoices
from suba.store import Message

from .conftest import Harness


async def background(suba: Harness, prompt: str, kind: str = "task") -> Message:
    agent = suba.store.default_agent()
    assert agent is not None
    return await suba.engine.background(agent, kind, lambda: Brief("main", prompt))


async def test_it_runs_next_to_the_places_in_a_session_of_its_own(suba: Harness) -> None:
    suba.configure(parallel=1)
    await suba.start()
    await suba.exchange("hello")
    suba.app.say("HOLD it")
    await suba.works(2)
    answer = await background(suba, "SAY the news")
    assert (answer.kind, answer.status, answer.text) == ("task", "done", "the news")
    assert suba.calls()[-1]["session"] is None and suba.calls()[-1]["prompt"] == "SAY the news"
    suba.release("it")
    await suba.ends()
    # It ended after the message that follows it: the chat's session still has to hear of it, once.
    await suba.exchange("what is new?")
    assert "claude (task): the news" in suba.calls()[-1]["prompt"]
    await suba.exchange("thanks")
    assert "the news" not in suba.calls()[-1]["prompt"]
    expired = [row["cli_id"] for row in suba.store._db.execute("SELECT cli_id FROM expired_sessions")]
    session = suba.store.session("main", "assistant", "claude")
    assert len(expired) == 1 and session is not None and session.cli_id not in expired


async def test_one_at_a_time(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    first = asyncio.create_task(background(suba, "HOLD it"))
    await suba.works(2)
    second = asyncio.create_task(background(suba, "SAY second"))
    suba.app.say("still there?")
    await suba.until(lambda: "ECHO still there?" in suba.app.texts())
    assert len(suba.calls()) == 3 and not second.done()
    suba.release("it")
    assert [(await first).text, (await second).text] == ["HELD it", "second"]


async def test_stop_reaches_it(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    work = asyncio.create_task(background(suba, "HOLD it"))
    await suba.works(2)
    await suba.service.stop("main")
    assert (await work).status == "stopped"


@pytest.mark.parametrize("mode", ["quota", "quota-after-action"])
async def test_only_the_configured_fallback_takes_over(suba: Harness, mode: str) -> None:
    suba.configure(fallback={"backend": "opencode", "model": "test/two"})
    await suba.start("codex")
    await suba.exchange("hello")
    suba.mode("codex", mode)
    answer = await background(suba, "SAY the news")
    assert (answer.text, answer.backend, answer.model, answer.notice) == ("the news", "opencode", "test/two", "fallback")
    call = suba.calls()[-1]
    assert "test/two" in call["args"]
    done = "✓ shell: bash -lc 'ls projects'" in call["prompt"] and "before repeating" in call["prompt"]
    assert done is (mode == "quota-after-action")
    suba.app.say("chat")
    assert (await suba.ends("failed"))["failure"] == "quota"  # the chat never changes by itself


@pytest.mark.parametrize("missing", [False, True])
async def test_the_fallback_never_gives_a_right(suba: Harness, missing: bool) -> None:
    """Antigravity cannot be kept from searching the web."""
    suba.configure(fallback={"backend": "agy", "model": "gemini-test"},
                   backends={"codex": {"path": "/missing/codex"}} if missing else {})
    await suba.start()
    await suba.exchange("hello")
    suba.store._db.execute("UPDATE agents SET backend = 'codex'")
    suba.mode("codex", "quota")
    assert (await background(suba, "SAY the news")).backend == "agy"
    suba.store._db.execute("UPDATE agents SET web = 0")
    calls = len(suba.calls("agy"))
    answer = await background(suba, "SAY the news")
    assert (answer.status, answer.failure, answer.backend, answer.notice) == (
        "failed", "other" if missing else "quota", "codex", "")
    assert len(suba.calls("agy")) == calls
    first, last = answer.error.splitlines()[0], answer.error.splitlines()[-1]
    assert ("not installed" if missing else "quota") in first.lower() and "Antigravity" in last and "web" in last


async def test_a_fallback_on_the_same_cli_gives_nothing_more(suba: Harness) -> None:
    suba.configure(fallback={"backend": "agy", "model": "gemini-test"})
    await suba.start("agy", web=0)
    await suba.exchange("hello")
    suba.mode("agy", "quota")
    answer = await background(suba, "SAY the news")
    assert answer.notice == "fallback" and "gemini-test" in suba.calls()[-1]["args"]


async def test_a_new_session_is_told_what_the_full_one_did(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    suba.mode("claude", "full-after-action")
    assert (await background(suba, "SAY the news")).text == "the news"
    _, first, second = suba.calls()
    assert second["session"] is None and "ls projects" not in first["prompt"]
    assert second["prompt"].count("✓ shell: ls projects") == 1 and "before repeating" in second["prompt"]


async def test_the_usual_effort_of_each_cli(suba: Harness) -> None:
    suba.configure(fallback={"backend": "opencode", "model": "test/two"})
    await suba.start("codex")
    suba.service.change_settings({"model_choices": {
        "codex": ModelChoices(effort="high"), "opencode": ModelChoices(efforts={"test/two": "low"})}})
    await suba.exchange("hello")
    suba.mode("codex", "quota")
    await background(suba, "SAY the news")
    assert any('model_reasoning_effort="high"' in call["args"] for call in suba.calls("codex")[1:])
    assert "test/two#low" in suba.calls()[-1]["args"]


async def test_no_chain_of_fallbacks(suba: Harness) -> None:
    suba.configure(fallback={"backend": "codex", "model": "test"})
    await suba.start()
    await suba.exchange("hello")
    for agent in ("claude", "codex"):
        suba.mode(agent, "quota")
    answer = await background(suba, "do this")
    assert (answer.status, answer.failure, answer.backend) == ("failed", "quota", "codex")
    assert [call["agent"] for call in suba.calls()] == ["claude", "claude", "codex"]


async def test_a_missing_cli_uses_the_fallback(suba: Harness) -> None:
    suba.configure(backends={"agy": {"path": "/missing/agy"}}, fallback={"backend": "codex", "model": "test"})
    await suba.start()
    await suba.exchange("hello")
    suba.store._db.execute("UPDATE agents SET backend = 'agy'")
    assert (await background(suba, "SAY done", "webhook")).text == "done"
    assert suba.calls()[-1]["agent"] == "codex"


async def test_cut_by_a_restart(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    suba.engine.spawn(run(suba))
    await suba.works(2)
    await suba.restart()
    await suba.until(lambda: suba.app.answers()[-1]["status"] == "interrupted")
    assert suba.app.answers()[-1]["kind"] == "task" and len(suba.calls()) == 2


async def run(suba: Harness) -> None:
    await background(suba, "HOLD it")
