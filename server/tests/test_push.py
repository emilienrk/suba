"""Notifications and Live Activities, against a fake Apple."""

import asyncio
import base64
import json
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

import httpx
import pytest
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import Encoding, NoEncryption, PrivateFormat

from suba import events, push
from suba.config import load

from .conftest import App, Harness
from .test_api import follow
from .test_blocks import block, tool

TOPIC = "dev.example.suba"


class FakeApple:
    def __init__(self, suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
        self.sent: list[tuple[httpx.Request, dict[str, Any]]] = []
        self.refuses: tuple[int, str] | None = None
        key = ec.generate_private_key(ec.SECP256R1())
        file = suba.paths.home / "apns.p8"
        file.write_bytes(key.private_bytes(Encoding.PEM, PrivateFormat.PKCS8, NoEncryption()))
        suba.configure(push={"key": str(file), "key_id": "KEY", "team_id": "TEAM", "topic": TOPIC})
        original = push.Apple.__init__
        monkeypatch.setattr(push.Apple, "__init__", lambda apple, config: original(apple, config, httpx.MockTransport(self._answer)))

    def _answer(self, request: httpx.Request) -> httpx.Response:
        self.sent.append((request, json.loads(request.content)))
        if self.refuses:
            status, reason = self.refuses
            return httpx.Response(status, json={"reason": reason}) if reason else httpx.Response(status, text="<html>")
        return httpx.Response(200)

    def alerts(self) -> list[dict[str, Any]]:
        return [payload for request, payload in self.sent if request.headers["apns-push-type"] == "alert"]

    def activities(self) -> list[dict[str, Any]]:
        return [payload["aps"] for request, payload in self.sent if request.headers["apns-push-type"] == "liveactivity"]


@pytest.fixture
def apple(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> FakeApple:
    return FakeApple(suba, monkeypatch)


async def paired(suba: Harness, **notify: bool) -> Any:
    client = await suba.client()
    await client.call("PATCH", f"/devices/{client.device}", {"push": {"token": "abc", "environment": "development"}, "notify": notify})
    return client


async def test_an_answer_is_announced(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    await paired(suba)
    await suba.exchange("SAY ## Done\\n\\n- **Two** [files](https://x) moved\\nTITLE: Tidying")
    request, payload = await suba.until(lambda: apple.sent and apple.sent[0])
    assert str(request.url) == "https://api.sandbox.push.apple.com/3/device/abc"
    assert (request.headers["apns-topic"], request.headers["apns-priority"]) == (TOPIC, "10")
    header, claims, signature = request.headers["authorization"].removeprefix("bearer ").split(".")
    decoded = [json.loads(base64.urlsafe_b64decode(part + "==")) for part in (header, claims)]
    assert decoded[0] == {"alg": "ES256", "kid": "KEY"} and decoded[1]["iss"] == "TEAM"
    assert len(base64.urlsafe_b64decode(signature + "==")) == 64
    assert payload["aps"]["alert"] == {"title": "Assistant", "subtitle": "Tidying", "body": "Done Two files moved"}
    assert (payload["aps"]["badge"], payload["aps"]["thread-id"], payload["aps"]["category"]) == (1, "main", "ANSWER")
    assert (payload["type"], payload["message"]) == ("done", suba.app.answers()[0]["id"])


async def test_what_is_hidden_never_reaches_apple(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await paired(suba)
    await suba.exchange("SAY zanzibar\\nTITLE: Zanzibar")
    await suba.until(apple.alerts)
    apple.sent.clear()
    suba.store.update_conversations(["main"], {"locked": 1})
    await suba.exchange("SAY zanzibar")
    suba.app.say(tool("ask_user", question="zanzibar?", options=["zanzibar"]))
    suba.service.answer_block((await block(suba))["id"], {"option": 0})
    await suba.ends()
    await suba.until(lambda: len(apple.alerts()) == 3)
    assert "zanzibar" not in json.dumps([payload for _, payload in apple.sent]).lower()
    assert apple.alerts()[0]["aps"]["alert"] == {"loc-key": "HIDDEN_ANSWER"} and apple.alerts()[0]["aps"]["category"] == "HIDDEN"
    suba.store.update_conversations(["main"], {"locked": 0})
    await client.call("PATCH", f"/devices/{client.device}", {"notify": {"hide": True}})
    await suba.exchange("SAY zanzibar")
    await suba.until(lambda: len(apple.alerts()) == 4)
    assert "zanzibar" not in json.dumps(apple.alerts()[-1]).lower()


async def test_a_question_and_a_failure(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    await paired(suba, answers=False)
    suba.app.say(tool("ask_user", question="Which colour?", options=["Red", "Blue"]))
    payload = await suba.until(lambda: apple.alerts() and apple.alerts()[0])
    shown = await block(suba)
    assert (payload["type"], payload["block"], payload["options"]) == ("question", shown["id"], ["Red", "Blue"])
    assert payload["aps"]["alert"]["body"] == "Which colour?" and payload["aps"]["category"] == "QUESTION"
    suba.service.answer_block(payload["block"], {"option": 0})  # the button of the notification wakes the agent
    assert (await suba.ends())["text"] == "Red"
    suba.mode("claude", "crash")
    suba.app.say("hello")
    await suba.ends("failed")
    failure = await suba.until(lambda: len(apple.alerts()) == 2 and apple.alerts()[1])
    assert (failure["type"], failure["failure"], failure["aps"]["alert"]["body"]) == ("failed", "other", "panic: something broke")
    suba.mode("claude", "slow")
    suba.app.say("hello")
    await suba.works(3)
    await suba.service.stop("main")
    assert len(apple.alerts()) == 2  # neither the answers, turned off, nor what the user stopped


LONG = {"accents": "é", "emojis": "👩‍🚀", "controls": "\x01"}  # two, up to four, and six bytes for a character


@pytest.mark.parametrize("letter", LONG.values(), ids=LONG)
async def test_apple_takes_the_longest_notification(suba: Harness, apple: FakeApple, letter: str) -> None:
    await suba.start()
    client = await paired(suba)
    await client.call("PATCH", "/agents/assistant", {"name": letter * 3000, "phone": True})
    options = [f"{number} {letter * 530}" for number in range(8)]
    message = await client.say(tool("ask_user", question=letter * 5000, options=options), "main")
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    await client.call("PATCH", "/conversations", {"ids": ["main"], "title": letter * 5000})
    question = await suba.until(lambda: apple.alerts() and apple.alerts()[0])
    assert [option[:2] for option in question["options"]] == [f"{number} " for number in range(8)]
    assert all(option.endswith("…") for option in question["options"])
    shown = await block(suba)
    assert question["block"] == shown["id"] and shown["data"]["options"] == options  # whole, with the message
    await suba.until(lambda: any("question" in aps["content-state"] for aps in apple.activities()))
    suba.service.answer_block(shown["id"], {"option": 0})
    await suba.ends()
    texts = {name: letter * 4500 for name in ("title", "notes", "list", "start", "end", "place")}
    suba.app.say(tool("iphone", action="add_event", **texts))
    phone = await suba.until(lambda: next((one for one in apple.alerts() if one["type"] == "phone"), None))
    assert phone["phone"]["action"] == "add_event" and set(phone["phone"]) == {"action", *texts}
    assert max(len(request.content) for request, _ in apple.sent) < 4096


async def test_what_fits_is_not_cut(suba: Harness, apple: FakeApple) -> None:
    await suba.start(phone=1)
    await paired(suba)
    suba.app.say(tool("iphone", action="add_reminder", title="é" * 200, notes="n" * 201, start="2026-12-24T18:00:00+01:00"))
    phone = (await suba.until(lambda: apple.alerts() and apple.alerts()[0]))["phone"]
    assert phone == {"action": "add_reminder", "title": "é" * 200, "notes": "n" * 199 + "…", "start": "2026-12-24T18:00:00+01:00"}


async def test_a_token_that_apple_refuses_is_forgotten(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await paired(suba)
    for count, refusal in enumerate([(500, "InternalServerError"), (503, "")], 1):
        apple.refuses = refusal
        await suba.exchange("hello")
        await suba.until(lambda count=count: len(apple.sent) == count)  # type: ignore[misc]
        assert suba.store.device(client.device).push  # type: ignore[union-attr]
    apple.refuses = (410, "Unregistered")
    await suba.exchange("hello")
    await suba.until(lambda: not suba.store.device(client.device).push)  # type: ignore[union-attr]
    await suba.exchange("hello")
    assert len(apple.sent) == 3


async def test_an_iphone_paired_twice_is_told_once(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    former = await paired(suba)
    other = await suba.client()  # another iPhone: the same token in the other environment is not the same one
    await other.call("PATCH", f"/devices/{other.device}", {"push": {"token": "abc"}})
    client = await paired(suba)
    pushes = {id: row["push"] for id, row in suba.app.rows["devices"].items()}  # from the stream
    assert pushes == {former.device: False, other.device: True, client.device: True}
    await suba.exchange("hello")
    await suba.until(lambda: len(apple.alerts()) >= 2)
    assert sorted(request.url.host for request, _ in apple.sent) == ["api.push.apple.com", "api.sandbox.push.apple.com"]
    await client.call("PATCH", f"/devices/{client.device}", {"push": {"token": "abc", "environment": "development"}})
    assert suba.store.device(client.device).push  # type: ignore[union-attr]  # given again, it stays


async def test_an_activity_is_updated_once(suba: Harness, apple: FakeApple) -> None:
    """Its token may be given again by a second pairing, or for the answer after the message."""
    await suba.start()
    former, client = await paired(suba, answers=False), await paired(suba, answers=False)
    message = await client.say("HOLD it", "main")
    answer = await suba.until(lambda: suba.app.answers() and suba.app.answers()[0])
    for one, holder in ((former, message), (client, message), (client, answer)):
        await one.call("PUT", f"/messages/{holder['id']}/activity", {"token": "live"})
    assert suba.store.activities(message["id"]) == [] and suba.store.activities(answer["id"]) == [(client.device, "live")]
    suba.release("it")
    await suba.ends()
    await suba.until(lambda: apple.activities() and apple.activities()[-1]["event"] == "end")
    assert [aps["event"] for aps in apple.activities()].count("end") == 1


async def test_a_live_activity(suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    client = await paired(suba, answers=False, questions=False)
    options = ["Yes", "No", "Maybe", "Never"]
    message = await client.say(tool("ask_user", question="Go on?" + "x" * 5000, options=options), "main")
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    shown = await block(suba)
    question = await suba.until(lambda: next((aps for aps in apple.activities() if "question" in aps["content-state"]), None))
    state = question["content-state"]
    assert (state["status"], state["actions"]) == ("running", 1) and state["started_at"]
    assert (state["question"]["block"], state["question"]["options"]) == (shown["id"], ["Yes", "No", "Maybe"])
    assert question["event"] == "update" and max(len(request.content) for request, _ in apple.sent) < 4096
    assert {request.headers["apns-topic"] for request, _ in apple.sent} == {f"{TOPIC}.push-type.liveactivity"}
    suba.service.answer_block(shown["id"], {"option": 1})
    await suba.ends()
    end = await suba.until(lambda: next((aps for aps in apple.activities() if aps["event"] == "end"), None))
    assert end["content-state"]["status"] == "done" and end["dismissal-date"] <= end["timestamp"]
    assert suba.store.activities(message["id"]) == []


async def test_an_activity_shows_what_the_agent_says_between_two_actions(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await paired(suba, answers=False)
    message = await client.say("HOLD it", "main")
    answer = await suba.until(lambda: suba.app.answers() and suba.app.answers()[0])
    await suba.until(lambda: suba.store.actions(answer["id"]))
    suba.store.add_step(answer["id"], 90, "text", "Short", "**Found** it.\n\n- Now `cron`, " + "😀" * 300, ended=True)
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    suba.service._events.publish(push.Event("live", {"message": answer["id"], "step": 91, "action": {}}))
    said = (await suba.until(apple.activities))[0]["content-state"]["said"]
    assert said.startswith("Found it. Now cron, 😀") and said.endswith("…") and len(said) == 200
    assert max(len(request.content) for request, _ in apple.sent) < 4096
    await suba.service.stop("main")
    end = await suba.until(lambda: next((aps for aps in apple.activities() if aps["event"] == "end"), None))
    assert end["content-state"]["said"] == said  # where it was, next to « Reprendre »


async def test_an_activity_never_says_what_is_hidden(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await paired(suba, hide=True)
    message = await client.say("HOLD it", "main")
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    await suba.works()
    await suba.service.stop("main")
    await suba.until(lambda: apple.activities() and apple.activities()[-1]["event"] == "end")
    assert all("said" not in aps["content-state"] for aps in apple.activities())


async def test_an_activity_is_not_sent_too_often(suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    client = await paired(suba, answers=False)
    message = await client.say("HOLD it", "main")
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    answer = await suba.until(lambda: suba.app.answers() and suba.app.answers()[0])
    for number in range(100, 105):  # not those of the answer, whose text the app goes on with
        suba.service._events.publish(push.Event("live", {"message": answer["id"], "step": number, "action": {}}))
    await suba.until(apple.activities)
    await suba.works()
    assert len(apple.activities()) == 1
    suba.release("it")
    await suba.until(lambda: apple.activities()[-1]["event"] == "end")
    assert len(apple.activities()) == 2


async def test_a_stopped_turn_stays_on_the_lock_screen(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await paired(suba)
    message = await client.say("HOLD it", "main")
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    await suba.works()
    await suba.service.stop("main")
    end = await suba.until(lambda: next((aps for aps in apple.activities() if aps["event"] == "end"), None))
    assert end["content-state"]["status"] == "stopped" and end["dismissal-date"] - end["timestamp"] == 900


def test_the_configuration_needs_every_key(suba: Harness) -> None:
    suba.configure(push={"key": "x"})
    with pytest.raises(Exception, match="push"):
        load(suba.paths)
    assert isinstance(suba.paths.home, Path)


async def test_what_is_read_on_another_device_does_not_ring(
        suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(push, "READ_S", 0.3)
    await suba.start()
    await paired(suba)
    mac, app = await suba.client(), App()
    app.epoch = suba.app.epoch
    reader = asyncio.create_task(follow(mac, app))
    await suba.until(lambda: suba.service._events.is_reading(mac.device))
    await suba.exchange("SAY read at once")
    suba.store.mark_read("main", suba.app.answers()[-1]["position"])
    await asyncio.sleep(0.5)
    assert not apple.alerts()
    # Nobody reads this one: it rings, a little later.
    await suba.exchange("SAY not read")
    assert (await suba.until(apple.alerts))[0]["aps"]["alert"]["body"] == "not read"
    apple.sent.clear()
    # Only the iPhone can do this, and it has to know at once.
    monkeypatch.setattr(push, "READ_S", 60.0)
    suba.store.update_agent("assistant", {"phone": 1})
    suba.app.say('TOOL iphone {"action": "location"}')
    assert (await suba.until(apple.alerts))[0]["aps"]["category"] == "PHONE"
    reader.cancel()


async def test_what_is_on_a_screen_does_not_ring(
        suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(push, "READ_S", 0.05)
    monkeypatch.setattr(push, "_SHOWN_S", 0.05)
    await suba.start()
    await paired(suba)
    mac, app = await suba.client(), App()
    app.epoch = suba.app.epoch
    reader = asyncio.create_task(follow(mac, app))
    await suba.until(lambda: suba.service._events.is_reading(mac.device))
    await mac.call("PUT", "/shown", {"conversation": "main"})
    # A question that is answered there never rings, and one that is left behind does.
    suba.app.say(tool("ask_user", question="Which colour?", options=["Red", "Blue"]))
    shown = await block(suba)
    await asyncio.sleep(0.3)
    assert not apple.alerts()
    suba.service.answer_block(shown["id"], {"option": 0})
    await suba.ends()
    suba.store.mark_read("main", suba.app.answers()[-1]["position"])
    await asyncio.sleep(0.3)
    assert not apple.alerts()
    await suba.exchange("SAY left behind")
    await asyncio.sleep(0.3)
    assert not apple.alerts()
    await mac.call("PUT", "/shown", {"conversation": None})
    assert (await suba.until(apple.alerts))[0]["aps"]["alert"]["body"] == "left behind"
    apple.sent.clear()
    # A screen that is not connected any more shows nothing.
    await mac.call("PUT", "/shown", {"conversation": "main"})
    reader.cancel()
    await suba.until(lambda: not suba.service._events.is_reading(mac.device))
    await suba.exchange("SAY nobody there")
    assert (await suba.until(apple.alerts))[0]["aps"]["alert"]["body"] == "nobody there"


@asynccontextmanager
async def watched(suba: Harness, conversation: str | None = "main") -> AsyncIterator[Any]:
    """A Mac that is connected, with this conversation on its screen."""
    mac = await suba.client()
    async with connected(suba, mac):
        await mac.call("PUT", "/shown", {"conversation": conversation})
        yield mac


@asynccontextmanager
async def connected(suba: Harness, client: Any) -> AsyncIterator[None]:
    app = App()
    app.epoch = suba.app.epoch
    reader = asyncio.create_task(follow(client, app))
    await suba.until(lambda: suba.service._events.is_reading(client.device))
    try:
        yield
    finally:
        reader.cancel()
        await suba.until(lambda: not suba.service._events.is_reading(client.device))


async def test_a_connection_that_is_cut_for_a_moment_does_not_ring(
        suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(push, "READ_S", 0.6)
    monkeypatch.setattr(push, "_SHOWN_S", 0.05)
    await suba.start()
    await paired(suba)
    async with watched(suba) as mac:
        pass
    await suba.exchange("SAY read as soon as it is back")
    suba.app.say(tool("ask_user", question="Which colour?", options=["Red", "Blue"]))
    shown = await block(suba)
    async with connected(suba, mac):
        suba.store.mark_read("main", suba.app.answers()[0]["position"])
        await asyncio.sleep(0.9)
        assert not apple.alerts()
        suba.service.answer_block(shown["id"], {"option": 0})
        await suba.ends()
        suba.store.mark_read("main", suba.app.answers()[-1]["position"])
        await asyncio.sleep(0.1)
    # It does not come back this time: what nobody saw rings.
    await suba.exchange("SAY nobody there")
    assert (await suba.until(apple.alerts))[0]["aps"]["alert"]["body"] == "nobody there"


async def test_what_is_read_elsewhere_leaves_the_iphone(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    iphone = await paired(suba)
    await suba.exchange("SAY one")
    await suba.exchange("SAY two", "other")
    await suba.until(lambda: len(apple.alerts()) == 2)
    apple.sent.clear()
    mac = await suba.client()
    await mac.call("POST", "/conversations/main/read", {"position": suba.app.answers()[-1]["position"]})
    await suba.until(lambda: len(apple.sent) == 2)
    (badge, shown), (wake, silent) = sorted(apple.sent, key=lambda one: one[0].headers["apns-push-type"])
    # The badge alone: iOS sets it even when the user has closed the app, and shows nothing.
    assert shown == {"aps": {"badge": 1}} and badge.headers["apns-push-type"] == "alert"
    # Then the app takes away the notifications that have nothing left to say.
    assert silent == {"aps": {"content-available": 1}, "rev": suba.store.revision}
    assert (wake.headers["apns-push-type"], wake.headers["apns-priority"]) == ("background", "5")
    # Apple keeps a single notification for an iPhone that is off: never one of these instead of one that rings.
    assert {request.headers["apns-expiration"] for request, _ in apple.sent} == {"0"}
    apple.sent.clear()
    # What the iPhone hears of by itself is not sent.
    async with connected(suba, iphone):
        await mac.call("POST", "/conversations/other/read", {"position": suba.app.answers("other")[-1]["position"]})
        await asyncio.sleep(0.2)
    assert not apple.sent


async def test_what_is_answered_put_away_or_deleted_elsewhere_leaves_the_iphone(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    await paired(suba)

    async def left(*, badge: int | None) -> None:
        await suba.until(lambda: any(request.headers["apns-push-type"] == "background" for request, _ in apple.sent))
        assert [payload["aps"]["badge"] for payload in apple.alerts() if "alert" not in payload["aps"]] == ([] if badge is None else [badge])
        apple.sent.clear()

    suba.app.say(tool("ask_user", question="Which colour?", options=["Red", "Blue"]))
    shown = await block(suba)
    await suba.until(apple.alerts)
    suba.service.answer_block(shown["id"], {"option": 0})
    await left(badge=None)
    await suba.ends()
    await suba.exchange("SAY one", "first")
    await suba.exchange("SAY two", "second")
    # That of the first answer may have come before `left` forgot what was sent.
    await suba.until(lambda: {"one", "two"} <= {payload["aps"]["alert"].get("body") for payload in apple.alerts() if "alert" in payload["aps"]})
    apple.sent.clear()
    suba.service.change_conversations(["first"], {"archived": True})
    await left(badge=2)
    await suba.service.delete("second")
    await left(badge=1)


async def test_the_activity_of_what_is_deleted_leaves_the_lock_screen(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await paired(suba)
    message = await client.say("HOLD it", "main")
    await suba.works()
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    await client.call("POST", "/conversations/delete", {"ids": ["main"]})
    end = await suba.until(lambda: next((aps for aps in apple.activities() if aps["event"] == "end"), None))
    assert end["dismissal-date"] <= end["timestamp"]
    await asyncio.sleep(0.1)
    assert [aps["event"] for aps in apple.activities()].count("end") == 1


async def test_a_restart_ends_the_activities(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await paired(suba)
    message = await client.say("HOLD it", "main")
    await suba.works()
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    await suba.restart()
    end = await suba.until(lambda: next((aps for aps in apple.activities() if aps["event"] == "end"), None))
    assert end["content-state"]["status"] == "interrupted"


async def test_what_is_deleted_while_it_is_written_leaves_the_lock_screen_at_once(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    client = await paired(suba)
    message = await client.say("HOLD it", "main")
    await suba.works()
    await client.call("PUT", f"/messages/{message['id']}/activity", {"token": "live"})
    await client.call("DELETE", f"/messages/{message['id']}?through={suba.app.answers()[-1]['id']}")
    end = await suba.until(lambda: next((aps for aps in apple.activities() if aps["event"] == "end"), None))
    assert end["dismissal-date"] <= end["timestamp"]


async def test_a_question_that_waits_does_not_ring_for_a_moment_without_connection(
        suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(push, "READ_S", 0.6)
    monkeypatch.setattr(push, "_SHOWN_S", 0.05)
    await suba.start()
    await paired(suba)
    async with watched(suba) as mac:
        suba.app.say(tool("ask_user", question="Which colour?", options=["Red", "Blue"]))
        await block(suba)
        await asyncio.sleep(0.2)
    await asyncio.sleep(0.2)
    async with connected(suba, mac):
        await asyncio.sleep(0.6)
        assert not apple.alerts()
        await mac.call("PUT", "/shown", {"conversation": None})  # this time, the user has left
        await suba.until(apple.alerts, 0.4)


async def test_what_the_user_changed_meanwhile_counts(suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(push, "_SHOWN_S", 0.05)
    await suba.start()
    client = await paired(suba)
    async with watched(suba) as mac:
        suba.app.say(tool("ask_user", question="zanzibar?", options=["Red", "Blue"]))
        shown = await block(suba)
        await client.call("PATCH", f"/devices/{client.device}", {"notify": {"hide": True}, "push": {"token": "new", "environment": "development"}})
        await mac.call("PUT", "/shown", {"conversation": None})
        await suba.until(apple.alerts)
    request, payload = apple.sent[0]
    assert "zanzibar" not in json.dumps(payload) and str(request.url).endswith("/new")
    assert payload["block"] == shown["id"] and "options" not in payload  # enough to know when it is answered


async def test_a_restart_forgets_no_notification(suba: Harness, apple: FakeApple) -> None:
    await suba.start()
    await paired(suba)
    await suba.exchange("SAY one")
    await suba.until(apple.alerts)
    await suba.restart()
    apple.sent.clear()
    suba.store.mark_read("main", suba.app.answers()[-1]["position"])
    await suba.until(lambda: any(request.headers["apns-push-type"] == "background" for request, _ in apple.sent))


async def test_a_big_change_does_not_stop_the_notifications(suba: Harness, apple: FakeApple, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    await paired(suba)
    await suba.exchange("SAY one")
    await suba.until(apple.alerts)
    monkeypatch.setattr(events, "_MAX_WAITING", 10)
    suba.store.update_conversations(["main"], {"title": "a much longer one"})
    await asyncio.sleep(0.1)
    apple.sent.clear()
    suba.store.mark_read("main", suba.app.rows["conversations"]["main"]["read_through"] + 99)
    await suba.until(lambda: len(apple.sent) == 2)
