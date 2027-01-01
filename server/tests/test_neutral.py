"""Neutral agents: nothing of Suba in their context, and a first message that the user wrote once and for all."""

import json
from typing import Any

import pytest

from suba.config import BACKENDS

from .conftest import Harness
from .test_api import refused

AGENTS = pytest.mark.parametrize("agent", BACKENDS)
PROMPT = "You only speak in rhymes.\n\n" + "A long line of the prompt.\n" * 700 + "SAY ready"


async def neutral(suba: Harness, agent: str = "claude", **more: Any) -> Any:
    """A client, once there is a neutral agent `rhymes`."""
    await suba.start()
    client = await suba.client()
    made = await client.call("POST", "/agents", {
        "name": "Rhymes", "backend": agent, "neutral": True, "instructions": PROMPT, **more})
    assert (made["id"], made["neutral"], made["instructions"].strip()) == ("rhymes", True, PROMPT)
    return client


async def opens(client: Any, conversation: str = "new", **more: Any) -> Any:
    return await client.call("POST", f"/conversations/{conversation}/messages",
                             {"id": f"{conversation}-opening", "agent": "rhymes", "opening": True, **more})


@AGENTS
async def test_it_is_given_its_prompt_and_nothing_else(suba: Harness, agent: str) -> None:
    client = await neutral(suba, agent)
    await opens(client)
    assert (await suba.ends(conversation="new"))["text"] == "ready"
    assert suba.calls()[-1]["prompt"].strip() == PROMPT  # not cut, without the date nor a word on the title
    await client.say("And now?", "new")
    await suba.ends(conversation="new")
    call = suba.calls()[-1]
    assert call["prompt"].strip() == "And now?" and call["session"]
    folder = suba.paths.agent("rhymes")
    assert (folder / "AGENTS.md").read_text() == ""
    assert not (folder / ".agents" / "skills").exists() and not (folder / ".claude" / "skills").exists()
    assert json.loads((folder / ".claude" / "suba-mcp.json").read_text()) == {"mcpServers": {}}
    assert json.loads((folder / ".agents" / "mcp_config.json").read_text()) == {"mcpServers": {}}
    assert json.loads((folder / ".opencode" / "opencode.json").read_text())["mcp"] == {"servers": {}}
    assert "mcp_servers" not in (folder / ".codex" / "config.toml").read_text()
    assert "event.system.length = 0" in (folder / ".opencode" / "plugin" / "suba-neutral.js").read_text()


async def test_the_app_is_not_given_the_prompt(suba: Harness) -> None:
    client = await neutral(suba)
    await opens(client)
    answer = await suba.ends(conversation="new")
    first, second = suba.app.messages("new")
    assert (first["id"], first["opening"], first["text"], first["turn"]) == ("new-opening", True, "", answer["id"])
    assert second["id"] == answer["id"]
    row = suba.app.rows["conversations"]["new"]
    assert (row["title"], row["preview"], row["agent"]) == ("Rhymes", "ready", "rhymes")
    assert (await client.call("GET", "/search?q=rhymes"))["found"][0].get("message") is None  # only by its title
    assert not any(found.get("message") == "new-opening"
                   for found in (await client.call("GET", "/search?q=prompt"))["found"])
    # Sent again by an app that did not hear the answer, it is received once.
    await opens(client)
    assert len(suba.app.messages("new")) == 2 and len(suba.calls()) == 1


async def test_a_message_that_comes_first_goes_after_the_prompt(suba: Harness) -> None:
    """From the share sheet, a shortcut, or an app that does not know of neutral agents."""
    client = await neutral(suba)
    await client.say("SAY both", "new", agent="rhymes")
    assert (await suba.ends(conversation="new"))["text"] == "both"
    assert suba.calls()[-1]["prompt"].strip() == f"{PROMPT}\n\nSAY both"
    assert [message.get("opening") for message in suba.app.messages("new")] == [True, False, None]


@AGENTS
async def test_a_new_session_is_given_the_prompt_again(suba: Harness, agent: str) -> None:
    """As it was when the conversation began."""
    client = await neutral(suba, agent)
    await opens(client)
    await suba.ends(conversation="new")
    await client.call("PATCH", "/agents/rhymes", {"instructions": "Another prompt"})
    other = "codex" if agent == "claude" else "claude"
    await client.call("PATCH", "/conversations", {"ids": ["new"], "backend": other})
    await client.say("And now?", "new")
    await suba.ends(conversation="new")
    call = suba.calls()[-1]
    assert call["agent"] == other and PROMPT in call["prompt"] and call["prompt"].endswith("And now?")
    assert "Another prompt" not in call["prompt"]


async def test_the_tools_of_suba_are_a_choice(suba: Harness) -> None:
    client = await neutral(suba, suba_tools=True)
    await client.call("PATCH", "/agents/rhymes", {
        "instructions": 'TOOL show {"type": "buttons", "options": ["a", "b"]}'})
    await opens(client)
    answer = await suba.ends(conversation="new")
    assert [block["type"] for block in answer["blocks"]] == ["buttons"]
    server = json.loads((suba.paths.agent("rhymes") / ".claude" / "suba-mcp.json").read_text())["mcpServers"]["suba"]
    assert server["args"][-1] == "show,ask_user,send"
    await client.say('TOOL task {"action": "list"}', "new")
    assert "task" in (await suba.ends(conversation="new"))["text"]
    await client.say('TOOL show {"type": "secret", "name": "MAIL", "why": "x"}', "new")
    assert "not given any secret" in (await suba.ends(conversation="new"))["text"]


async def test_its_answer_is_left_as_it_is(suba: Harness) -> None:
    client = await neutral(suba)
    await opens(client)
    await suba.ends(conversation="new")
    await client.say("SAY Yes\\nTITLE: Not a title", "new")
    assert (await suba.ends(conversation="new"))["text"] == "Yes\nTITLE: Not a title"
    assert suba.app.rows["conversations"]["new"]["title"] == "Rhymes"


async def test_a_path_is_not_a_command(suba: Harness) -> None:
    client = await neutral(suba)
    await opens(client)
    await suba.ends(conversation="new")
    await client.say("/etc/hosts", "new")
    await suba.ends(conversation="new")
    assert suba.calls()[-1]["prompt"].startswith("(")  # the time


async def test_what_is_refused(suba: Harness) -> None:
    client = await neutral(suba)
    await client.call("POST", "/agents", {"name": "Plain"})
    for method, path, body in (
            ("POST", "/agents", {"name": "Empty", "neutral": True}),
            ("PATCH", "/agents/rhymes", {"instructions": " "}),
            ("POST", "/conversations/x/messages", {"id": "x1", "opening": True}),
            ("POST", "/conversations/x/messages", {"id": "x1", "agent": "plain", "opening": True}),
            ("POST", "/conversations/x/messages", {"id": "x1", "agent": "rhymes", "opening": True, "text": "more"}),
            ("POST", "/incognito", {"id": "x", "agent": "rhymes"})):
        await refused(client.call(method, path, body), "invalid", 400)
    await suba.exchange("hello")
    await refused(client.call("PATCH", "/conversations", {"ids": ["main"], "agent": "rhymes"}), "invalid", 400)
    await refused(client.call("POST", "/conversations/main/messages", {"id": "x1", "opening": True}), "invalid", 400)
    # Nobody would answer the conversations and the tasks that ask for no agent.
    await client.call("DELETE", "/agents/plain")
    await refused(client.call("DELETE", "/agents/assistant"), "conflict", 409)
    await refused(client.call("PATCH", "/agents/assistant", {"neutral": True}), "conflict", 409)


async def test_it_is_never_the_default_agent(suba: Harness) -> None:
    client = await neutral(suba)
    await client.call("PATCH", "/agents/rhymes", {"position": 0})
    await suba.exchange("hello")
    assert suba.app.rows["conversations"]["main"]["agent"] == "assistant"
    await opens(client)
    await suba.ends(conversation="new")
    await client.call("DELETE", "/agents/rhymes")
    assert suba.app.rows["conversations"]["new"]["agent"] == "assistant"
    await client.say("And now?", "new")
    await suba.ends(conversation="new")
    assert PROMPT in suba.calls()[-1]["prompt"]


async def test_back_to_an_agent_like_the_others(suba: Harness) -> None:
    client = await neutral(suba)
    await opens(client)
    await suba.ends(conversation="new")
    await client.call("PATCH", "/agents/rhymes", {"neutral": False, "instructions": "Be salty."})
    await client.say("And now?", "new")
    await suba.ends(conversation="new")
    prompt = suba.calls()[-1]["prompt"]
    assert "You are Rhymes" in prompt and "Be salty." in prompt
    assert not (suba.paths.agent("rhymes") / ".opencode" / "plugin" / "suba-neutral.js").exists()


async def test_no_memory_is_read_nor_written(suba: Harness) -> None:
    await neutral(suba, memory=True, memory_write=True)
    agent = suba.store.agent("rhymes")
    agents = suba.engine.agents
    assert agent is not None and agent.memory and not agent.writes_memory and not agent.has_own_memory
    assert agents.files(agent) == agents.readable(agent) == agents.skills(agent) == {}
