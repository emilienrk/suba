"""What the widgets of an iPhone show, and what tells them that it has changed."""

import asyncio
import json
from pathlib import Path
from typing import Any

import pytest

from suba import asking, glance

from .conftest import Harness
from .test_blocks import block, tool
from .test_push import TOPIC, FakeApple, connected, paired
from .test_store import Book
from .test_sub_agents import begin, launch


@pytest.fixture
def apple(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> FakeApple:
    monkeypatch.setattr(glance, "_TOGETHER_S", 0.1)
    return FakeApple(suba, monkeypatch)


def reloads(apple: FakeApple) -> list[Any]:
    return [request for request, _ in apple.sent if request.headers["apns-push-type"] == "widgets"]


def counts(shown: dict[str, Any]) -> list[int]:
    return [shown[part]["count"] for part in ("questions", "work", "unread")]


async def read(client: Any, token: str = "widget") -> Any:
    return await client.call("POST", "/glance", {"token": token, "environment": "development"} if token else {})


async def test_what_waits_works_and_is_new(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    assert counts(await read(client)) == [0, 0, 0]
    await suba.exchange("SAY done\\nTITLE: Bills", "bills")
    suba.app.say("HOLD it", "disks")
    await suba.works(2)
    suba.app.say(tool("ask_user", question="**Which** colour?", options=["Red", "b" * 200]), "walls")
    asked = await block(suba, "walls")
    shown = await read(client)
    assert counts(shown) == [1, 1, 1]  # an agent that asks does not work
    answer = suba.app.answers("walls")[0]
    assert shown["questions"]["first"] == [{
        "conversation": "walls", "title": suba.app.rows["conversations"]["walls"]["title"], "agent": "assistant",
        "message": answer["id"], "block": asked["id"], "type": "question", "text": "Which colour?", "options": ["Red", "b" * 119 + "…"]}]
    work = suba.app.answers("disks")[0]["started_at"]
    assert shown["work"]["first"] == [{"conversation": "disks", "title": "HOLD it", "agent": "assistant", "at": work}]
    assert [(one["conversation"], one["title"]) for one in shown["unread"]["first"]] == [("bills", "Bills")]
    await client.call("POST", f"/blocks/{asked['id']}", {"option": 0})
    await suba.ends(conversation="walls")
    suba.store.mark_read("bills", 99)
    suba.release("it")
    await suba.ends(conversation="disks")
    assert counts(await read(client)) == [0, 0, 2]
    suba.service.change_conversations(["walls", "disks"], {"archived": True})
    assert counts(await read(client)) == [0, 0, 0]


async def test_what_is_hidden_only_counts(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    suba.app.say(tool("ask_user", question="zanzibar?", options=["zanzibar"]))
    await block(suba)
    suba.app.say("HOLD zanzibar", "work")
    await suba.works(2)
    await suba.exchange("SAY zanzibar", "new")
    numbers = {part: {"count": 1, "first": []} for part in ("questions", "work", "unread")}
    suba.store.update_conversations(["main", "work", "new"], {"locked": 1})
    assert await read(client) == numbers
    suba.store.update_conversations(["main", "work", "new"], {"locked": 0})
    assert "zanzibar" in json.dumps(await read(client))
    await client.call("PATCH", f"/devices/{client.device}", {"notify": {"hide": True}})
    assert await read(client) == numbers
    suba.release("zanzibar")


async def test_an_incognito_conversation_does_not_even_count(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await suba.client()
    await read(client)
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.say(tool("ask_user", question="Which one?", options=["a"]), "ghost")
    room = suba.suba.incognito.rooms["ghost"]
    await suba.until(room.store.open_questions)
    assert counts(await read(client)) == [0, 0, 0]
    await asyncio.sleep(0.3)
    assert not reloads(apple)


async def test_a_question_waits_until_the_user_goes_on(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(asking, "WAIT_S", 0.1)
    await suba.start(phone=1)
    client = await suba.client()
    await suba.exchange("SAY hello")
    for question in ("First?", "Second?"):
        suba.store.add_block(suba.app.answers()[0]["id"], "question", {"question": question, "options": ["a"]})
    suba.app.say(tool("iphone", action="location"), "other")
    await suba.ends(conversation="other")
    shown = (await read(client))["questions"]
    assert shown["count"] == 3
    assert shown["first"][0] | {"message": "", "block": ""} == {  # nothing of what is asked: it is read in the app
        "conversation": "other", "title": shown["first"][0]["title"], "agent": "assistant", "message": "", "block": "", "type": "phone"}
    # An answer to one of them leaves the other.
    await client.call("POST", f"/blocks/{shown['first'][1]['block']}", {"option": 0})
    await suba.ends()
    assert [one.get("text") for one in (await read(client))["questions"]["first"]] == [None, "First?"]
    await suba.exchange("SAY never mind")
    await suba.exchange("SAY never mind", "other")
    assert (await read(client))["questions"]["count"] == 0


def test_words_from_before_a_question_do_not_answer_it(tmp_path: Path) -> None:
    store = Book(tmp_path).store
    store.add_conversation("main", "assistant", "Disks")
    store.receive("first", "main", "look at the disks")
    taken = store.take("main", "answer", "claude", None)
    assert taken is not None
    store.receive("joined", "main", "and at the copies")
    store.join(taken.answer, store.queued("main"))
    store.receive("held", "main", "then tidy up", held=True)
    store.add_block("answer", "question", {"question": "Which one?", "options": []})
    store.finish(taken.answer, "done", "Nobody answered.")
    assert len(store.open_questions()) == 1
    store.take("main", "next", "claude", None)
    assert store.open_questions() == []


async def test_the_chief_works_for_its_sub_agents(suba: Harness) -> None:
    await begin(suba)
    client = await suba.client()
    found = await launch(suba, a="HOLD a", b=tool("ask_user", question="Which one?", options=["x"]))
    await suba.ends()
    await suba.until(suba.store.open_questions)
    shown = await read(client)
    assert [one["conversation"] for one in shown["work"]["first"]] == ["main"] and counts(shown) == [1, 1, 1]
    assert shown["questions"]["first"][0]["conversation"] == found["b"]  # it rings too: the chief knows nothing of it
    suba.release("a")


async def test_iphones_are_told_when_it_changes(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client, other = await paired(suba), await suba.client()
    await read(client)
    await read(other, token="")
    suba.app.say("HOLD it")
    request = (await suba.until(lambda: reloads(apple)))[0]
    assert str(request.url) == "https://api.sandbox.push.apple.com/3/device/widget"
    assert request.headers["apns-topic"] == f"{TOPIC}.push-type.widgets" and json.loads(request.content) == {"aps": {"content-changed": True}}
    assert (request.headers["apns-priority"], request.headers["apns-expiration"]) == ("5", "0")
    # The same minutes later: it is no question.
    suba.release("it")
    await suba.ends()
    await asyncio.sleep(0.3)
    assert len(reloads(apple)) == 1
    suba.app.say(tool("ask_user", question="Which colour?", options=["Red"]), "walls")
    await suba.until(lambda: len(reloads(apple)) == 2)
    assert reloads(apple)[-1].headers["apns-priority"] == "10"
    # Its title is still on the home screen.
    await client.call("PATCH", "/conversations", {"ids": ["main"], "locked": True})
    await suba.until(lambda: len(reloads(apple)) == 3)
    # Nothing that it shows.
    await client.call("PATCH", "/conversations", {"ids": ["main"], "pinned": True})
    await asyncio.sleep(0.3)
    assert len(reloads(apple)) == 3


async def test_what_is_not_told_at_once_is_told_later(suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(glance, "_APART_S", 1.0)
    await suba.start()
    await read(await suba.client())
    suba.app.say("HOLD it")
    await suba.until(lambda: reloads(apple))
    suba.release("it")
    await suba.ends()
    await asyncio.sleep(0.3)
    assert len(reloads(apple)) == 1
    await suba.until(lambda: len(reloads(apple)) == 2)


async def test_nobody_is_told_of_what_they_know(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await suba.client()
    await read(client)
    async with connected(suba, client):  # the app is there, and draws them itself
        await suba.exchange("SAY one")
        await asyncio.sleep(0.3)
    await read(client)
    await suba.restart()
    await asyncio.sleep(0.3)
    assert not reloads(apple)
    suba.app.say("HOLD it")
    await suba.until(lambda: reloads(apple))
    await suba.restart()  # what was at work is not any more
    await suba.until(lambda: len(reloads(apple)) == 2)


async def test_a_token_ends_with_the_widget_the_device_or_apple(suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(glance, "_APART_S", 0.0)
    await suba.start()
    former, client = await suba.client(), await suba.client()

    def known() -> list[str]:
        return [one.device_id for one in suba.store.widgets(0)]

    await read(former)
    await read(client)  # the same iPhone, paired twice
    assert known() == [client.device]
    await read(client, token="newer")
    assert [one.token for one in suba.store.widgets(0)] == ["newer"]
    await read(client, token="")
    assert known() == []
    await read(client)
    apple.refuses = (500, "InternalServerError")
    suba.app.say("HOLD it")
    await suba.until(lambda: reloads(apple))
    assert known() == [client.device]
    apple.refuses = (410, "Unregistered")
    suba.release("it")
    await suba.until(lambda: not known())
    apple.refuses = None
    await read(client)
    await client.call("DELETE", f"/devices/{client.device}")
    assert known() == []


async def test_a_widget_that_asks_for_nothing_is_gone(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    await read(await suba.client())
    suba.store._db.execute("UPDATE widgets SET read_at = read_at - ?", (glance._GONE_S,))
    await suba.exchange("SAY one")
    await asyncio.sleep(0.3)
    assert not reloads(apple) and not suba.store.widgets(0)
