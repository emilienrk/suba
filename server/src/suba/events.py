"""What the app is told: the committed changes, numbered, and the text of the answers being written."""

import asyncio
from dataclasses import dataclass
from functools import cached_property
from typing import Any

from .wire import dumps

_MAX_WAITING = 4 * 1024 * 1024  # characters: a reader that is further behind is dropped


@dataclass(frozen=True)
class Event:
    name: str  # change, live, incognito or reset
    data: dict[str, Any]
    id: int | None = None  # the revision of a change; the others have none, and are never sent again

    @cached_property
    def text(self) -> str:
        """The data, written once for all the readers."""
        return dumps(self.data)


class Subscription:
    """The events since it was opened, in order."""

    def __init__(self, events: Events, device: str) -> None:
        self._events = events
        self.device = device
        self._waiting: list[Event] = []
        self._size = 0
        self._ready = asyncio.Event()
        self.closed = asyncio.Event()

    def put(self, event: Event) -> None:
        self._waiting.append(event)
        self._size += len(event.text)
        self._ready.set()
        # Not the readers of the server itself, which have no device: nobody would open them again.
        if self.device and self._size > _MAX_WAITING:
            self.close()

    async def next(self) -> list[Event]:
        """All the events that wait, once there is at least one."""
        await self._ready.wait()
        self._ready.clear()
        events, self._waiting, self._size = self._waiting, [], 0
        return events

    def close(self) -> None:
        self._events.remove(self)
        self.closed.set()


class Events:
    def __init__(self) -> None:
        self._subscriptions: set[Subscription] = set()
        self._shown: dict[str, str] = {}  # device -> the conversation on its screen

    def subscribe(self, device: str = "") -> Subscription:
        subscription = Subscription(self, device)
        self._subscriptions.add(subscription)
        return subscription

    def is_reading(self, device: str) -> bool:
        """The app of this device is connected: on the screen of an iPhone, or open on a Mac."""
        return any(subscription.device == device for subscription in self._subscriptions)

    def has_another(self, device: str) -> bool:
        """The app of another device is connected."""
        return any(subscription.device not in ("", device) for subscription in self._subscriptions)

    def show(self, device: str, conversation: str | None) -> None:
        """What is on the screen of this device now. Null: no conversation."""
        if conversation is None:
            self._shown.pop(device, None)
        else:
            self._shown[device] = conversation

    def is_shown(self, conversation: str, device: str | None = None) -> bool:
        """The user has this conversation before their eyes, on this device or on any of them."""
        return any(shown == conversation and device in (None, one) and self.is_reading(one)
                   for one, shown in self._shown.items())

    def was_shown(self, conversation: str, device: str) -> bool:
        """Another device had it on its screen when its connection was cut, and never said that the user had left."""
        return any(shown == conversation and one != device and not self.is_reading(one)
                   for one, shown in self._shown.items())

    def remove(self, subscription: Subscription) -> None:
        self._subscriptions.discard(subscription)

    def close(self, device: str | None = None) -> None:
        """End the subscriptions of a device, or all of them."""
        for subscription in list(self._subscriptions):
            if device is None or subscription.device == device:
                subscription.close()

    def publish(self, event: Event) -> None:
        for subscription in list(self._subscriptions):
            subscription.put(event)
