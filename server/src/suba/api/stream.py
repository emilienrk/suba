"""The stream of events (server-sent events), which stays open for as long as the app is on the screen."""

import asyncio
import contextlib
from collections.abc import AsyncIterator

from starlette.types import Receive, Scope, Send

from ..events import Event, Subscription

PING_S = 20.0  # Cloudflare cuts a connection that is silent for 125 s
GROUP_S = 0.05


class EventStream:
    """An ASGI response. It ends when the subscription is closed, or when the client leaves."""

    def __init__(self, subscription: Subscription) -> None:
        self._subscription = subscription

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        async def write() -> None:
            async for text in _written(self._subscription):
                await send({"type": "http.response.body", "body": text.encode(), "more_body": True})

        async def left() -> None:
            while (await receive())["type"] != "http.disconnect":
                pass

        await send({"type": "http.response.start", "status": 200, "headers": [
            (b"content-type", b"text/event-stream; charset=utf-8"), (b"cache-control", b"no-store")]})
        # Not a TaskGroup: whichever ends first ends the others, even a write that a stuck client holds.
        tasks = [asyncio.create_task(work) for work in (write(), left(), self._subscription.closed.wait())]
        try:
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        finally:
            self._subscription.close()
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
        with contextlib.suppress(OSError, TimeoutError):
            async with asyncio.timeout(1):
                await send({"type": "http.response.body", "body": b"", "more_body": False})


async def _written(subscription: Subscription) -> AsyncIterator[str]:
    yield ": ping\n\n"
    while True:
        try:
            async with asyncio.timeout(PING_S):
                events = await subscription.next()
        except TimeoutError:
            yield ": ping\n\n"
            continue
        yield "".join(map(_format, grouped(events)))
        if any(event.name == "reset" for event in events):
            return
        # The first words leave at once, and what comes just after them leaves together.
        await asyncio.sleep(GROUP_S)


def grouped(events: list[Event]) -> list[Event]:
    """Pieces of text that follow each other in the same step become one."""
    result: list[Event] = []
    last: dict[str, int] = {}  # message -> where its last live event is
    for event in events:
        if event.name == "live":
            message = event.data["message"]
            index = last.get(message)
            if index is not None and "add" in event.data:
                before = result[index]
                if "add" in before.data and before.data["step"] == event.data["step"]:
                    result[index] = Event("live", {**before.data, "add": before.data["add"] + event.data["add"]})
                    continue
            last[message] = len(result)
        else:
            last.clear()  # a change keeps its place among the texts
        result.append(event)
    return result


def _format(event: Event) -> str:
    number = f"id: {event.id}\n" if event.id is not None else ""
    return f"{number}event: {event.name}\ndata: {event.text}\n\n"
