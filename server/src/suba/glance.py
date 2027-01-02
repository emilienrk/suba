"""What waits for the user, for the widgets of an iPhone: they ask for it, and Apple tells them when it has changed."""

import asyncio
import contextlib
import hashlib
import time
from typing import Any

from .events import Events
from .push import Apple, cut, plain
from .store import Block, Conversation, Device, Store
from .wire import dumps

_FIRST = 8  # of each kind: no widget has room for more
_QUESTION_CHARS = 300
_OPTION_CHARS = 120  # more than a button has room for: nobody chooses what was cut
# iOS has a budget for these, and nobody knows it: what comes together counts once, and only what is urgent never waits.
_TOGETHER_S = 3.0
_APART_S = 300.0
_GONE_S = 7 * 86400  # a widget that is still there asks more often than that


def glance(store: Store, device: Device) -> dict[str, Any]:
    """Nothing but numbers when this device hides the content, or for a locked conversation. An incognito one is in
    another store."""
    hides = bool(device.notify.get("hide"))

    def part(found: list[tuple[Conversation, dict[str, Any]]]) -> dict[str, Any]:
        first = [{"conversation": one.id, "title": one.title, "agent": one.agent_id, **more}
                 for one, more in found if not (hides or one.locked)]
        return {"count": len(found), "first": first[:_FIRST]}

    return {"questions": part([(one, _asked(block)) for block, one in store.open_questions()]),
            "work": part([(one, {"at": since}) for one, since in store.at_work()]),
            "unread": part([(one, {"at": one.active_at}) for one in store.unread_conversations()])}


def _asked(block: Block) -> dict[str, Any]:
    """Only a question can be answered from there. The rest has to be read whole, in the app."""
    about = {"message": block.message_id, "block": block.id, "type": block.type}
    if block.type != "question":
        return about
    return {**about, "text": cut(plain(block.data["question"]), _QUESTION_CHARS),
            "options": [cut(option, _OPTION_CHARS) for option in block.data["options"]]}


def digest(shown: dict[str, Any]) -> str:
    """Two words: one for what is urgent, and one for all of it. The questions are, and so is what has just been hidden:
    its title is still on the screen."""
    urgent = [shown["questions"], *(part["count"] - len(part["first"]) for part in shown.values())]
    return " ".join(hashlib.sha256(dumps(one).encode()).hexdigest()[:16] for one in (urgent, shown))


async def keep_fresh(apple: Apple, store: Store, events: Events) -> None:
    """Until the server stops: iOS draws the widgets again when what they show is not true any more."""
    subscription = events.subscribe()
    told: dict[str, float] = {}  # device -> when
    wait: float | None = 0.0  # what was at work when the server stopped is not any more
    while True:
        with contextlib.suppress(TimeoutError):
            async with asyncio.timeout(wait):
                while not any(event.name == "change" for event in await subscription.next()):
                    pass
        await asyncio.sleep(_TOGETHER_S)
        wait = None
        for widgets in store.widgets(time.time() - _GONE_S):
            device = store.device(widgets.device_id)
            if device is None or events.is_reading(device.id):  # the app sees to it by itself
                continue
            now = digest(glance(store, device))
            if now == widgets.shown:
                continue
            left = told.get(device.id, 0.0) + _APART_S - time.time()
            is_urgent = now.split()[0] != widgets.shown.split()[0]
            if left > 0 and not is_urgent:
                wait = min(wait or left, left)
                continue
            told[device.id] = time.time()
            store.set_shown(widgets.token, now)
            known = await apple.send(widgets.token, widgets.environment, {"aps": {"content-changed": True}},
                                     kind="widgets", urgent=is_urgent, kept=False)
            if not known:
                store.forget_widgets(widgets.token)
