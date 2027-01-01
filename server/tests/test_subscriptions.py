"""Each CLI works with its subscription: never with a key in its place, and with the limits that it told."""

import time
from pathlib import Path
from typing import Any

import pytest

from suba import doctor, quotas
from suba.backends import Backend
from suba.backends.claude import Claude
from suba.config import load
from suba.run import Run

from .conftest import Harness
from .test_chat import AGENTS

HOUR = 3600.0
# What its documentation says of each CLI, and a key that is only for the scripts of the agent.
REPLACING = {
    "claude": ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_USE_BEDROCK"],
    "codex": ["CODEX_API_KEY", "OPENAI_BASE_URL"], "agy": ["AGY_ADC_AUTH"], "opencode": []}
ALL = sorted({"OPENAI_API_KEY", "GEMINI_API_KEY", "MAIL_TOKEN", *(name for names in REPLACING.values() for name in names)})


# ── a key in the place of the subscription ──


@AGENTS
async def test_a_secret_never_replaces_the_subscription(suba: Harness, agent: str, monkeypatch: pytest.MonkeyPatch) -> None:
    suba.configure("".join(f"{name}=value-of-{name}\n" for name in ALL))
    monkeypatch.setenv("CLAUDE_CODE_USE_VERTEX", "1")  # of the server itself, which no secret hides
    await suba.start(agent)
    client = await suba.client()
    await client.call("PATCH", "/agents/assistant", {"secrets": ALL})
    await suba.exchange("hello")
    env = suba.calls()[-1]["env"]
    assert [name for name in ALL if name not in env] == sorted(REPLACING[agent])
    assert ("CLAUDE_CODE_USE_VERTEX" in env) is (agent != "claude")
    with suba.engine.environment(suba.store.agents()[0]) as script:  # that of a task without any CLI
        assert set(ALL) <= set(script)


async def test_the_doctor_tells_of_a_secret_that_is_kept_away(suba: Harness) -> None:
    suba.configure("ANTHROPIC_API_KEY=a\nOPENAI_API_KEY=b\n")
    await suba.start()

    async def said() -> list[str]:
        backends = suba.engine.backends
        return [check.text for check in await doctor.report(load(suba.paths), suba.paths, backends) if "API_KEY" in check.text]

    assert len(await said()) == 1 and "ANTHROPIC_API_KEY" in (await said())[0] and "Claude" in (await said())[0]
    suba.configure("ANTHROPIC_API_KEY=a\n", backends={"claude": {"enabled": False}})
    await suba.restart()
    assert await said() == []


@pytest.mark.parametrize("agent", ["claude", "codex"])
async def test_a_cli_signed_in_with_a_key(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    backend = suba.engine.backends[agent]
    assert await backend.login_problem() == ""
    suba.mode(agent, "api-key")
    assert "API key" in await backend.login_problem()
    suba.mode(agent, "logged-out")
    assert await backend.login_problem() == "not logged in"
    suba.mode(agent, "no-method")  # a version that does not say it, or in other words
    assert await backend.login_problem() == ""


# ── the limits ──


def told(windows: dict[str, Any] | None = None, **more: object) -> dict[str, Any]:
    info = {"status": "allowed", **more, **({"unifiedWindows": windows} if windows else {})}
    return {"type": "rate_limit_event", "rate_limit_info": info}


async def limits(backend: Backend, reported: object) -> dict[str, tuple[float, object]]:
    return {window.label: (round(window.used, 1), window.reset) for window in await backend.usage(reported)}


async def test_claude_tells_its_limits_one_at_a_time(suba: Harness) -> None:
    claude, run, soon = Claude(load(suba.paths), suba.paths), Run("t", Path()), time.time() + HOUR
    claude.on_event(run, told({"five_hour": {"utilization": 0.4, "resetsAt": soon}}))
    claude.on_event(run, told({"seven_day": {"utilization": 0.7, "resetsAt": soon}}))
    assert await limits(claude, run.usage) == {"5 h": (40, soon), "week": (70, soon)}
    claude.on_event(run, told({"five_hour": {"status": "allowed", "resetsAt": soon}}))  # without its percentage
    claude.on_event(run, told(rateLimitType="seven_day", utilization=0.8, resetsAt=soon))
    assert await limits(claude, run.usage) == {"5 h": (40, soon), "week": (80, soon)}
    claude.on_event(run, told(rateLimitType="five_hour", status="rejected", resetsAt=soon))
    assert (run.usage["status"], run.usage["resetsAt"]) == ("rejected", soon)  # what the return of the quota reads


async def test_a_long_turn_does_not_bring_back_an_older_limit(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    claude, clock, soon = Claude(load(suba.paths), suba.paths), [time.time()], time.time() + HOUR
    monkeypatch.setattr("suba.backends.claude.time.time", lambda: clock[0])
    long, short = Run("long", Path()), Run("short", Path())
    claude.on_event(long, told({"five_hour": {"utilization": 0.4, "resetsAt": soon}}))
    clock[0] += 60
    claude.on_event(short, told({"five_hour": {"utilization": 0.6, "resetsAt": soon}}))
    known = claude.add_limits(claude.add_limits(None, short.usage), long.usage)
    assert await limits(claude, known) == {"5 h": (60, soon)}


async def test_an_odd_event_about_the_limits_is_harmless(suba: Harness) -> None:
    claude, run = Claude(load(suba.paths), suba.paths), Run("t", Path())
    for info in (None, "x", {"unifiedWindows": [1]}, {"unifiedWindows": {"five_hour": None}}, {"utilization": None}):
        claude.on_event(run, {"type": "rate_limit_event", "rate_limit_info": info})
    assert await limits(claude, run.usage) == {}


async def test_the_limits_of_former_turns_stay(suba: Harness) -> None:
    await suba.start()
    now = time.time()
    # As it was kept before each window had its date.
    suba.store.set_setting("quota_reported:claude", {"status": "allowed", "observed_at": now - HOUR, "unifiedWindows": {
        "five_hour": {"utilization": 0.9, "resetsAt": now + HOUR}, "seven_day": {"utilization": 0.7, "resetsAt": now + 9 * HOUR},
        "seven_day_opus": {"utilization": 1, "resetsAt": now - 60}}})  # it is over: this says nothing any more
    await suba.exchange("hello")
    client = await suba.client()
    await client.call("GET", "/usage")
    await suba.until(lambda: suba.store.setting("quotas"))
    found = next(one for one in (await client.call("GET", "/usage"))["backends"] if one["name"] == "claude")
    assert {window["label"]: window["used"] for window in found["windows"]} == {"5 h": 42, "week": 70}
    assert found["at"] == pytest.approx(now - HOUR)  # not newer than the oldest of them


async def test_a_reading_that_fails_keeps_the_last_one(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(quotas, "_FRESH_S", 0)
    await suba.start()
    client = await suba.client()

    async def read() -> dict[str, Any]:
        await client.call("GET", "/usage")
        await suba.until(lambda: not suba.suba.admin._quotas._refreshing)
        return {name: one for name, one in suba.store.setting("quotas").items() if name != "claude"}

    before = await read()
    assert all(before[name]["windows"] for name in ("codex", "agy", "opencode"))
    for agent in before:
        suba.mode(agent, "usage-fails")
    assert await read() == before
    suba.mode("opencode", "no-go")  # it answers, and there is no limit
    assert (await read())["opencode"]["windows"] == []


async def test_another_account_does_not_keep_the_limits_of_the_former(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await suba.exchange("hello")
    await client.call("GET", "/usage")
    await suba.until(lambda: suba.store.setting("quotas"))
    suba.app.say("HOLD it")  # with the former account
    await suba.works(2)
    await client.call("POST", "/backends/claude/login", {})
    await client.call("POST", "/backends/claude/login/code", {"code": "good#code"})
    await suba.until(lambda: suba.suba.admin.login("claude")["status"] == "done")
    suba.release("it")
    await suba.ends()
    assert not suba.store.setting("quota_reported:claude") and "claude" not in suba.store.setting("quotas")
    assert suba.store.setting("quotas")["codex"]["windows"]
    await suba.exchange("again")
    assert suba.store.setting("quota_reported:claude")["unifiedWindows"]
