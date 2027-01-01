"""What the agents consume, day after day: what each CLI says of it, then what is kept."""

import json
from pathlib import Path
from typing import Any

import pytest

from suba import db
from suba.backends import Backend
from suba.backends.agy import Agy
from suba.backends.claude import Claude
from suba.backends.codex import Codex
from suba.backends.opencode import OpenCode
from suba.config import BACKENDS, load
from suba.run import Run
from suba.store import Store
from suba.usage import Tokens

from .conftest import Harness
from .test_api import refused


async def spent(backend: Backend, events: list[dict[str, Any]], session: str | None = None, *,
                over: bool = True) -> dict[str, Tokens]:
    run = Run("t", Path(), "asked#high", session=session)
    for event in events:
        backend.on_event(run, event)
    if over and run.result is None:
        run.finish(True, "done")
    return await backend.spent(run)


def make[Kind: Backend](kind: type[Kind], suba: Harness) -> Kind:
    return kind(load(suba.paths), suba.paths)


# ── Claude ──


def said(name: str, output: int = 1, agent: str | None = None, model: str = "opus") -> dict[str, Any]:
    return {"type": "assistant", "parent_tool_use_id": agent, "message": {"id": name, "model": model, "content": [], "usage": {
        "input_tokens": 10, "output_tokens": output, "cache_read_input_tokens": 1000, "cache_creation_input_tokens": 100}}}


def stream(kind: str, **more: Any) -> dict[str, Any]:
    return {"type": "stream_event", "event": {"type": kind, **more}}


def result(output: int, session: dict[str, Any] | None = None, requests: int = 2) -> dict[str, Any]:
    return {"type": "result", "subtype": "success", "result": "ok", "modelUsage": session or {}, "usage": {
        "input_tokens": 10 * requests, "output_tokens": output, "cache_read_input_tokens": 1000 * requests,
        "cache_creation_input_tokens": 100 * requests}}


def whole(new: int, output: int, read: int = 0) -> dict[str, int]:
    return {"inputTokens": new, "outputTokens": output, "cacheReadInputTokens": read, "contextWindow": 200000}


async def test_claude_in_a_new_session(suba: Harness) -> None:
    claude = make(Claude, suba)
    # The session is the run: its agents are in there, and a second result replaces the first.
    events = [said("m1"), said("m1"), said("a1", agent="t1", model="haiku"),
              result(50, {"opus[1m]": whole(20, 50, 2000), "haiku": whole(10, 7)}),
              said("m2"), result(8, {"opus[1m]": whole(30, 58, 3000), "haiku": whole(10, 7)}, 1)]
    assert await spent(claude, events) == {"opus": Tokens(30, 58, 3000), "haiku": Tokens(10, 7)}


async def test_claude_in_a_resumed_session(suba: Harness) -> None:
    claude = make(Claude, suba)
    session = {"opus": whole(900000, 80000, 7000000)}  # everything since it began
    events = [said("m1"), said("m1"), said("m2"), result(50, session), said("m3"), result(8, session, 1)]
    assert await spent(claude, events, "s") == {"opus": Tokens(30, 58, 3000, 300)}
    # Its agents are only known by their messages, which do not tell their whole output.
    agent = said("a1", agent="t1", model="haiku")
    assert await spent(claude, [said("m1"), agent, agent, result(50, session, 1)], "s") == {
        "opus": Tokens(10, 50, 1000, 100), "haiku": Tokens(10, 1, 1000, 100, estimated=True)}
    # Nor does the result say what a summary took.
    summary = {"type": "system", "subtype": "compact_boundary"}
    assert await spent(claude, [summary, said("m1"), result(50, session, 1)], "s") == {
        "opus": Tokens(10, 50, 1000, 100, estimated=True)}


async def test_claude_without_a_result(suba: Harness) -> None:
    claude = make(Claude, suba)
    events = [stream("message_start", message=said("m1")["message"]), said("m1"),
              stream("message_delta", usage={"output_tokens": 240}), said("m1"),
              stream("message_start", message=said("m2")["message"])]
    assert await spent(claude, events, over=False) == {"opus": Tokens(20, 241, 2000, 200, estimated=True)}
    # After a crash, the last result may hold zeros.
    crash = {"type": "result", "subtype": "error_during_execution", "is_error": True, "modelUsage": {"opus": whole(0, 0)},
             "usage": {"input_tokens": 0, "output_tokens": 0}}
    assert await spent(claude, [*events, crash]) == {"opus": Tokens(20, 241, 2000, 200, estimated=True)}
    assert await spent(claude, [said("m1", 0, model="<synthetic>")]) == {}


# ── Codex ──


def counters(new: int, cached: int, output: int) -> dict[str, int]:
    return {"input_tokens": new + cached, "cached_input_tokens": cached, "output_tokens": output,
            "reasoning_output_tokens": output // 2, "total_tokens": new + cached + output}


def total(last: tuple[int, int, int], all_of_it: tuple[int, int, int]) -> dict[str, Any]:
    return {"type": "event_msg", "payload": {"type": "token_count", "info": {
        "last_token_usage": counters(*last), "total_token_usage": counters(*all_of_it)}}}


def record(name: str, *usage: int, model: str | None = None) -> dict[str, Any]:
    return {"type": "token_usage_record", "payload": {
        "response_id": name, "usage": counters(*usage), **({"model": model} if model else {})}}


TURN = {"type": "turn_context", "payload": {"model": "gpt"}}
END = {"type": "turn.completed", "usage": counters(9000, 9000, 9000)}


class Rollouts:
    def __init__(self, suba: Harness) -> None:
        self.folder = suba.home / ".codex" / "sessions" / "2026" / "01" / "01"
        self.folder.mkdir(parents=True)
        self.codex = make(Codex, suba)

    def write(self, session: str, *lines: dict[str, Any]) -> None:
        with (self.folder / f"rollout-2026-01-01T00-00-00-{session}.jsonl").open("a") as file:
            file.writelines(json.dumps(line) + "\n" for line in lines)

    async def run(self, session: str | None, then: str, *lines: dict[str, Any], fork: bool = False,
                  events: tuple[dict[str, Any], ...] = (END,)) -> dict[str, Tokens]:
        """`then` is the session that the CLI reports, and `lines` what it adds to its file."""
        run = Run("t", Path(), session=session, fork=fork)
        await self.codex.command(run, "hello")
        run.session_id = then
        self.write(then, *lines)
        for event in events:
            self.codex.on_event(run, event)
        return await self.codex.spent(run)


async def test_codex_counts_each_request_once(suba: Harness) -> None:
    files = Rollouts(suba)
    first = [TURN, total((100, 0, 10), (100, 0, 10)), total((100, 0, 10), (100, 0, 10)),  # told again
             total((20, 100, 5), (120, 100, 15))]
    assert await files.run(None, "a", *first) == {"gpt": Tokens(120, 15, 100)}
    # Resumed: what came before is not counted again, and its counters may go on, or start again.
    assert await files.run("a", "a", total((20, 100, 5), (120, 100, 15)), total((30, 200, 6), (150, 300, 21))) == {
        "gpt": Tokens(30, 6, 200)}
    assert await files.run("a", "a", TURN, total((40, 300, 7), (40, 300, 7))) == {"gpt": Tokens(40, 7, 300)}
    # A fork begins with a copy.
    copy = [json.loads(line) for line in next(files.folder.glob("*-a.jsonl")).read_text().splitlines()]
    assert await files.run("a", "b", *copy, total((1, 2, 3), (41, 302, 10)), fork=True) == {"gpt": Tokens(1, 3, 2)}


async def test_codex_with_its_records(suba: Harness) -> None:
    files = Rollouts(suba)
    lines = [TURN, record("r1", 100, 0, 10), total((100, 0, 10), (100, 0, 10)),
             record("summary", 500, 0, 50, model="mini"), total((0, 0, 0), (100, 0, 10))]
    assert await files.run(None, "a", *lines) == {"gpt": Tokens(100, 10), "mini": Tokens(500, 50)}
    assert await files.run("a", "a", record("r2", 1, 2, 3)) == {"gpt": Tokens(1, 3, 2)}


async def test_codex_when_it_does_not_end(suba: Harness) -> None:
    files = Rollouts(suba)
    assert await files.run(None, "a", TURN, record("r1", 100, 0, 10), events=()) == {
        "gpt": Tokens(100, 10, estimated=True)}
    failed = {"type": "turn.failed", "error": {"message": "quota"}}
    assert await files.run("a", "a", record("r2", 7, 0, 1), events=(failed,)) == {"gpt": Tokens(7, 1)}
    agent = {"type": "item.completed", "item": {"type": "collab_tool_call"}}
    assert await files.run("a", "a", record("r3", 7, 0, 1), events=(agent, END)) == {"gpt": Tokens(7, 1, estimated=True)}


async def test_codex_without_its_file(suba: Harness) -> None:
    codex = make(Codex, suba)
    assert await spent(codex, [END]) == {"asked#high": Tokens(9000, 9000, 9000)}
    assert await spent(codex, [END], "gone") == {}  # it is the usage of the whole session: nobody can tell this turn's


# ── opencode and Antigravity ──


async def test_opencode_adds_its_steps(suba: Harness) -> None:
    opencode = make(OpenCode, suba)

    def step(*tokens: int) -> dict[str, Any]:
        new, output, reasoning, read = tokens
        return {"type": "step_finish", "part": {"reason": "stop", "tokens": {
            "input": new, "output": output, "reasoning": reasoning, "cache": {"read": read, "write": 4}}}}

    assert await spent(opencode, [step(8743, 1, 99, 486), step(16, 3, 0, 9327)]) == {
        "asked": Tokens(8759, 103, 9813, 8)}
    agent = {"type": "tool_use", "part": {"id": "c", "tool": "subagent", "state": {"status": "completed"}}}
    assert (await spent(opencode, [agent, step(1, 1, 0, 0)]))["asked"].estimated


async def test_antigravity_adds_its_steps(suba: Harness) -> None:
    agy = make(Agy, suba)

    def step(index: int, kind: str, *tokens: int, **more: Any) -> dict[str, Any]:
        names = ("input_tokens", "output_tokens", "thinking_tokens", "cache_read_tokens")
        return {"event": "step_update", "step_update": {"step_index": index, "step_type": kind, "state": "DONE", **more, **(
            {"usage": dict(zip(names, tokens, strict=True))} if tokens else {})}}

    # From its documentation: the usage of the result is that of the whole conversation.
    events = [{"event": "init", "init": {"model": "gemini"}}, step(2, "agent_response", 5, 1, 0, 0),
              step(2, "agent_response", 10302, 582, 551, 8113), step(3, "checkpoint", 116, 7, 0, 0),
              {"event": "result", "result": {"status": "SUCCESS", "response": "ok", "usage": {"input_tokens": 99999}}}]
    assert await spent(agy, events) == {"gemini": Tokens(10418, 589, 8113)}
    events.insert(1, step(1, "subagent", subagent_info={"name": "reviewer"}))
    assert (await spent(agy, events))["gemini"].estimated


# ── what is kept ──


def kept(suba: Harness) -> list[dict[str, Any]]:
    return suba.store.usage_since("2000-01-01")


ONE_TURN = {"claude": ("claude-test", 1900, 300, 500, 400), "codex": ("gpt-x", 900, 100, 3000, 0),
            "opencode": ("", 20, 10, 0, 0), "agy": ("", 3000, 500, 2000, 0)}


@pytest.mark.parametrize("backend", BACKENDS)
async def test_each_turn_adds_to_its_day(suba: Harness, backend: str) -> None:
    await suba.start(backend)
    client = await suba.client()
    assert (await client.call("GET", "/usage/history"))["rows"] == []
    await suba.exchange("hello")
    await suba.exchange("again")
    found = await client.call("GET", "/usage/history?days=1")
    model, *counts = ONE_TURN[backend]
    names = ("input", "output", "cache_read", "cache_write")
    assert found["rows"] == [{"day": found["today"], "agent": "assistant", "backend": backend, "model": model,
                              "estimated": False, **{name: 2 * n for name, n in zip(names, counts, strict=True)}}]
    for days in ("0", "367", "x"):
        await refused(client.call("GET", f"/usage/history?days={days}"), "invalid", 400)


async def test_the_runs_that_do_not_end_count_too(suba: Harness) -> None:
    await suba.start()
    suba.app.say("HOLD it")
    await suba.works()
    await suba.until(lambda: any(isinstance(step, dict) for step in suba.app.live.get(suba.app.answers()[-1]["id"], {}).values()))
    await suba.service.stop("main")
    await suba.ends("stopped")
    [row] = kept(suba)
    assert (row["input"], row["output"], row["estimated"]) == (900, 100, True)


async def test_a_turn_that_goes_on_with_its_session_counts_once(suba: Harness) -> None:
    suba.mode("codex", "steer")
    await suba.start("codex")
    suba.app.say("first")
    await suba.works()
    suba.app.say("second")
    suba.release("steer")
    await suba.ends()
    assert len(suba.calls()) == 2
    requests = sum(path.read_text().count('"token_usage_record"') for path in (suba.paths.home.parent).rglob("rollout-*.jsonl"))
    assert requests and [(row["input"], row["output"]) for row in kept(suba)] == [(900 * requests, 100 * requests)]


async def test_a_turn_beside_the_chat_counts(suba: Harness) -> None:
    await suba.start()
    agent = suba.store.default_agent()
    assert agent is not None
    await suba.engine.ask("SAY hi", agent)
    assert [(row["agent"], row["input"]) for row in kept(suba)] == [("assistant", 1900)]


async def test_a_count_that_fails_costs_no_answer(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    monkeypatch.setattr(suba.store, "add_usage", lambda *_: 1 / 0)
    assert await suba.exchange("SAY hi") == "hi"


async def test_nothing_is_kept_of_an_incognito_conversation(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    ended: list[bool] = []
    suba.app.on_incognito = lambda data: ended.extend(
        message["status"] == "done" and message["role"] == "agent" for message in data.get("messages", ()))
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.say("hello", "ghost")
    await suba.until(lambda: any(ended))
    await client.call("POST", "/incognito/ghost/keep")
    assert suba.store.conversation("ghost") and kept(suba) == []


def test_a_deleted_agent_leaves_its_days_without_its_name(tmp_path: Path) -> None:
    store = Store(tmp_path / "data.db", print)
    for name in ("a", "b", "c"):
        store.add_agent(name, name.upper(), "claude")
    for name in ("a", "b", "c"):
        store.add_usage("2026-01-31", name, "claude", "opus", Tokens(1, 2, 3, 4, estimated=name == "b"))
    store.delete_agent("a")
    store.delete_agent("b")
    store.add_usage("2026-01-31", "b", "claude", "opus", Tokens(10))  # its last turn ended just after
    same = {"day": "2026-01-31", "backend": "claude", "model": "opus"}
    assert store.usage_since("2026-01-31") == [
        {**same, "agent": "", "input": 12, "output": 4, "cache_read": 6, "cache_write": 8, "estimated": True},
        {**same, "agent": "c", "input": 1, "output": 2, "cache_read": 3, "cache_write": 4, "estimated": False}]
    assert store.usage_since("2026-02-01") == []


def test_the_migration_only_adds(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    before = next(number for number, script in enumerate(db.MIGRATIONS) if "CREATE TABLE usage" in script)

    def schema(database: Any) -> dict[str, str]:
        return {row["name"]: row["sql"] for row in database.execute("SELECT name, sql FROM sqlite_master")}

    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:before])
        with_former = db.connect(file)
        former = schema(with_former)
        with_former.close()
    monkeypatch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:before + 1])
    database = db.connect(file)
    assert former.items() <= schema(database).items() and set(schema(database)) - set(former) == {"usage"}
    database.close()
