"""Neutral agents out of an ordinary conversation: the scheduled tasks, and incognito."""

import json
from typing import Any

import pytest

from suba.config import BACKENDS

from .conftest import Harness
from .test_api import refused
from .test_blocks import tool
from .test_incognito import Screen
from .test_neutral import PROMPT, neutral
from .test_rewind import anywhere
from .test_tasks import add, once, ran, runs

AGENTS = pytest.mark.parametrize("agent", BACKENDS)


def given(suba: Harness) -> str:
    return str(suba.calls()[-1]["prompt"]).strip()


@AGENTS
async def test_each_run_begins_with_the_prompt(suba: Harness, agent: str) -> None:
    client = await neutral(suba, agent)
    task = add(suba, "SAY the news", agent_id="rhymes")
    assert (await ran(suba, task))["last"]["result"] == "succeeded"
    assert given(suba) == f"{PROMPT}\n\nSAY the news"
    conversation = runs(suba)[0]["id"]
    opening, answer = suba.app.messages(conversation)
    assert (opening["opening"], opening["text"]) == (True, "")
    assert (answer["text"], answer["kind"], answer["fresh"]) == ("the news", "task", False)
    # The user goes on in the session of the run, which has the prompt.
    await client.say("tell me more", conversation)
    await suba.ends(conversation=conversation)
    assert given(suba) == "tell me more" and suba.calls()[-1]["session"]
    # Another session has it too, and the exchanges.
    other = "codex" if agent == "claude" else "claude"
    await client.call("PATCH", "/conversations", {"ids": [conversation], "backend": other})
    await client.say("And now?", conversation)
    await suba.ends(conversation=conversation)
    assert given(suba).startswith(f"{PROMPT}\n\n(What was said") and "(task): the news" in given(suba)
    await ran(suba, task)
    assert len(runs(suba)) == 2 and given(suba) == f"{PROMPT}\n\nSAY the news"


async def test_runs_together(suba: Harness) -> None:
    client = await neutral(suba)
    task = add(suba, "SAY the news", agent_id="rhymes", runs="together")
    await ran(suba, task)
    await ran(suba, task)
    row, = runs(suba)
    assert given(suba) == f"{PROMPT}\n\nSAY the news" and suba.calls()[-1]["session"] is None
    assert [message.get("opening") for message in suba.app.messages(row["id"])] == [True, None, None]  # kept once
    # A new prompt counts for the next run, which begins anew, and for what follows it.
    await client.call("PATCH", "/agents/rhymes", {"instructions": "Another prompt"})
    await ran(suba, task)
    assert given(suba) == "Another prompt\n\nSAY the news"
    await client.call("PATCH", "/conversations", {"ids": [row["id"]], "backend": "codex"})
    await client.say("And now?", row["id"])
    await suba.ends(conversation=row["id"])
    assert given(suba).startswith("Another prompt\n\n(What was said") and PROMPT not in given(suba)


async def test_runs_that_follow_each_other(suba: Harness) -> None:
    client = await neutral(suba)
    task = add(suba, "SAY the news", agent_id="rhymes", runs="following")
    await ran(suba, task)
    row, = runs(suba)
    await client.say("shorter", row["id"])
    await suba.ends(conversation=row["id"])
    await ran(suba, task)
    assert given(suba) == (f"{PROMPT}\n\nclaude (task): the news\n\nUser: shorter\n\nclaude: ECHO shorter\n\nSAY the news")
    await client.say("And now?", row["id"])
    await suba.ends(conversation=row["id"])
    assert PROMPT not in given(suba) and "(task): the news" in given(suba)  # its session has the prompt


async def test_a_run_always_says_something(suba: Harness) -> None:
    """Nobody told it how to say nothing."""
    await neutral(suba)
    done = await ran(suba, add(suba, "SAY [SILENT]", agent_id="rhymes"))
    row, = runs(suba)
    assert done["last"]["message"] and suba.app.texts(row["id"]) == ["", "[SILENT]"]


async def test_the_fallback_gets_the_prompt(suba: Harness) -> None:
    suba.configure(fallback={"backend": "opencode", "model": "test/two"})
    await neutral(suba)
    suba.mode("claude", "quota")
    await ran(suba, add(suba, "SAY the news", agent_id="rhymes"))
    call = suba.calls()[-1]
    assert call["agent"] == "opencode" and call["prompt"].strip() == f"{PROMPT}\n\nSAY the news"


async def test_a_task_goes_to_a_neutral_agent(suba: Harness) -> None:
    """It gets a conversation of its own: the one that it had began with another agent."""
    client = await neutral(suba)
    await suba.exchange(tool("task", action="create", name="News", schedule="0 8 * * *", prompt="SAY x", agent="rhymes"))
    assert next(task for task in suba.store.tasks() if task.name == "News").agent_id == "rhymes"
    task = add(suba, "SAY the news", runs="following")
    await ran(suba, task)
    await client.call("PATCH", f"/tasks/{task.id}", {"agent": "rhymes"})
    await ran(suba, task)
    first, second = runs(suba)
    assert (first["agent"], second["agent"]) == ("assistant", "rhymes")
    assert given(suba) == f"{PROMPT}\n\nSAY the news"


async def test_what_no_agent_wrote_then_the_user(suba: Harness) -> None:
    """A command and a reminder start no agent: it gets its prompt with the first words of the user."""
    suba.configure("TOKEN=very-secret-value\n")
    client = await neutral(suba, secrets=["TOKEN"])
    await ran(suba, add(suba, command="echo ${TOKEN:-none}", agent_id="rhymes"))
    row, = runs(suba)
    assert suba.app.texts(row["id"]) == ["none"] and not suba.calls()
    await client.say("SAY why", row["id"])
    assert (await suba.ends(conversation=row["id"]))["text"] == "why"
    assert given(suba).startswith(PROMPT) and given(suba).endswith("SAY why") and given(suba).count(PROMPT) == 1


async def test_a_task_without_its_prompt_says_so(suba: Harness) -> None:
    await neutral(suba)
    (suba.paths.agent("rhymes") / "SOUL.md").unlink()
    assert (await ran(suba, add(suba, "SAY x", agent_id="rhymes")))["last"]["result"] == "failed"
    row, = runs(suba)
    assert "first message" in suba.app.messages(row["id"])[-1]["error"] and not suba.calls()


async def test_no_webhook(suba: Harness) -> None:
    suba.configure(webhooks={"deploy": {"prompt": "SAY live", "agent": "rhymes"}})
    await neutral(suba)
    await suba.suba.admin._runs.webhook("deploy", "{}")
    assert suba.app.rows["conversations"]["webhook-deploy"]["agent"] == "assistant"
    assert PROMPT not in given(suba)


@AGENTS
async def test_incognito(suba: Harness, agent: str) -> None:
    suba.configure("TOKEN=very-secret-value\n")
    client = await neutral(suba, agent, secrets=["TOKEN"])
    screen = Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost", "agent": "rhymes"})
    await client.call("POST", "/conversations/ghost/messages", {"id": "first", "opening": True})
    assert await screen.answered() == ["", "ready"]
    call = suba.calls()[-1]
    assert call["prompt"].strip() == PROMPT and "TOKEN" not in call["env"]
    arguments = " ".join(call["args"])
    assert {"claude": "--tools Read,Glob,Grep,WebSearch,WebFetch", "codex": "--sandbox read-only",
            "agy": '"deny": ["command(*)", "write_file(*)"', "opencode": "--auto"}[agent] in arguments
    assert "dangerously" not in arguments
    room = suba.paths.incognito / "ghost"
    assert (room / "AGENTS.md").read_text() == ""
    assert json.loads((room / ".claude" / "suba-mcp.json").read_text()) == {"mcpServers": {}}
    await client.say("SAY zanzibar", "ghost")
    assert (await screen.answered(2))[2:] == ["SAY zanzibar", "zanzibar"]
    assert given(suba) == "SAY zanzibar" and suba.calls()[-1]["session"]
    await client.call("DELETE", "/incognito/ghost")
    await suba.until(lambda: screen.over and not suba.store.expired())
    assert anywhere(suba, "zanzibar") == [] and not room.exists()


async def test_the_tools_of_suba_in_incognito(suba: Harness) -> None:
    client = await neutral(suba, suba_tools=True)
    screen = Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost", "agent": "rhymes"})
    await client.say("SAY both", "ghost")  # before any opening: the server puts it first
    assert await screen.answered() == ["", "SAY both", "both"]
    assert given(suba) == f"{PROMPT}\n\nSAY both"
    described = json.loads((suba.paths.incognito / "ghost" / ".claude" / "suba-mcp.json").read_text())
    assert described["mcpServers"]["suba"]["args"][-1] == "show,ask_user"


async def test_incognito_then_kept(suba: Harness) -> None:
    client = await neutral(suba)
    screen = Screen(suba)
    await client.call("POST", "/incognito", {"id": "ghost", "agent": "rhymes"})
    await client.call("POST", "/conversations/ghost/messages", {"id": "first", "opening": True})
    await screen.answered()
    await refused(client.call("POST", "/conversations/ghost/messages", {"id": "again", "opening": True}), "invalid", 400)
    await client.call("POST", "/incognito/ghost/keep")
    row = await suba.until(lambda: suba.app.rows["conversations"].get("ghost"))
    assert (row["agent"], row["title"]) == ("rhymes", "Rhymes")
    await client.say("And now?", "ghost")
    await suba.ends(conversation="ghost")
    prompt = given(suba)
    assert prompt.startswith(f"{PROMPT}\n\n(What was said") and "claude: ready" in prompt and prompt.count(PROMPT) == 1
    opening: Any = suba.app.messages("ghost")[0]
    assert (opening["id"], opening["opening"], opening["text"]) == ("first", True, "")


async def test_a_second_attempt_does_not_give_the_prompt_twice(suba: Harness) -> None:
    """The session that goes on after an error has it."""
    client = await neutral(suba)
    suba.mode("claude", "overloaded-after-action")
    await client.say("SAY both", "new", agent="rhymes")
    assert (await suba.ends(conversation="new"))["text"] == "both"
    first, second = suba.calls()
    assert first["prompt"].strip() == f"{PROMPT}\n\nSAY both" and second["session"]
    assert PROMPT not in second["prompt"] and second["prompt"].endswith("SAY both")
    (suba.fakes / "overloaded-after-action.once").unlink()
    await ran(suba, add(suba, "SAY the news", agent_id="rhymes"))
    first, second = suba.calls()[2:]
    assert first["prompt"].strip() == f"{PROMPT}\n\nSAY the news" and second["session"]
    assert second["prompt"].strip() == "SAY the news"


async def test_a_second_attempt_at_the_prompt_alone(suba: Harness) -> None:
    client = await neutral(suba)
    suba.mode("claude", "overloaded-after-action")
    await client.call("POST", "/conversations/new/messages", {"id": "first", "agent": "rhymes", "opening": True})
    assert (await suba.ends(conversation="new"))["text"] == "ready"
    assert PROMPT in suba.calls()[-1]["prompt"]


async def test_done_and_tell_a_neutral_agent(suba: Harness) -> None:
    """It hears of it only when the user wants it to."""
    client = await neutral(suba)
    for wake in (False, True):
        task = await once(suba, add(suba, text="Call Paul", schedule="2099-01-01 10:00", agent_id="rhymes"))
        await client.call("POST", f"/tasks/{task['id']}/done", {"wake": wake})
        if wake:
            await suba.ends(conversation=task["conversation"])
            assert given(suba).startswith(PROMPT) and "as done" in given(suba)
        else:
            assert len(suba.app.messages(task["conversation"])) == 1
