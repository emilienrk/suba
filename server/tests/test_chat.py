"""Whole turns: from a message to its answer, for each CLI."""

import asyncio
import re
from pathlib import Path

import pytest

from suba import run
from suba.config import BACKENDS
from suba.context import CONTEXT_CHARS
from suba.service import Refused

from .conftest import App, Harness

AGENTS = pytest.mark.parametrize("agent", BACKENDS)


@AGENTS
async def test_answers_then_resumes_the_same_session(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    assert await suba.exchange("hello") == "ECHO hello"
    answer = suba.app.answers()[0]
    assert (answer["backend"], answer["actions"], answer["failure"]) == (agent, 1, None)
    assert await suba.exchange("again") == "ECHO again"
    first, second = suba.calls()
    session = suba.store.session("main", "assistant", agent)
    assert session is not None and first["session"] is None and second["session"] == session.cli_id
    assert Path(first["cwd"]) == suba.paths.agent("assistant") and first["env"]["AGENT_TURN_ID"] == answer["id"]
    # One line of context, and nothing more, when nothing changed.
    assert re.fullmatch(r"\(\w+ \d\d \w+ \d{4}, \d\d:\d\d CES?T\)\n\nagain", second["prompt"])


@AGENTS
async def test_what_it_does_on_the_way_is_kept_and_shown_live(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    suba.app.say("HOLD it")
    await suba.works()
    answer = suba.app.answers()[0]["id"]
    if agent == "opencode":  # it reports an action once it is over
        await suba.until(lambda: suba.app.live.get(answer, {}).get(2))
    else:
        await suba.until(lambda: suba.app.live.get(answer, {}).get(2, {}).get("ended_at"))
    assert suba.app.live[answer][1] == "Looking."
    suba.release("it")
    await suba.ends()
    text, action = suba.store.steps(answer)
    assert (text.kind, text.label, text.detail) == ("text", "Looking.", "")
    label = "bash -lc 'ls projects'" if agent == "codex" else "ls projects"
    assert (action.kind, action.label, action.ok) == ("shell", label, 1)
    assert action.ended_at and action.ended_at >= action.started_at
    assert suba.app.live[answer][2]["label"] == label and suba.app.live[answer][3] == "HELD it"


@AGENTS
async def test_secrets_do_not_reach_the_agent(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    await suba.exchange("hello")
    env = suba.calls()[0]["env"]
    assert "leak" not in env.values() and "CLAUDECODE" not in env


@AGENTS
async def test_commands_run_without_any_prompt(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    await suba.exchange("hello")
    bypass = {"claude": "bypassPermissions", "agy": "--dangerously-skip-permissions", "opencode": "--auto",
              "codex": "--dangerously-bypass-approvals-and-sandbox"}
    assert bypass[agent] in suba.calls()[0]["args"]


@AGENTS
async def test_a_quota_that_ran_out_loses_nothing(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    await suba.exchange("my cat is called Pixel")
    suba.mode(agent, "quota")
    suba.app.say("hello")
    failed = await suba.ends("failed")
    assert failed["failure"] == "quota" and failed["error"] and failed["model"] != "<synthetic>"
    other = "claude" if agent != "claude" else "codex"
    suba.service.retry(failed["id"], other)
    answer = await suba.ends()
    assert (answer["id"], answer["text"], answer["backend"]) == (failed["id"], "ECHO hello", other)
    assert (answer["failure"], answer["error"]) == (None, "")
    assert "Pixel" in suba.calls()[-1]["prompt"]
    # The choice holds for this conversation, and for no other.
    await suba.exchange("again")
    assert suba.calls()[-1]["agent"] == other
    suba.mode(agent, "ok")
    await suba.exchange("elsewhere", conversation="other")
    assert suba.calls()[-1]["agent"] == agent


@AGENTS
async def test_a_message_refused_by_the_quota_comes_with_the_next_one(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    await suba.exchange("hello")
    suba.mode(agent, "quota")
    suba.app.say("my cat is called Pixel")
    await suba.ends("failed")
    suba.mode(agent, "ok")
    await suba.exchange("next")
    prompt = suba.calls()[-1]["prompt"]
    assert f"User: my cat is called Pixel\n\n{agent}:\n[failed]" in prompt and "hello" not in prompt
    await suba.exchange("last")
    assert "Pixel" not in suba.calls()[-1]["prompt"]


@pytest.mark.parametrize("agent", ["claude", "codex", "opencode"])
async def test_a_lost_session_starts_again_with_the_exchanges(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    await suba.exchange("my cat is called Pixel")
    suba.mode(agent, "lost")
    suba.app.say("what is its name?")
    answer = await suba.ends()
    assert (answer["text"], answer["notice"]) == ("ECHO what is its name?", "new_session")
    last = suba.calls()[-1]
    assert last["session"] is None and "my cat is called Pixel" in last["prompt"]
    lost, = suba.store._db.execute("SELECT cli_id FROM expired_sessions").fetchall()
    assert lost["cli_id"] == suba.calls()[-2]["session"]


async def test_agy_compacts_a_saturated_conversation(suba: Harness) -> None:
    await suba.start("agy")
    await suba.exchange("one")
    suba.mode("agy", "saturated")
    suba.app.say("two")
    answer = await suba.ends()
    assert (answer["text"], answer["notice"]) == ("ECHO two", "")
    assert [call["prompt"].splitlines()[-1] for call in suba.calls()] == ["one", "two", "/compact", "two"]


async def test_agy_replaces_a_conversation_that_stays_saturated(suba: Harness) -> None:
    await suba.start("agy")
    await suba.exchange("one")
    suba.mode("agy", "saturated-for-ever")
    suba.app.say("two")
    answer = await suba.ends()
    assert (answer["text"], answer["notice"]) == ("ECHO two", "new_session")
    assert suba.calls()[-1]["session"] is None and "User: one" in suba.calls()[-1]["prompt"]


@pytest.mark.parametrize(("mode", "answer"), [
    ("capacity-once", "ECHO hello"), ("stale-error", "the answer is there"), ("thought", "The answer."),
    ("thought-glued", "ECHO Your last message")])
async def test_agy_quirks(suba: Harness, mode: str, answer: str) -> None:
    suba.mode("agy", mode)
    await suba.start("agy")
    assert (await suba.exchange("hello")).startswith(answer)
    session = suba.store.session("main", "assistant", "agy")
    assert session is not None and session.given_through > 0


async def test_a_transient_error_is_retried_once(suba: Harness) -> None:
    suba.mode("claude", "overloaded")
    await suba.start()
    assert await suba.exchange("hello") == "ECHO hello"
    assert len(suba.calls()) == 2


@AGENTS
async def test_a_failure_shows_the_output_and_can_run_again(suba: Harness, agent: str) -> None:
    suba.mode(agent, "crash")
    await suba.start(agent)
    first = suba.app.say("hello")
    failed = await suba.ends("failed")
    assert (failed["failure"], failed["error"]) == ("other", "panic: something broke")
    suba.mode(agent, "ok")
    suba.service.retry(failed["id"])
    answer = await suba.ends()
    assert (answer["id"], answer["text"]) == (failed["id"], "ECHO hello")
    assert [message["id"] for message in suba.app.messages()] == [first, failed["id"]]


async def test_running_again_tells_what_was_already_done(suba: Harness) -> None:
    suba.mode("codex", "quota-after-action")
    await suba.start("codex")
    suba.app.say("clean up")
    failed = await suba.ends("failed")
    assert failed["actions"] == 1
    suba.service.retry(failed["id"], "claude")
    answer = await suba.ends()
    prompt = suba.calls("claude")[0]["prompt"]
    assert "✓ shell: bash -lc 'ls projects'" in prompt and "before repeating" in prompt
    assert answer["actions"] == 1 and len(suba.store.steps(answer["id"])) == 2  # those of the new attempt only


async def test_a_third_attempt_still_hears_of_the_first(suba: Harness) -> None:
    suba.mode("codex", "quota-after-action")
    await suba.start("codex")
    suba.app.say("clean up")
    failed = await suba.ends("failed")
    suba.mode("claude", "crash")
    suba.service.retry(failed["id"], "claude")
    await suba.until(lambda: suba.calls("claude"))
    await suba.ends("failed")
    suba.mode("claude", "ok")
    suba.service.retry(failed["id"])
    await suba.ends()
    assert suba.calls("claude")[-1]["prompt"].count("✓ shell: bash -lc 'ls projects'") == 1
    assert not suba.store._db.execute("SELECT 1 FROM earlier_steps").fetchall()  # nothing is to be done again


DONE = "✓ shell: ls projects"


async def test_a_new_session_is_told_what_the_full_one_did(suba: Harness) -> None:
    suba.mode("claude", "full-after-action")
    await suba.start()
    suba.app.say("clean up")
    answer = await suba.ends()
    assert (answer["text"], answer["notice"], answer["actions"]) == ("ECHO clean up", "new_session", 2)
    first, second = suba.calls()
    assert second["session"] is None and DONE not in first["prompt"]
    assert second["prompt"].count(DONE) == 1 and "before repeating" in second["prompt"]
    await suba.exchange("next")
    assert DONE not in suba.calls()[-1]["prompt"]


async def test_a_compacted_session_then_a_new_one_are_told_what_was_done(suba: Harness) -> None:
    await suba.start("agy")
    await suba.exchange("one")
    suba.mode("agy", "saturated-after-action")
    suba.app.say("two")
    answer = await suba.ends()
    assert (answer["text"], answer["notice"]) == ("ECHO two", "new_session")
    _, first, compact, second, last = suba.calls()
    assert compact["prompt"] == "/compact" and second["session"] and last["session"] is None
    assert [call["prompt"].count(DONE) for call in (first, second, last)] == [0, 1, 2]  # it was done twice by then


async def test_a_session_that_goes_on_after_an_error_knows_what_it_did(suba: Harness) -> None:
    suba.mode("claude", "overloaded-after-action")
    await suba.start()
    suba.app.say("clean up")
    assert (await suba.ends())["text"] == "ECHO clean up"
    first, second = suba.calls()
    assert second["session"] and DONE not in second["prompt"]
    assert "not a new request" in second["prompt"] and "not a new request" not in first["prompt"]


async def test_what_a_failed_turn_did_is_told_until_a_session_knows_it(suba: Harness) -> None:
    """The user runs a turn again, and the first attempt with the other CLI fails too."""
    suba.mode("codex", "quota-after-action")
    await suba.start("codex")
    suba.app.say("clean up")
    failed = await suba.ends("failed")
    suba.mode("claude", "full-after-action")
    suba.service.retry(failed["id"], "claude")
    await suba.ends()
    first, second = suba.calls("claude")
    codex = "✓ shell: bash -lc 'ls projects'"
    assert [first["prompt"].count(did) for did in (codex, DONE)] == [1, 0]
    assert [second["prompt"].count(did) for did in (codex, DONE)] == [1, 1]


async def test_a_missing_cli_is_explained(suba: Harness) -> None:
    suba.configure(backends={"claude": {"path": "/nowhere/claude"}, "opencode": {"enabled": False}})
    await suba.start("claude")
    suba.app.say("hello")
    failed = await suba.ends("failed")
    assert failed["error"].startswith("claude is not installed")
    for backend in ("claude", "opencode"):
        with pytest.raises(Refused, match="not installed or enabled"):
            suba.service.retry(failed["id"], backend)
    suba.service.retry(failed["id"], "codex")
    assert (await suba.ends())["text"] == "ECHO hello"


async def test_the_first_agent_uses_an_installed_cli(suba: Harness) -> None:
    suba.configure(backends={"claude": {"path": "/nowhere/claude"}})
    await suba.start("claude")
    await suba.stop()
    suba.paths.database.unlink()
    suba.app = App()
    await suba.start("agy")
    agent = await suba.until(lambda: suba.app.rows["agents"].get("assistant"))
    assert agent["backend"] == "agy"


async def test_a_cli_that_is_too_old_is_explained(suba: Harness) -> None:
    (suba.fakes / "opencode").write_text("#!/bin/sh\n[ $1 = --version ] && echo 1.18.35 || { echo Unknown argument; exit 1; }\n")
    await suba.start("opencode")
    suba.app.say("hello")
    error = (await suba.ends("failed"))["error"]
    assert "Unknown argument" in error and "version 1.18.35 is too old, suba needs version 2" in error


async def test_a_message_during_a_turn_is_given_to_claude_live(suba: Harness) -> None:
    suba.mode("claude", "steer")
    await suba.start()
    suba.app.say("first")
    await suba.works()
    second = suba.app.say("second")
    await suba.until(lambda: suba.app.rows["messages"].get(second, {}).get("turn"))
    suba.release("steer")
    answer = await suba.ends()
    assert answer["text"].startswith("ECHO first ALSO (") and answer["text"].endswith("\n\nsecond")
    assert len(suba.calls()) == 1
    # The answer moved after the message that it takes into account.
    assert [message["text"] for message in suba.app.messages()] == ["first", "second", answer["text"]]
    assert {message["turn"] for message in suba.app.messages()[:2]} == {answer["id"]}


@pytest.mark.parametrize("cut", ["stopped", "interrupted"])
async def test_a_message_that_claude_did_not_read_is_given_again(suba: Harness, cut: str) -> None:
    suba.mode("claude", "slow")
    await suba.start()
    suba.app.say("first")
    await suba.until(lambda: suba.app.answers() and suba.app.live.get(suba.app.answers()[0]["id"], {}).get(2))
    second = suba.app.say("second")
    await suba.until(lambda: suba.app.rows["messages"].get(second, {}).get("turn"))
    await (suba.service.stop("main") if cut == "stopped" else suba.restart())
    await suba.ends(cut)
    suba.mode("claude", "ok")
    await suba.exchange("third")
    prompt = suba.calls()[-1]["prompt"]
    assert "User: second" in prompt and "first" not in prompt
    await suba.exchange("fourth")
    assert "second" not in suba.calls()[-1]["prompt"]


async def test_a_message_that_claude_read_is_not_given_again(suba: Harness) -> None:
    suba.mode("claude", "steer")
    await suba.start()
    suba.app.say("first")
    await suba.works()
    second = suba.app.say("HOLD second")
    await suba.until(lambda: suba.app.rows["messages"].get(second, {}).get("turn"))
    suba.release("steer")
    await suba.until(lambda: "ALSO" in suba.app.live[suba.app.answers()[0]["id"]].get(3, ""))
    await suba.service.stop("main")
    await suba.ends("stopped")
    suba.mode("claude", "ok")
    await suba.exchange("third")
    assert "second" not in suba.calls()[-1]["prompt"]


@pytest.mark.parametrize("agent", ["agy", "opencode", "codex"])
async def test_a_message_during_a_turn_pauses_then_resumes(suba: Harness, agent: str) -> None:
    suba.mode(agent, "steer")
    await suba.start(agent)
    suba.app.say("first")
    await suba.works()
    suba.app.say("second")
    suba.release("steer")
    answer = await suba.ends()
    assert answer["text"] == "ECHO second" and answer["actions"] == 2
    assert [message["text"] for message in suba.app.messages()] == ["first", "second", "ECHO second"]
    assert "Looking." in [step.label for step in suba.store.steps(answer["id"])]
    first, second = suba.calls()
    session = suba.store.session("main", "assistant", agent)
    assert session is not None and first["session"] is None and second["session"] == session.cli_id
    assert "while you were working" in second["prompt"] and "first" not in second["prompt"]
    suba.mode(agent, "ok")
    await suba.exchange("third")
    assert "second" not in suba.calls()[-1]["prompt"]


async def test_a_message_that_joined_but_was_refused_is_not_lost(suba: Harness) -> None:
    suba.mode("codex", "steer")
    await suba.start("codex")
    suba.app.say("first")
    await suba.works()
    suba.mode("codex", "quota")  # it runs out during the pause
    suba.app.say("second")
    suba.release("steer")
    assert (await suba.ends("failed"))["failure"] == "quota"
    suba.mode("codex", "ok")
    await suba.exchange("third")
    prompt = suba.calls()[-1]["prompt"]
    assert "User: second" in prompt and "first" not in prompt


async def test_stop_keeps_what_was_written_and_what_waited(suba: Harness) -> None:
    suba.mode("codex", "slow")
    await suba.start("codex")
    suba.app.say("first")
    await suba.until(lambda: suba.app.answers() and suba.app.live.get(suba.app.answers()[0]["id"], {}).get(2))
    suba.app.say("second")
    await suba.service.stop("main")
    await suba.ends("stopped")
    second = suba.app.rows["messages"]["m2"]
    assert (second["status"], second["turn"], len(suba.calls())) == ("stopped", None, 1)
    suba.mode("codex", "ok")
    await suba.exchange("third")
    prompt = suba.calls()[-1]["prompt"]
    assert "User: second" in prompt and "first" not in prompt  # its session heard the first one
    await suba.exchange("fourth", conversation="main")
    assert "second" not in suba.calls()[-1]["prompt"]


async def test_a_stopped_turn_can_go_on_with_another_cli(suba: Harness) -> None:
    suba.mode("codex", "slow")
    await suba.start("codex")
    suba.app.say("clean up")
    await suba.until(lambda: suba.app.answers() and suba.app.live.get(suba.app.answers()[0]["id"], {}).get(2))
    await suba.service.stop("main")
    stopped = await suba.ends("stopped")
    suba.store._db.execute("UPDATE agents SET backend = 'claude'")
    suba.service.resume(stopped["id"])
    await suba.ends()
    prompt = suba.calls()[-1]["prompt"]
    assert "User: clean up\n\ncodex:\nLooking.\n? shell: bash -lc 'ls projects'\n[stopped]" in prompt
    assert prompt.endswith("finish the work.)")


async def test_what_cannot_be_asked(suba: Harness) -> None:
    await suba.start()
    with pytest.raises(Refused) as missing:
        suba.service.retry("nope")
    assert missing.value.code == "not_found"
    with pytest.raises(Refused) as unknown:
        await suba.service.stop("nope")
    assert unknown.value.code == "not_found"
    for conversation, message, text in (("../x", "m", "hi"), ("x", "a b", "hi"), ("x", "m", "  "), ("", "m", "hi")):
        with pytest.raises(Refused) as invalid:
            suba.service.send(conversation, message, text)
        assert invalid.value.code == "invalid"
    await suba.exchange("hello")
    answer = suba.app.answers()[0]["id"]
    for call in (suba.service.retry, suba.service.resume):
        with pytest.raises(Refused) as done:
            call(answer)
        assert done.value.code == "conflict"
    with pytest.raises(Refused, match="another conversation"):
        suba.service.send("other", "m1", "hello")


async def test_a_turn_cannot_run_again_while_another_works(suba: Harness) -> None:
    suba.mode("claude", "crash")
    await suba.start()
    suba.app.say("hello")
    failed = await suba.ends("failed")
    suba.mode("claude", "ok")
    suba.app.say("HOLD it")
    with pytest.raises(Refused, match="at work"):
        suba.service.retry(failed["id"])
    suba.release("it")
    await suba.ends()
    suba.service.retry(failed["id"])
    answer = await suba.ends()
    assert (answer["id"], answer["text"]) == (failed["id"], "ECHO hello")


async def test_a_message_sent_twice_is_received_once(suba: Harness) -> None:
    await suba.start()
    for _ in range(2):
        assert suba.service.send("main", "same", "hello")["id"] == "same"
    await suba.ends()
    assert suba.service.send("main", "same", "hello")["status"] == "done"
    assert suba.app.texts() == ["hello", "ECHO hello"] and len(suba.calls()) == 1


async def test_a_timeout_stops_the_agent(suba: Harness) -> None:
    suba.mode("claude", "slow")
    await suba.start()
    suba.engine.timeout_s = 1.0
    suba.app.say("hello")
    failed = await suba.ends("failed")
    assert (failed["failure"], failed["error"]) == ("timeout", "")


async def test_a_child_holding_stdout_does_not_hold_the_turn(suba: Harness) -> None:
    suba.mode("claude", "child")
    await suba.start()
    suba.app.say("hello")
    await suba.until(lambda: "ECHO hello" in suba.app.texts(), timeout=5)


async def test_opencode_does_not_wait_for_a_background_shell(suba: Harness) -> None:
    suba.mode("opencode", "background")
    await suba.start("opencode")
    suba.app.say("hello")
    await suba.until(lambda: "ECHO hello" in suba.app.texts(), timeout=5)


@AGENTS
async def test_an_event_of_another_shape_is_skipped(suba: Harness, agent: str, caplog: pytest.LogCaptureFixture) -> None:
    suba.mode(agent, "odd")
    await suba.start(agent)
    assert await suba.exchange("hello") == "ECHO hello"
    assert f"{agent}: skipped an event" in caplog.text and "hunter2" not in caplog.text


@AGENTS
async def test_an_answer_that_cannot_be_read_is_a_failure(suba: Harness, agent: str) -> None:
    suba.mode(agent, "odd-end")
    await suba.start(agent)
    suba.app.say("hello")
    failed = await suba.ends("failed")
    assert failed["failure"] == "other" and "could not read" in failed["error"] and "was" not in failed["text"]


@pytest.mark.parametrize("kind", ["local_agent", "local_bash"])
async def test_claude_reports_on_what_it_left_at_work(suba: Harness, kind: str) -> None:
    suba.mode("claude", kind)
    await suba.start()
    suba.app.say("hello")
    await suba.until(lambda: suba.app.answers() and suba.app.live.get(suba.app.answers()[0]["id"], {}).get(3) == "ECHO hello")
    await asyncio.sleep(3 * run.GRACE_S)
    suba.release("background")
    assert (await suba.ends())["text"] == f"ECHO hello\n\n{kind} KIWI"


async def test_claude_is_not_kept_by_a_command_that_never_ends(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(run, "COMMANDS_S", 0.5)
    suba.mode("claude", "local_bash")
    await suba.start()
    assert await suba.exchange("hello") == "ECHO hello"


async def test_what_claude_waits_for_can_be_stopped(suba: Harness) -> None:
    suba.mode("claude", "local_agent")
    await suba.start()
    suba.app.say("hello")
    await suba.until(lambda: suba.app.answers() and suba.app.live.get(suba.app.answers()[0]["id"], {}).get(3) == "ECHO hello")
    await suba.service.stop("main")
    assert (await suba.ends("stopped"))["text"] == "ECHO hello"


async def test_what_claude_waits_for_ends_with_the_time_of_a_turn(suba: Harness) -> None:
    suba.mode("claude", "local_agent")
    await suba.start()
    suba.engine.timeout_s = 1.5
    suba.app.say("hello")
    failed = await suba.ends("failed")
    assert (failed["failure"], failed["text"]) == ("timeout", "ECHO hello")


@pytest.mark.parametrize(("agent", "model", "expected"), [
    ("claude", "opus", "--model opus --effort low"), ("agy", "gemini-3.8-flash-high", "--model gemini-3.8-flash-low"),
    ("opencode", "test/one", "--model test/one#low"), ("codex", "gpt", '-m gpt -c model_reasoning_effort="low" --extra')])
async def test_effort_and_model(suba: Harness, agent: str, model: str, expected: str) -> None:
    suba.configure(backends={"codex": {"extra_args": ["--extra"]}})
    await suba.start(agent, effort="low", models=f'{{"{agent}": "{model}"}}')
    await suba.exchange("hello")
    arguments = " ".join(suba.calls()[0]["args"])
    assert expected in arguments and (agent != "agy" or "--effort" not in arguments)
    assert suba.app.answers()[0]["model"] == ("claude-test" if agent == "claude" else model)


async def test_opencode_drops_an_effort_the_model_does_not_have(suba: Harness) -> None:
    suba.mode("opencode", "no-variant")
    await suba.start("opencode", effort="max", models='{"opencode": "test/one"}')
    await suba.exchange("hello")
    assert "test/one" in suba.calls()[-1]["args"]


async def test_changing_cli_hands_over_only_what_it_missed(suba: Harness) -> None:
    await suba.start()

    async def ask(text: str, backend: str) -> str:
        suba.store._db.execute("UPDATE agents SET backend = ?", (backend,))
        await suba.exchange(text)
        return str(suba.calls()[-1]["prompt"])

    await ask("my cat is called Pixel", "claude")
    assert "User: my cat is called Pixel\n\nclaude: ECHO my cat is called Pixel" in await ask("hello codex", "codex")
    back = await ask("hello claude", "claude")
    assert "User: hello codex\n\ncodex: ECHO hello codex" in back and "Pixel" not in back
    assert "missed" not in back and "hello codex" not in await ask("again", "claude")


async def test_each_conversation_is_its_own(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("in one", conversation="one")
    await suba.exchange("in two", conversation="two")
    assert [call["session"] for call in suba.calls()] == [None, None]
    assert "in one" not in suba.calls()[1]["prompt"]


async def test_too_long_a_past_is_cut_and_written_whole(suba: Harness) -> None:
    await suba.start()
    for number in range(3):
        await suba.exchange(f"SAY {number}" + "x" * 20_000)
    suba.store._db.execute("UPDATE agents SET backend = 'codex'")
    await suba.exchange("continue")
    prompt = suba.calls("codex")[0]["prompt"]
    transcript = suba.paths.agent("assistant") / "conversations" / "main.txt"
    assert "beginning is omitted" in prompt and str(transcript) in prompt and len(prompt) < CONTEXT_CHARS + 1000
    assert "0xx" not in prompt and "claude: 2xx" in prompt
    assert transcript.read_text().count("x" * 20_000) == 6 and transcript.stat().st_mode & 0o777 == 0o600
    await suba.service.delete("main")
    assert not transcript.exists()


@AGENTS
async def test_changed_files_open_the_next_message(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    user = suba.paths.workspace / "USER.md"
    await suba.exchange(f"WRITE {user} Alex likes tea")  # its own edit is not sent back to it
    await suba.exchange("one")
    assert "tea" not in suba.calls()[-1]["prompt"]
    (suba.paths.workspace / "MEMORY.md").write_text("The server is called Nova")
    (suba.paths.agent("assistant") / "SOUL.md").write_text("Speak like a pirate")
    await suba.exchange("two")
    prompt = suba.calls()[-1]["prompt"]
    assert "The server is called Nova" in prompt and "pirate" in prompt and "tea" not in prompt
    instructions = (suba.paths.agent("assistant") / "AGENTS.md").read_text()
    assert "You are Assistant" in instructions and "Alex likes tea" in instructions


@pytest.mark.parametrize(("answer", "title"), [
    ("SAY It is up.\\n\\nTITLE: Server status", "Server status"), ("SAY It is up.\\n**TITLE: Server status**", "Server status"),
    ("SAY It is up.", "SAY It is up.")])
async def test_the_first_answer_names_the_conversation(suba: Harness, answer: str, title: str) -> None:
    await suba.start()
    suba.app.say(answer)
    await suba.until(lambda: suba.app.rows["conversations"])
    assert suba.app.rows["conversations"]["main"]["title"] == " ".join(answer.split())[:60]
    assert (await suba.ends())["text"] == "It is up."
    assert suba.app.rows["conversations"]["main"]["title"] == title
    assert "no title yet" in suba.calls()[0]["prompt"]
    await suba.exchange("again")
    assert "no title yet" not in suba.calls()[1]["prompt"]
    assert suba.app.rows["conversations"]["main"]["title"] == title


@pytest.mark.parametrize(("answer", "text", "title"), [
    ("It is up.\\n\\nTITLE: Server status", "It is up.", "Server status"),
    ("It is up.\\nTITLE: Server status\\n", "It is up.", "Server status"),
    ("Write:\\n```\\nTITLE: Dune\\n```", "Write:\n```\nTITLE: Dune\n```", None),
    ("The line\\nTITLE: Dune\\nis wrong", "The line\nTITLE: Dune\nis wrong", None)])
async def test_the_title_of_an_answer_in_two_parts(suba: Harness, answer: str, text: str, title: str | None) -> None:
    suba.mode("claude", "local_agent")
    await suba.start()
    suba.app.say(f"SAY {answer}")
    running = await suba.until(lambda: next((one for one in suba.engine._turns.values() if one.turn.run.result), None))
    late = App()
    late.connect(suba.service)
    await suba.until(lambda: late.live)
    for app in (suba.app, late):  # one that saw it being written, and one that arrives while Claude waits
        shown = "\n".join(part for part in app.live[running.turn.id].values() if isinstance(part, str))
        assert ("Server status" in shown, "Dune" in shown) == (False, title is None)
    await late.disconnect()
    suba.release("background")
    assert (await suba.ends())["text"] == f"{text}\n\nlocal_agent KIWI"
    if title:
        assert suba.app.rows["conversations"]["main"]["title"] == title


async def test_the_title_in_what_antigravity_glues(suba: Harness) -> None:
    suba.mode("agy", "parts")
    await suba.start("agy")
    suba.app.say("SAY Started.\\n\\nTITLE: Three sleepers")
    assert (await suba.ends())["text"] == "Started.\n\nIt has ended."
    assert suba.app.rows["conversations"]["main"]["title"] == "Three sleepers"


async def test_a_title_that_nobody_asked_for_is_neither_shown_nor_kept(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("SAY It is up.\\nTITLE: Server status")
    assert await suba.exchange("SAY It is down.\\nTITLE: Bad news") == "It is down."
    assert suba.app.rows["conversations"]["main"]["title"] == "Server status"


async def test_a_failed_first_answer_leaves_the_title_to_the_next_one(suba: Harness) -> None:
    suba.mode("claude", "crash")
    await suba.start()
    suba.app.say("hello")
    await suba.ends("failed")
    suba.mode("claude", "ok")
    await suba.exchange("SAY Fine.\\nTITLE: Greetings")
    assert suba.app.rows["conversations"]["main"]["title"] == "Greetings"


async def test_the_app_can_come_back_later(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("one")
    await suba.app.disconnect()
    copy = {table: dict(rows) for table, rows in suba.app.rows.items()}
    suba.service.send("other", "offline", "two")
    await suba.until(lambda: not suba.engine.workers)
    assert suba.app.rows == copy
    suba.app.connect(suba.service)
    assert (await suba.ends(conversation="other"))["text"] == "ECHO two"
    changes = [event for event in suba.app.log if event.name == "change"]
    assert changes[-1].data["messages"][0]["id"] == "offline"  # a single change for it all
    assert "main" not in {row["id"] for row in changes[-1].data["conversations"]}
