"""A turn that ran out of quota runs again by itself when the subscription has room."""

import json
import sqlite3
import time
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path

import pytest

from suba import comeback
from suba.turn import Turn
from suba.usage import Window

from .conftest import Harness

HOUR = 3600.0


@pytest.fixture(autouse=True)
def quick(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(comeback, "_CHECK_S", 0.05)


def returns(suba: Harness, monkeypatch: pytest.MonkeyPatch, *windows: Window) -> None:
    """What the CLI says of its quota."""
    async def usage(reported: object) -> list[Window]:
        return list(windows)

    monkeypatch.setattr(suba.engine.backends["claude"], "usage", usage)


async def out_of_quota(suba: Harness, *texts: str) -> None:
    suba.mode("claude", "quota")
    for number, text in enumerate(texts, 1):
        suba.app.say(text)
        await suba.ends("failed")
        await suba.until(lambda number=number: sum(bool(answer["retry_at"]) for answer in suba.app.answers()) == number)


def time_passes(suba: Harness) -> None:
    suba.store._db.execute("UPDATE messages SET retry_at = 1 WHERE retry_at IS NOT NULL")


async def test_it_runs_again_when_the_quota_returns(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    back = time.time() + 2 * HOUR
    returns(suba, monkeypatch, Window("week", 40, back + 100 * HOUR), Window("5 h", 100, back))
    await out_of_quota(suba, "one", "two")
    assert [answer["retry_at"] for answer in suba.app.answers()] == [pytest.approx(back + 60)] * 2
    suba.mode("claude", "ok")
    time_passes(suba)
    await suba.until(lambda: sorted(suba.app.texts()) == ["ECHO one", "ECHO two", "one", "two"])
    # One after the other, in the order they were asked.
    assert [call["prompt"].splitlines()[-1] for call in suba.calls()[2:]] == ["one", "two"]
    assert not any(answer["retry_at"] for answer in suba.app.answers())


async def test_it_survives_a_restart(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    returns(suba, monkeypatch, Window("5 h", 100, time.time() + HOUR))
    await out_of_quota(suba, "one")
    suba.mode("claude", "ok")
    await suba.stop()
    # While it is stopped: it could otherwise run again just before, and be cut by the restart.
    with closing(sqlite3.connect(suba.paths.database)) as database, database:
        database.execute("UPDATE messages SET retry_at = 1 WHERE retry_at IS NOT NULL")
    await suba.start()
    await suba.until(lambda: "ECHO one" in suba.app.texts())


async def test_it_waits_again_when_there_is_still_no_room(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    returns(suba, monkeypatch, Window("5 h", 100, time.time() - HOUR))  # a date that is already past
    await out_of_quota(suba, "one")
    time_passes(suba)
    await suba.works(2)
    await suba.until(lambda: (suba.app.answers()[0]["retry_at"] or 0) > time.time() + 200)
    assert len(suba.calls()) == 2  # and not in a loop


@pytest.mark.parametrize("windows", [
    [], [Window("5 h", 100)], [Window("5 h", 60, 1e12)], [Window("week", 100, time.time() + 90 * HOUR)]])
async def test_when_nobody_can_say_or_it_is_too_far(suba: Harness, monkeypatch: pytest.MonkeyPatch,
                                                    windows: list[Window]) -> None:
    await suba.start()
    returns(suba, monkeypatch, *windows)
    suba.mode("claude", "quota")
    at_rest = len(suba.engine._tasks)
    suba.app.say("one")
    await suba.ends("failed")
    await suba.until(lambda: len(suba.engine._tasks) == at_rest)  # it has asked, and decided
    assert suba.app.answers()[0]["retry_at"] is None


GEMINI, OTHERS = {"id": "gemini-5h", "window": "5h"}, {"id": "3p-weekly", "window": "weekly"}


@pytest.mark.parametrize(("model", "hours"), [
    ("gemini-3.8-flash-high", 2), ("claude-opus-5", 9), ("gpt-oss-120b", 9), ("orchestrator", 9), (None, 9)])
async def test_the_quota_of_the_other_models_does_not_count(suba: Harness, monkeypatch: pytest.MonkeyPatch,
                                                            model: str | None, hours: int) -> None:
    now = time.time()

    async def query(*arguments: str, **_: object) -> tuple[int, str]:
        assert arguments == ("usage", "--json")
        return 0, json.dumps({"command": {"data": {"groups": [
            {"name": name, "buckets": [{**bucket, "remaining_fraction": 0, "reset_time":
                                        datetime.fromtimestamp(now + left * HOUR, UTC).isoformat()}]}
            for name, bucket, left in (("Gemini Models", GEMINI, 2), ("Claude and GPT models", OTHERS, 9))]}}})

    await suba.start()
    agy = suba.engine.backends["agy"]
    monkeypatch.setattr(agy, "query", query)
    assert await comeback._returns_at(Turn("t", agy, str, Path(), {}, 1, model)) == pytest.approx(now + hours * HOUR, abs=1)


@pytest.mark.parametrize(("model", "known"), [("opencode-go/kimi-k3#high", True), (None, True), ("openai/gpt-5", False)])
async def test_the_limits_of_go_are_for_its_models(suba: Harness, monkeypatch: pytest.MonkeyPatch,
                                                   model: str | None, known: bool) -> None:
    async def query(*arguments: str, **_: object) -> tuple[int, str]:
        return 0, json.dumps({"data": {"go": {"weekly": {"percent": 100, "resetsAt": 1893456000000}}}})

    await suba.start()
    opencode = suba.engine.backends["opencode"]
    monkeypatch.setattr(opencode, "query", query)
    back = await comeback._returns_at(Turn("t", opencode, str, Path(), {}, 1, model))
    assert back == (1893456000 if known else None)


async def test_the_user_goes_on_without_it(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    returns(suba, monkeypatch, Window("5 h", 100, time.time() + HOUR))
    await out_of_quota(suba, "one")
    client = await suba.client()
    await client.call("POST", "/conversations/main/stop")
    await suba.until(lambda: not suba.app.answers()[0]["retry_at"])
    await out_of_quota_again(suba)
    # Another CLI does it now: there is nothing left to do later.
    suba.service.retry(suba.app.answers()[0]["id"], "codex")
    assert (await suba.ends())["retry_at"] is None
    # A new message that gets its answer replaces the ones that wait.
    suba.store.update_conversations(["main"], {"backend": None})
    suba.app.say("two")
    await suba.ends("failed")
    await suba.until(lambda: suba.app.answers()[-1]["retry_at"])
    suba.store.update_conversations(["main"], {"backend": "codex"})
    await suba.exchange("three")
    await suba.until(lambda: not any(answer["retry_at"] for answer in suba.app.answers()))


async def out_of_quota_again(suba: Harness) -> None:
    suba.service.retry(suba.app.answers()[0]["id"])
    await suba.until(lambda: suba.app.answers()[0]["retry_at"])
