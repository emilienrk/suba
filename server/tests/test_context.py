"""How full the session of a conversation is, as the app sees it."""

from typing import Any

import pytest

from suba.config import BACKENDS

from .conftest import Harness

AGENTS = pytest.mark.parametrize("agent", BACKENDS)
MEASURED = {"claude": {"tokens": 2000, "limit": 8000, "estimated": True},
            "agy": {"tokens": 3500, "limit": None, "estimated": True},
            "codex": {"tokens": 4000, "limit": 16000, "estimated": False},
            "opencode": {"tokens": 12000, "limit": 24000, "estimated": False}}


def context(suba: Harness) -> Any:
    return suba.app.rows["conversations"]["main"]["context"]


@AGENTS
async def test_the_context_follows_the_cli(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    other = "claude" if agent != "claude" else "agy"
    suba.app.say("HOLD it")
    await suba.works()
    assert context(suba) is None
    suba.release("it")
    await suba.ends()
    await suba.until(lambda: context(suba) == MEASURED[agent])
    assert (await client.call("GET", "/bootstrap"))["conversations"][0]["context"] == MEASURED[agent]
    # Each CLI has its own session, whether the conversation or its agent changes.
    await client.call("PATCH", "/conversations", {"ids": ["main"], "backend": other})
    await suba.until(lambda: context(suba) is None)
    await client.call("PATCH", "/conversations", {"ids": ["main"], "backend": None})
    await suba.until(lambda: context(suba) == MEASURED[agent])
    await client.call("PATCH", "/agents/assistant", {"backend": other})
    await suba.until(lambda: context(suba) is None)
    await suba.exchange("hello")
    assert context(suba) == MEASURED[other]


@pytest.mark.parametrize("agent", ["claude", "agy"])
async def test_after_compact_nothing_is_known(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    await suba.exchange("hello")
    assert await suba.exchange("/compact") == "Conversation compacted." and context(suba) is None
    await suba.exchange("again")
    assert context(suba) == MEASURED[agent]


async def test_clear_is_a_text_like_any_other(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    assert await suba.exchange("/clear") == "ECHO /clear" and context(suba) == MEASURED["claude"]
    assert suba.calls()[-1]["session"] and suba.calls()[-1]["prompt"].startswith("(")


async def test_a_stopped_turn_keeps_the_limit(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    suba.app.say("HOLD it")
    await suba.works(2)

    def acts() -> bool:  # its usage comes with its first action, after its first words
        steps = suba.app.live.get(suba.app.answers()[-1]["id"], {})
        return len(suba.app.answers()) == 2 and any(isinstance(step, dict) for step in steps.values())
    await suba.until(acts)
    await suba.service.stop("main")
    await suba.ends("stopped")
    assert context(suba) == {"tokens": 1000, "limit": 8000, "estimated": True}


async def test_a_lost_session_takes_its_context_away(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    session = suba.store.session("main", "assistant", "claude")
    assert session is not None
    suba.store.lose_session(session)
    suba.store.measured(session, MEASURED["codex"])  # a measure that comes too late
    await suba.until(lambda: context(suba) is None)


async def test_when_the_cli_does_not_answer(suba: Harness) -> None:
    suba.mode("opencode", "no-context")
    await suba.start("opencode")
    await suba.exchange("hello")
    assert context(suba) == {"tokens": 15, "limit": None, "estimated": True}


@AGENTS
async def test_incognito_too(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    seen: list[Any] = []
    suba.app.on_incognito = lambda data: seen.extend(row["context"] for row in data.get("conversations", ()))
    assert (await client.call("POST", "/incognito", {"id": "ghost"}))["conversations"][0]["context"] is None
    await client.say("hello", "ghost")
    await suba.until(lambda: MEASURED[agent] in seen)
