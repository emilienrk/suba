"""The harness: a whole server in a temporary home, with fake CLIs, and an app that talks to its service."""

import asyncio
import json
import os
import sys
import tempfile
from collections.abc import AsyncIterator, Callable
from contextlib import AbstractAsyncContextManager
from itertools import count
from pathlib import Path
from typing import Any

import pytest
import yaml

from suba import run, turn
from suba.config import BACKENDS, load
from suba.daemon import Suba, serve
from suba.engine import Engine
from suba.events import Event, Subscription
from suba.paths import Paths
from suba.service import Service
from suba.store import Store

from .client import Client

FAKES = Path(__file__).parent / "fakes"


class App:
    """What the iPhone does: it sends messages, and keeps a copy of everything from the events alone."""

    def __init__(self) -> None:
        self.service: Service
        self.epoch = ""
        self.after = 0  # the last revision received
        self.rows: dict[str, dict[str, dict[str, Any]]] = {"agents": {}, "conversations": {}, "messages": {},
                                                           "devices": {}, "tasks": {}}
        self.on_incognito: Callable[[dict[str, Any]], None] = lambda data: None
        self.live: dict[str, dict[int, Any]] = {}  # answer -> step -> its text, or its action
        self.log: list[Event] = []
        self._ids = count(1)
        self._subscription: Subscription | None = None
        self._reader: asyncio.Task[None] | None = None

    def connect(self, service: Service) -> None:
        self.service = service
        self.epoch = self.epoch or service.bootstrap()["epoch"]
        self._subscription = service.follow(self.epoch, self.after)
        self._reader = asyncio.create_task(self._read(self._subscription))

    async def disconnect(self) -> None:
        if self._subscription and self._reader:
            self._subscription.close()
            self._reader.cancel()
            await asyncio.gather(self._reader, return_exceptions=True)
        self.live.clear()

    @property
    def is_behind(self) -> bool:
        """It has not received yet all that the server published."""
        subscription = self._subscription
        return subscription is not None and not subscription.closed.is_set() and bool(subscription._waiting)

    async def _read(self, subscription: Subscription) -> None:
        while True:
            for event in await subscription.next():
                self.receive(event)

    def receive(self, event: Event) -> None:
        self.log.append(event)
        assert event.name in ("live", "change", "incognito")
        if event.name == "incognito":
            return self.on_incognito(event.data)
        if event.name == "live":
            self._on_live(event.data)
        else:
            self._on_change(event)

    def _on_live(self, data: dict[str, Any]) -> None:
        if "steps" in data:  # the whole state
            self.live[data["message"]] = {step["n"]: step for step in data["steps"]}
        steps = self.live.setdefault(data["message"], {})
        if "add" in data:
            steps[data["step"]] = steps.get(data["step"], "") + data["add"]
        else:
            steps[data["step"]] = data.get("text", data.get("action"))

    def _on_change(self, event: Event) -> None:
        assert event.id is not None and event.id > self.after
        self.after = event.id
        # First what was deleted: since then, something else may have been made with the same id.
        for deleted in event.data.get("deleted", ()):
            self.rows[f"{deleted['kind']}s"].pop(deleted["id"], None)
            self.rows["messages"] = {id: message for id, message in self.rows["messages"].items()
                                     if message["conversation"] != deleted["id"]}
        for table, rows in self.rows.items():
            for row in event.data.get(table, ()):
                rows[row["id"]] = row

    # ── what the user does and sees ──

    def say(self, text: str, conversation: str = "main", hold: bool = False) -> str:
        """Returns the message's id."""
        return str(self.service.send(conversation, f"m{next(self._ids)}", text, hold=hold)["id"])

    def messages(self, conversation: str = "main") -> list[dict[str, Any]]:
        found = [message for message in self.rows["messages"].values() if message["conversation"] == conversation]
        return sorted(found, key=lambda message: int(message["position"]))

    def answers(self, conversation: str = "main") -> list[dict[str, Any]]:
        return [message for message in self.messages(conversation) if message["role"] == "agent"]

    def texts(self, conversation: str = "main") -> list[str]:
        return [message["text"] for message in self.messages(conversation)]


class Harness:
    def __init__(self, home: Path) -> None:
        self.paths = Paths(home / "suba")
        self.fakes = home / "fakes"
        self.home = home / "home"
        self.app = App()
        self.suba: Suba
        self._server: AbstractAsyncContextManager[Suba] | None = None
        self._clients: list[Client] = []
        self.paths.home.mkdir()
        self.fakes.mkdir()
        self.home.mkdir()
        for name in BACKENDS:
            script = self.fakes / name
            script.write_text(f'#!/bin/sh\nexec "{sys.executable}" "{FAKES / f"fake_{name}.py"}" "$@"\n')
            script.chmod(0o755)
        self.configure()

    @property
    def service(self) -> Service:
        return self.suba.service

    @property
    def store(self) -> Store:
        return self.suba.store

    @property
    def engine(self) -> Engine:
        return self.suba.engine

    def configure(self, secrets: str = "", **settings: Any) -> None:
        backends = {name: {"path": str(self.fakes / name)} for name in BACKENDS}
        for name, more in settings.pop("backends", {}).items():
            backends[name] |= more
        settings = {"timezone": "Europe/Paris", "backends": backends, "api": {"port": 0}, **settings}
        self.paths.config.write_text(yaml.safe_dump(settings))
        self.paths.env.write_text(secrets)

    async def start(self, agent: str = "claude", **choices: object) -> None:
        """`agent` is the CLI of the only agent, and `choices` its other columns."""
        self._server = serve(self.paths, load(self.paths))
        self.suba = await self._server.__aenter__()
        for column, value in {"backend": agent, **choices}.items():
            self.store._db.execute(f"UPDATE agents SET {column} = ?", (value,))
        self.app.connect(self.service)

    async def client(self) -> Client:
        """A device that is paired, over the network. Once it has an answer, the app has what this changed."""
        client = Client(f"http://127.0.0.1:{self.suba.port}")
        self._clients.append(client)
        ask = client.call

        async def call(*arguments: Any, **options: Any) -> Any:
            answer = await ask(*arguments, **options)
            await self.until(lambda: True)
            return answer

        client.call = call  # type: ignore[method-assign]
        await client.pair(self.suba.auth.new_code())
        return client

    async def stop(self) -> None:
        for client in self._clients:
            await client.http.aclose()
        self._clients.clear()
        if self._server is not None:
            server, self._server = self._server, None
            await self.app.disconnect()
            await server.__aexit__(None, None, None)

    async def restart(self) -> None:
        backend = self.store.default_agent().backend  # type: ignore[union-attr]
        clients, self._clients = self._clients, []  # they stay on: only the server goes away
        await self.stop()
        self._clients = clients
        await self.start(backend)

    def mode(self, agent: str, mode: str) -> None:
        (self.fakes / f"{agent}.mode").write_text(mode)

    def release(self, name: str) -> None:
        """End the work of the agent that was told `HOLD name`."""
        (self.fakes / f"{name}.released").touch()

    def calls(self, agent: str | None = None) -> list[dict[str, Any]]:
        file = self.fakes / "calls.jsonl"
        # A fake may still be writing the last line: only those it has ended count.
        lines = file.read_text().split("\n")[:-1] if file.exists() else []
        return [call for call in map(json.loads, lines) if agent in (None, call["agent"])]

    async def until(self, condition: Callable[[], Any], timeout: float = 6) -> Any:
        """Wait for something, and for the app to have all that came with it: on a slow machine, it comes later."""
        deadline = asyncio.get_running_loop().time() + timeout
        while self.app.is_behind or not (value := condition()):
            if asyncio.get_running_loop().time() > deadline:
                raise AssertionError(f"timed out; the app shows: {json.dumps(self.app.rows['messages'], indent=1)}")
            await asyncio.sleep(0.01)
        return value

    async def ends(self, status: str = "done", conversation: str = "main") -> dict[str, Any]:
        """Wait until nothing works in a conversation, and return its last answer."""
        def last() -> dict[str, Any] | None:
            messages = self.app.messages(conversation)
            answers = self.app.answers(conversation)
            quiet = not any(message["status"] in ("queued", "running") for message in messages)
            return answers[-1] if answers and quiet and conversation not in self.engine.workers else None

        answer: dict[str, Any] = await self.until(last)
        assert answer["status"] == status, answer
        return answer

    async def exchange(self, text: str, conversation: str = "main") -> str:
        """Send a message, and return its answer."""
        self.app.say(text, conversation)
        return str((await self.ends(conversation=conversation))["text"])

    async def works(self, count: int = 1) -> None:
        """Wait until the CLIs were called that many times."""
        await self.until(lambda: len(self.calls()) >= count)


@pytest.fixture(autouse=True)
def fast(monkeypatch: pytest.MonkeyPatch) -> None:
    """Short delays, and an environment whose secrets must not reach the agents."""
    monkeypatch.setattr(run, "GRACE_S", 0.4)
    monkeypatch.setattr(turn, "RETRY_DELAY_S", 0.05)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "leak")
    monkeypatch.setenv("SOME_API_KEY", "leak")
    monkeypatch.setenv("WEBHOOK_SECRET", "leak")
    monkeypatch.setenv("CLAUDECODE", "1")


@pytest.fixture
async def suba(monkeypatch: pytest.MonkeyPatch) -> AsyncIterator[Harness]:
    """Not started, so that a test can configure it first."""
    # A short path: a Unix socket's is limited to 104 characters on macOS.
    with tempfile.TemporaryDirectory(prefix="suba-", dir=os.environ.get("TMPDIR", "/tmp")) as directory:
        harness = Harness(Path(directory).resolve())
        monkeypatch.setenv("FAKE_DIR", str(harness.fakes))
        # The CLIs keep their sessions in the home directory, and ours erases them there.
        monkeypatch.setenv("HOME", str(harness.home))
        for name in ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "CODEX_SQLITE_HOME", "XDG_DATA_HOME"):
            monkeypatch.delenv(name, raising=False)
        yield harness
        await harness.stop()
