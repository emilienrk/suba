"""Half an emoji, which JSON can spell and UTF-8 cannot write: it must never make a conversation unreadable."""

import asyncio
from typing import Any

import pytest

from suba import wire
from suba.config import BACKENDS
from suba.events import Event

from .conftest import App, Harness
from .test_api import follow
from .test_blocks import block
from .test_push import FakeApple, apple, paired  # noqa: F401  # a fixture

ASK = 'TOOL ask_user {"question": "Half \\ud83d?", "options": ["\\ude00 yes", "whole \\ud83d\\ude00"]}'
ASKED = {"question": "Half �?", "options": ["� yes", "whole 😀"]}


async def over_the_network(suba: Harness, client: Any) -> App:
    """An app that has nothing yet, and gets everything from the stream."""
    app = App()
    app.epoch = (await client.call("GET", "/bootstrap"))["epoch"]
    reader = asyncio.create_task(follow(client, app))
    await suba.until(lambda: app.messages())
    reader.cancel()
    return app


@pytest.mark.parametrize("agent", BACKENDS)
async def test_an_agent_writes_one(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    assert await suba.exchange("HALF") == "half � emoji"
    page = await client.call("GET", "/conversations/main/messages")
    assert page["messages"][-1]["text"] == "half � emoji"
    assert (await over_the_network(suba, client)).answers()[0]["text"] == "half � emoji"


async def test_a_tool_gets_one(suba: Harness, apple: FakeApple) -> None:  # noqa: F811
    await suba.start()
    client = await paired(suba)
    suba.app.say(ASK)
    shown = await block(suba)
    assert shown["data"] == ASKED
    page = await client.call("GET", "/conversations/main/messages")
    assert page["messages"][-1]["blocks"][0]["data"] == ASKED
    assert (await over_the_network(suba, client)).answers()[0]["blocks"][0]["data"] == ASKED
    alert = await suba.until(lambda: apple.alerts() and apple.alerts()[0])
    assert (alert["aps"]["alert"]["body"], alert["options"]) == ("Half �?", ASKED["options"])
    suba.service.answer_block(shown["id"], {"option": 0})
    assert (await suba.ends())["text"] == "� yes"


async def test_the_app_sends_one(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    sent = await client.http.post("/conversations/main/messages", content=rb'{"id": "m", "text": "SAY \ud83d", "files": []}')
    assert sent.status_code == 201 and sent.json()["text"] == "SAY �"
    assert (await suba.ends())["text"] == "�"


async def test_one_that_is_already_kept(suba: Harness) -> None:
    """From before they were replaced: the conversation can be read, and goes on."""
    await suba.start()
    suba.app.say(ASK)
    suba.service.answer_block((await block(suba))["id"], {"option": 0})
    await suba.ends()
    suba.store._db.execute("UPDATE blocks SET data = ?", (r'{"question": "old \ud83d", "options": ["\ude00 yes"]}',))
    await suba.restart()
    client = await suba.client()
    page = await client.call("GET", "/conversations/main/messages")
    assert page["messages"][1]["blocks"][0]["data"]["question"] == "old �"
    assert (await over_the_network(suba, client)).answers()[0]["blocks"][0]["text"].startswith("old �")
    suba.mode("claude", "lost")
    await suba.exchange("and now?")


async def test_one_that_comes_from_elsewhere(suba: Harness) -> None:
    """The way out is protected too: a skill is a file, that anyone may write."""
    await suba.start()
    (suba.paths.skills / "odd").mkdir(parents=True)
    (suba.paths.skills / "odd" / "SKILL.md").write_text('---\ndescription: "half \\ud83d"\n---\n')
    listed = (await (await suba.client()).call("GET", "/commands", params={"backend": "claude"}))["commands"]
    assert next(one for one in listed if one["name"] == "odd")["description"] == "half �"
    assert Event("live", {"add": "\ud83d"}).text == '{"add":"�"}'


def test_json() -> None:
    assert wire.loads(r'{"\ud83d": ["\uDE00", "\ud83d\ude00", 1, null]}') == {"�": ["�", "😀", 1, None]}
    assert wire.loads(r'"C:\\ud83d"') == r"C:\ud83d"  # an escaped backslash
    with pytest.raises(ValueError):
        wire.loads(b'"\xed\xa0\xbd"')
