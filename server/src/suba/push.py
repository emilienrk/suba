"""What reaches the iPhone when the app is closed: notifications and Live Activities, sent straight to Apple (APNs)."""

import asyncio
import base64
import json
import logging
import re
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import httpx
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from cryptography.hazmat.primitives.hashes import SHA256
from cryptography.hazmat.primitives.serialization import load_pem_private_key

from .config import PushConfig
from .events import Event, Events
from .store import Block, Device, Message, Store
from .wire import dumps

logger = logging.getLogger(__name__)

HOSTS = {"production": "https://api.push.apple.com", "development": "https://api.sandbox.push.apple.com"}
ACTIVITY_S = 15.0
_RESUME_S = 900  # a stopped turn stays on the lock screen, with its button to resume
_JWT_S = 3000  # Apple wants a new one between 20 and 60 minutes
_MAX_BYTES = 4096  # Apple refuses more, and the notification is lost
_BODY_CHARS = 180
_NAME_CHARS = 80
_OPTION_CHARS = 80
_PHONE_CHARS = 200
_QUESTION_CHARS = 400
_SAID_CHARS = 200  # the three lines that an activity has room for
_KEEP_S = 86400
READ_S = 3.0  # what is read at once on another device rings nowhere
_SHOWN_S = 1.0  # how often it looks whether the user has left the conversation
# What a device can turn off, and what Apple is told of each kind.
_CHOICE = {"done": "answers", "failed": "failures", "question": "questions", "phone": "questions",
           "approval": "questions", "task": "tasks"}
_CATEGORY = {"done": "ANSWER", "failed": "FAILURE", "question": "QUESTION", "phone": "PHONE", "approval": "APPROVAL",
             "task": "ANSWER"}
DEFAULTS = {"answers": True, "failures": True, "questions": True, "tasks": True, "hide": False}


class Apple:
    """One connection to each of Apple's two servers."""

    def __init__(self, config: PushConfig, transport: httpx.AsyncBaseTransport | None = None) -> None:
        self._config = config
        key = load_pem_private_key(Path(config.key).expanduser().read_bytes(), None)
        if not isinstance(key, ec.EllipticCurvePrivateKey):
            raise ValueError("push.key: not a key for Apple's notifications")
        self._key = key
        self._jwt, self._jwt_at = "", 0.0
        self._http = httpx.AsyncClient(http2=transport is None, timeout=20, transport=transport)

    async def close(self) -> None:
        await self._http.aclose()

    async def problem(self) -> str:
        """Why Apple would refuse our notifications, or "". Asked with a token that no iPhone has."""
        headers = {"authorization": f"bearer {self._bearer()}", "apns-topic": self._config.topic,
                   "apns-push-type": "alert"}
        try:
            answer = await self._http.post(f"{HOSTS['production']}/3/device/{'0' * 64}", headers=headers,
                                           content=b'{"aps": {}}')
        except httpx.HTTPError as error:
            return f"Apple cannot be reached: {error!r}"
        reason = _reason(answer)
        return "" if reason == "BadDeviceToken" else f"Apple refuses the key: {reason or answer.status_code}"

    def _bearer(self) -> str:
        if time.time() - self._jwt_at > _JWT_S:
            self._jwt_at = time.time()
            parts = [{"alg": "ES256", "kid": self._config.key_id},
                     {"iss": self._config.team_id, "iat": int(self._jwt_at)}]
            text = ".".join(_base64(json.dumps(part).encode()) for part in parts)
            first, second = decode_dss_signature(self._key.sign(text.encode(), ec.ECDSA(SHA256())))
            self._jwt = f"{text}.{_base64(first.to_bytes(32, 'big') + second.to_bytes(32, 'big'))}"
        return self._jwt

    async def send(self, token: str, environment: str, payload: dict[str, Any], *, kind: str = "alert",
                   urgent: bool = True, kept: bool = True, collapse: str = "") -> bool:
        """False when Apple does not know this token any more. `kept`: until the iPhone is reachable. Apple keeps a
        single notification for each app, so what does not ring must not be."""
        topic = self._config.topic + (f".push-type.{kind}" if kind in ("liveactivity", "widgets") else "")
        headers = {"authorization": f"bearer {self._bearer()}", "apns-topic": topic,
                   "apns-push-type": kind, "apns-priority": "10" if urgent else "5",
                   "apns-expiration": str(int(time.time()) + _KEEP_S) if kept else "0"}
        if collapse:
            headers["apns-collapse-id"] = collapse
        try:
            answer = await self._http.post(f"{HOSTS.get(environment, HOSTS['production'])}/3/device/{token}",
                                           headers=headers, content=_encoded(payload))
        except httpx.HTTPError as error:
            logger.warning("a notification was not sent: %r", error)
            return True
        if answer.status_code == 200:
            return True
        reason = _reason(answer)
        logger.warning("Apple refused a notification: %s %s", answer.status_code, reason)
        return not (answer.status_code == 410 or reason in ("BadDeviceToken", "DeviceTokenNotForTopic", "ExpiredToken"))


def _reason(answer: httpx.Response) -> str:
    """Why Apple refuses. Empty when it does not say it: a proxy may answer in its place."""
    try:
        return str(answer.json().get("reason", ""))
    except ValueError:
        return ""


def _base64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def _encoded(payload: dict[str, Any]) -> bytes:
    return dumps(payload).encode()


def cut(text: str, limit: int) -> str:
    return text if len(text) <= limit else text[:limit - 1] + "…"


def plain(text: str) -> str:
    """An answer on one line, without its Markdown."""
    text = re.sub(r"```.*?```", " ", text, flags=re.S)
    text = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", text)
    return " ".join(re.sub(r"^\s*(?:#+|>|[-*+]|\d+\.)\s+|[*`~|]|(?<!\w)_|_(?!\w)", "", text, flags=re.M).split())


@dataclass(frozen=True)
class _News:
    """What a notification announces to a device."""

    device: str
    conversation: str
    message: str
    position: int
    block: str = ""


class Notifier:
    def __init__(self, apple: Apple, store: Store, events: Events, devices: Store | None = None,
                 screens: Events | None = None) -> None:
        """`devices` is the store that has them, and `screens` the events that they follow, for an incognito
        conversation: nothing of it is ever told."""
        self._private = devices is not None
        self._devices = devices or store
        self._apple = apple
        self._store = store
        self._events = events
        self._screens = screens or events
        self._tasks: set[asyncio.Task[None]] = set()
        self._told: set[_News] = set()  # what may still be among the notifications of an iPhone
        self._badges: dict[str, int] = {}  # device -> what its icon shows, once it is known

    # ── notifications ──

    def notify(self, kind: str, message_id: str, block_id: str = "", *, silent: bool = False) -> None:
        """`kind`: done, failed, question, phone, approval or task. A turn that the user stopped is no news."""
        if kind not in _CHOICE:
            return
        message, block = self._store.message(message_id), self._store.block(block_id) if block_id else None
        if message is None:
            return
        for device in self._devices.devices():
            if device.push.get("token") and {**DEFAULTS, **device.notify}.get(_CHOICE[kind]):
                # Not for what waits for the user: a question, or what only this device can do.
                wait = READ_S if block is None and self._screens.has_another(device.id) else 0.0
                task = asyncio.create_task(self._announce(kind, message, block, device.id, silent, wait))
                self._tasks.add(task)
                task.add_done_callback(self._tasks.discard)

    async def _announce(self, kind: str, message: Message, block: Block | None, identifier: str, silent: bool,
                        wait: float) -> None:
        # Only this device can do what is asked of an iPhone: another one that shows the conversation is no help.
        viewer = identifier if kind == "phone" else None
        news = _News(identifier, message.conversation_id, message.id, message.position, block.id if block else "")
        waited, seen = bool(wait), self._screens.is_shown(message.conversation_id, viewer)
        await asyncio.sleep(wait)
        # Nothing rings about what the user has before their eyes. It does if they leave without having seen to it.
        has_time = not wait
        while True:
            if self._screens.is_shown(message.conversation_id, viewer):
                waited = seen = has_time = True
                await asyncio.sleep(_SHOWN_S)
            elif has_time and kind != "phone" and self._screens.was_shown(message.conversation_id, identifier):
                waited, has_time = True, False  # a device whose connection is cut has the time to come back
                await asyncio.sleep(READ_S)
            else:
                break
        # As it is now: the user may have turned these off, or hidden what they say.
        device = self._devices.device(identifier)
        if device is None or not device.push.get("token") or not {**DEFAULTS, **device.notify}.get(_CHOICE[kind]):
            return
        if waited and not self._still_news(news):
            return
        if seen and self._private and block is None:
            return  # the app never says that it was read
        payload = self._payload(kind, message, block, device, silent)
        self._badges[device.id] = payload["aps"]["badge"]
        await self._send(device, payload, message.id, urgent=not silent)
        if not self._private:
            self._told.add(news)
            await self._withdraw()  # it may have been read while it was leaving

    def _still_news(self, news: _News) -> bool:
        conversation = self._store.conversation(news.conversation)
        if conversation is None or self._devices.device(news.device) is None:
            return False
        if self._store.message(news.message) is None:
            return False
        if news.block:
            now = self._store.block(news.block)
            return now is not None and bool(now.open)
        return not conversation.archived and conversation.read_through < news.position

    async def tidy(self) -> None:
        """Until the server stops: what was read, answered, put away or deleted elsewhere leaves the iPhone too."""
        subscription = self._events.subscribe()
        # What an iPhone shows after a restart, as far as anyone knows.
        at_first = self._store.unread()
        self._told |= {_News(device.id, message.conversation_id, message.id, message.position)
                       for message in self._store.news() for device in self._devices.devices()}
        while not subscription.closed.is_set():
            if not any(event.name == "change" for event in await subscription.next()):
                continue
            unread = self._store.unread()
            for device in self._devices.devices():
                if self._events.is_reading(device.id):
                    self._badges[device.id] = unread  # the app counts them itself
                elif unread < self._badges.get(device.id, at_first) and device.push.get("token"):
                    self._badges[device.id] = unread
                    # Without the app: iOS does it even when the user has closed it.
                    await self._send(device, {"aps": {"badge": unread}}, kept=False)
            await self._withdraw()

    async def _withdraw(self) -> None:
        """Wake the app of the iPhones that show what is no news any more: only it can take a notification away. iOS
        allows two or three of these an hour, and may hold one back: each one is about all that has changed."""
        gone = {news for news in self._told if not self._still_news(news)}
        self._told -= gone
        for identifier in {news.device for news in gone}:
            device = self._devices.device(identifier)
            if device and device.push.get("token") and not self._events.is_reading(identifier):
                await self._send(device, {"aps": {"content-available": 1}, "rev": self._store.revision},
                                 kind="background", urgent=False, kept=False)

    def _hidden(self, conversation_id: str, device: Device) -> bool:
        conversation = self._store.conversation(conversation_id)
        return (self._private or conversation is None or bool(conversation.locked)
                or bool(device.notify.get("hide")))

    def _payload(self, kind: str, message: Message, block: Block | None, device: Device,
                 silent: bool) -> dict[str, Any]:
        """Within what Apple takes. Its texts are made shorter when they are too long in bytes: an emoji has four."""
        payload: dict[str, Any] = {}
        for share in (1, 2, 4):  # with a quarter of each limit, it fits whatever the characters are
            payload = self._described(kind, message, block, device, silent, share)
            if len(_encoded(payload)) < _MAX_BYTES:
                break
        return payload

    def _described(self, kind: str, message: Message, block: Block | None, device: Device, silent: bool,
                   share: int) -> dict[str, Any]:
        conversation = self._store.conversation(message.conversation_id)
        agent = self._store.agent(conversation.agent_id) if conversation else None
        about: dict[str, Any] = {"type": kind, "conversation": message.conversation_id, "message": message.id}
        if not self._private:
            about |= {"rev": self._store.revision, "position": message.position}
            if block is not None:
                about["block"] = block.id  # even when all the rest is hidden: the app has to know that it is answered
        aps: dict[str, Any] = {"badge": self._devices.unread(), "thread-id": message.conversation_id,
                               "mutable-content": 1, "interruption-level": "passive" if silent else "active"}
        if not silent:
            aps["sound"] = "default"
        if self._hidden(message.conversation_id, device) or conversation is None or agent is None:
            # The app has the words for it, in the user's language.
            return {"aps": {**aps, "alert": {"loc-key": f"HIDDEN_{_CATEGORY[kind]}"}, "category": "HIDDEN"}, **about}
        body = plain(message.text)
        if kind == "failed":
            body = message.error
            about["failure"] = message.failure
        if block is not None:
            about |= {"block": block.id, "options": [cut(option, _OPTION_CHARS // share)
                                                     for option in block.data.get("options", [])]}
            body = plain(str(block.data.get("question") or "")) if kind == "question" else ""
            if kind == "phone":
                about["phone"] = {name: cut(value, _PHONE_CHARS // share)
                                  for name, value in block.data.items() if value}
        alert: dict[str, Any] = {"title": cut(agent.name, _NAME_CHARS // share),
                                 "subtitle": cut(conversation.title, _NAME_CHARS // share)}
        alert |= {"body": cut(body, _BODY_CHARS // share)} if body else {"loc-key": _CATEGORY[kind]}
        return {"aps": {**aps, "alert": alert, "category": _CATEGORY[kind]}, **about, "agent": agent.id}

    async def _send(self, device: Device, payload: dict[str, Any], collapse: str = "", **how: Any) -> None:
        known = await self._apple.send(device.push["token"], device.push.get("environment", ""), payload,
                                       collapse=collapse[:64], **how)
        now = self._devices.device(device.id)
        if not known and now and now.push.get("token") == device.push["token"]:  # not one that came meanwhile
            self._devices.update_device(device.id, {"push": {}})

    def close(self) -> None:
        """An incognito conversation is over: what waited to ring has nothing left to say."""
        for task in self._tasks:
            task.cancel()

    # ── Live Activities ──

    async def follow(self) -> None:
        """Until the server stops: what each activity shows, at most every 15 s, but a question at once."""
        subscription = self._events.subscribe()
        sent: dict[str, tuple[float, str]] = {}  # answer -> when, and the question that it showed
        late = self._store.followed()  # their answer may have ended with the server
        while not subscription.closed.is_set():
            events: list[Event] = []
            try:
                async with asyncio.timeout(1 if late else 60):
                    events = await subscription.next()
            except TimeoutError:
                pass
            orphans, self._store.orphans = self._store.orphans, []
            for device_id, token in orphans:
                await self._end_activity(device_id, token)
            moved = {event.data["message"] for event in events if event.name == "live" and "action" in event.data}
            moved |= {row["id"] for event in events if event.name == "change" for row in event.data.get("messages", ())
                      if row["role"] == "agent"}
            for answer_id in moved | late:
                late.discard(answer_id)
                answer = self._store.message(answer_id)
                if answer is None or not (tokens := self._activities(answer)):
                    continue
                over = answer.status not in ("running", "queued")
                question = next((block for block in self._store.blocks(answer_id) if block.open and
                                 block.type == "question"), None) if not over else None
                at, before = sent.get(answer_id, (0.0, ""))
                if not over and time.monotonic() - at < ACTIVITY_S and (question.id if question else "") == before:
                    late.add(answer_id)
                    continue
                sent[answer_id] = (time.monotonic(), question.id if question else "")
                for holder, device_id, token in tokens:
                    await self._update_activity(answer, question, holder, device_id, token, over)
                if over:
                    sent.pop(answer_id)

    async def _end_activity(self, device_id: str, token: str) -> None:
        """Nothing is left of what it showed."""
        if device := self._devices.device(device_id):
            now = int(time.time())
            state = {"status": "stopped", "actions": 0, "started_at": None, "message": "", "hidden": True}
            await self._apple.send(token, device.push.get("environment", ""), {"aps": {
                "timestamp": now, "event": "end", "content-state": state, "dismissal-date": now}}, kind="liveactivity")

    def _activities(self, answer: Message) -> list[tuple[str, str, str]]:
        """(message, device, token). The app may have given its token before the answer existed."""
        return [(holder, device, token) for holder in [answer.id, *(one.id for one in
                                                                    self._store.turn_messages(answer.id))]
                for device, token in self._store.activities(holder)]

    async def _update_activity(self, answer: Message, question: Block | None, holder: str, device_id: str, token: str,
                               over: bool) -> None:
        device = self._devices.device(device_id)
        if device is None:
            return
        hidden = self._hidden(answer.conversation_id, device)
        steps = self._store.steps(answer.id)
        actions = answer.actions if over else sum(step.kind != "text" for step in steps)
        state: dict[str, Any] = {"status": answer.status, "actions": actions, "started_at": answer.started_at,
                                 "message": answer.id, "hidden": hidden}
        if question is not None:
            state["question"] = {"block": question.id} if hidden else {
                "block": question.id, "text": cut(question.data["question"], _QUESTION_CHARS),
                "options": [cut(option, 60) for option in question.data["options"][:3]]}
        elif not hidden and (said := next((step for step in reversed(steps) if step.kind == "text"), None)):
            state["said"] = cut(plain(said.detail or said.label), _SAID_CHARS)
        now = int(time.time())
        aps = {"timestamp": now, "event": "end" if over else "update", "content-state": state,
               **({"dismissal-date": now + (_RESUME_S if answer.status == "stopped" else 0)} if over else {})}
        known = await self._apple.send(token, device.push.get("environment", ""), {"aps": aps}, kind="liveactivity",
                                       urgent=over or question is not None)
        if over or not known:
            self._store.end_activity(holder)
