"""Neutral agents: nothing of Suba in their context, and a first message that the user wrote once and for all."""

import json
from typing import Any

import pytest

from suba.config import BACKENDS
from suba.context import CONTEXT_CHARS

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
    opencode = json.loads((folder / ".opencode" / "opencode.json").read_text())
    assert opencode["mcp"] == {"servers": {}}
    assert {"action": "question", "resource": "*", "effect": "deny"} in opencode["permissions"]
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
    assert call["agent"] == other and call["prompt"].startswith(f"{PROMPT}\n\n(What was said")
    assert call["prompt"].endswith("And now?") and call["prompt"].count("SAY ready") == 1
    assert "Another prompt" not in call["prompt"]


async def test_a_long_prompt_is_never_cut(suba: Harness) -> None:
    """It does not count in what is given of the exchanges."""
    client = await neutral(suba)
    long = "A long line of the prompt.\n" * (CONTEXT_CHARS // 20) + "SAY ready"
    await client.call("PATCH", "/agents/rhymes", {"instructions": long})
    await opens(client)
    await suba.ends(conversation="new")
    await client.say("SAY " + "x" * 30_000, "new")
    await suba.ends(conversation="new")
    await client.call("PATCH", "/conversations", {"ids": ["new"], "backend": "codex"})
    await client.say("And now?", "new")
    await suba.ends(conversation="new")
    prompt = suba.calls("codex")[-1]["prompt"]
    assert prompt.startswith(long + "\n\n") and prompt.count("SAY ready") == 1
    assert "claude: " + "x" * 30_000 in prompt and prompt.endswith("And now?")


async def test_a_lost_session_is_given_the_prompt_again(suba: Harness) -> None:
    client = await neutral(suba)
    await opens(client)
    await suba.ends(conversation="new")
    suba.mode("claude", "lost")
    await client.say("And now?", "new")
    assert (await suba.ends(conversation="new"))["notice"] == "new_session"
    assert suba.calls()[-1]["session"] is None and suba.calls()[-1]["prompt"].startswith(f"{PROMPT}\n\n(What was said")


async def test_going_back_to_the_first_message_keeps_the_prompt(suba: Harness) -> None:
    client = await neutral(suba)
    await client.say("SAY zanzibar", "new", agent="rhymes")
    await suba.ends(conversation="new")
    opening, question, answer = (message["id"] for message in suba.app.messages("new"))
    await refused(client.call("DELETE", f"/messages/{opening}"), "conflict", 409)
    await client.call("DELETE", f"/messages/{question}?through={answer}")
    await suba.until(lambda: [message["id"] for message in suba.app.messages("new")] == [opening])
    assert suba.app.messages("new")[0]["turn"] is None
    await client.say("SAY pemba", "new")
    assert (await suba.ends(conversation="new"))["text"] == "pemba"
    assert suba.calls()[-1]["prompt"].strip() == f"{PROMPT}\n\nSAY pemba"


async def test_an_opening_that_waits_cannot_be_taken_back(suba: Harness) -> None:
    client = await neutral(suba)
    suba.store.add_conversation("new", "rhymes", "Rhymes", titled=True)
    suba.store.receive("o", "new", PROMPT, opening=True)
    await refused(client.call("DELETE", "/messages/o"), "conflict", 409)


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


async def test_no_file_is_sent_without_the_tools_of_suba(suba: Harness) -> None:
    client = await neutral(suba)
    file = suba.home / "page.html"
    file.write_text("<p>")
    await opens(client)
    await suba.ends(conversation="new")
    await client.say(f"SAY Here:\\nMEDIA:{file}", "new")
    answer = await suba.ends(conversation="new")
    assert (answer["text"], answer["files"]) == (f"Here:\nMEDIA:{file}", [])
    await client.call("PATCH", "/agents/rhymes", {"suba_tools": True})
    await client.say(f"SAY Here:\\nMEDIA:{file}", "new")
    answer = await suba.ends(conversation="new")
    assert (answer["text"], [one["name"] for one in answer["files"]]) == ("Here:", ["page.html"])


@pytest.mark.parametrize(("agent", "given"), [
    ("claude", "\n/clear"), ("codex", "/clear"), ("opencode", "/clear"), ("agy", "(")])
async def test_a_text_is_not_a_command(suba: Harness, agent: str, given: str) -> None:
    client = await neutral(suba, agent)
    await opens(client)
    await suba.ends(conversation="new")
    await client.say("/clear", "new")
    await suba.ends(conversation="new")
    prompt = suba.calls()[-1]["prompt"]
    assert prompt.startswith(given) and prompt.endswith("/clear") and (agent == "agy" or prompt == given)


async def test_a_prompt_that_begins_like_a_command(suba: Harness) -> None:
    client = await neutral(suba)
    await client.call("PATCH", "/agents/rhymes", {"instructions": "/help"})
    await opens(client)
    await suba.ends(conversation="new")
    assert suba.calls()[-1]["prompt"] == "\n/help"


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


async def test_it_is_neutral_for_good(suba: Harness) -> None:
    client = await neutral(suba)
    await client.call("POST", "/agents", {"name": "Plain"})
    await refused(client.call("PATCH", "/agents/rhymes", {"neutral": False}), "conflict", 409)
    await refused(client.call("PATCH", "/agents/plain", {"neutral": True, "instructions": "x"}), "conflict", 409)
    assert (await client.call("PATCH", "/agents/rhymes", {"neutral": True, "name": "Verses"}))["name"] == "Verses"
    assert (await client.call("PATCH", "/agents/plain", {"neutral": False, "name": "Bare"}))["name"] == "Bare"


async def test_it_comes_after_the_others(suba: Harness) -> None:
    """An app that does not know of neutral agents takes the first one for the default one."""
    client = await neutral(suba)

    def order() -> list[str]:
        rows = suba.app.rows["agents"].values()
        return [row["id"] for row in sorted(rows, key=lambda row: row["position"])]

    await client.call("POST", "/agents", {"name": "Plain"})
    await suba.until(lambda: order() == ["assistant", "plain", "rhymes"])
    await client.call("PATCH", "/agents/rhymes", {"position": 0})
    await client.call("PATCH", "/agents/plain", {"position": 0})
    await suba.until(lambda: order() == ["plain", "assistant", "rhymes"])
    await client.call("PATCH", "/agents/plain", {"position": 2})
    await suba.until(lambda: order() == ["assistant", "plain", "rhymes"])


async def test_without_its_prompt_it_begins_nothing(suba: Harness) -> None:
    client = await neutral(suba)
    (suba.paths.agent("rhymes") / "SOUL.md").unlink()
    await refused(opens(client), "conflict", 409)
    await refused(client.say("hello", "new", agent="rhymes"), "conflict", 409)
    assert suba.store.conversation("new") is None


async def test_no_memory_is_read_nor_written(suba: Harness) -> None:
    await neutral(suba, memory=True, memory_write=True)
    agent = suba.store.agent("rhymes")
    agents = suba.engine.agents
    assert agent is not None and agent.memory and not agent.writes_memory and not agent.has_own_memory
    assert agents.files(agent) == agents.readable(agent) == agents.skills(agent) == {}
