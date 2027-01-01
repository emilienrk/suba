"""Conversations that leave nothing: a database in memory, a folder of their own, and an agent that knows nobody.

Everything else is the same code as for the others, on a store that is not written anywhere."""

import asyncio
import shutil
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from . import prompts
from .agents import CARD, Agents
from .asking import Asking
from .attachments import Attachments
from .config import Config, McpServer
from .engine import Engine
from .erasing import Eraser
from .events import Event, Events
from .files import read_text, write_if_changed
from .paths import Paths
from .push import Apple, Notifier
from .run import Access
from .service import Refused, Service
from .store import Agent, File, Store
from .tools import Tools
from .vault import Vault

ALONE_S = 900.0  # without the app that opened it
_CHECK_S = 30.0
PREFIX = "incognito:"


class _Store(Store):
    """Only the CLI's id for its session goes to the disk: it has to be erased even after a crash."""

    def __init__(self, folder: Path, events: Events, main: Store, held: set[str]) -> None:
        super().__init__(None, events.publish, folder)
        self._main = main
        self._held = held

    def open_session(self, conversation_id: str, agent_id: str, backend: str, cli_id: str) -> None:
        self._held.add(cli_id)
        self._main.expire_in(backend, cli_id, self.folder)
        super().open_session(conversation_id, agent_id, backend, cli_id)

    def expire(self, backend: str, cli_id: str, agent_id: str) -> None:
        self._main.expire_in(backend, cli_id, self.folder)
        self._held.discard(cli_id)

    def set_activity(self, message_id: str, device_id: str, token: str) -> None:
        if self.device(device_id) is None and (device := self._main.device(device_id)):
            self.add_device(device_id, device.name, device.public_key)
        super().set_activity(message_id, device_id, token)


class _Events(Events):
    """The app keeps these changes in memory only: they have another name, and no number."""

    def __init__(self, main: Events) -> None:
        super().__init__()
        self._main = main

    def publish(self, event: Event) -> None:
        super().publish(event)
        self._main.publish(event if event.name == "live" else Event("incognito", event.data))


class _Agents(Agents):
    """One agent, that reads files and the web, and changes nothing."""

    def __init__(self, paths: Paths, config: Config, vault: Vault, room: Path, name: str, instructions: str) -> None:
        super().__init__(paths, config, vault)
        self._room = room
        self._name = name
        self._instructions = instructions

    def folder(self, agent: Agent) -> Path:
        return self._room

    def access(self, agent: Agent, files: list[File], own_command: bool = False, conversation_id: str = "") -> Access:
        return Access(read_only=True, web=bool(agent.web), private=tuple(map(str, self._paths.private)))

    def secret_names(self, agent: Agent) -> list[str]:
        return []

    def tools(self, agent: Agent) -> list[str]:
        return ["show", "ask_user"] if agent.suba_tools or not agent.neutral else []

    def files(self, agent: Agent) -> dict[str, str]:
        if agent.neutral:
            return {}
        return {CARD: prompts.RULES.format(name=agent.name, rules=prompts.RULE_INCOGNITO),
                "SOUL.md": read_text(self._room / "SOUL.md") or ""}

    def instructions(self, agent: Agent) -> str:
        return self._instructions

    def transcript(self, agent: Agent, conversation_id: str) -> Path:
        return self._room / "conversation.txt"

    def forget(self, conversation_id: str) -> None:
        (self._room / "conversation.txt").unlink(missing_ok=True)

    def _prepare(self, agent: Agent) -> dict[str, str]:
        write_if_changed(self._room / "SOUL.md", self._instructions)
        return super()._prepare(agent)

    def _servers(self, agent: Agent, backend: str, secrets: dict[str, str]) -> dict[str, McpServer]:
        # Nobody can tell a tool that reads from one that changes something: only ours is left.
        return {"suba": self._own_server(PREFIX + self._name, agent)} if self.tools(agent) else {}


@dataclass(frozen=True)
class Room:
    conversation_id: str
    agent_id: str
    folder: Path
    store: Store
    engine: Engine
    service: Service
    tools: Tools
    notifier: Notifier | None
    devices: set[str] = field(default_factory=set)  # those that opened it


class Incognito:
    def __init__(self, config: Config, paths: Paths, store: Store, events: Events, engine: Engine, eraser: Eraser,
                 vault: Vault, apple: Apple | None) -> None:
        self._config = config
        self._paths = paths
        self._store = store
        self._events = events
        self._engine = engine
        self._eraser = eraser
        self._vault = vault
        self._apple = apple
        self._seen: dict[str, float] = {}  # when one of the devices of each room was last connected
        self.rooms: dict[str, Room] = {}
        shutil.rmtree(paths.incognito, ignore_errors=True)  # what a crash left

    def open(self, conversation_id: str, agent_id: str | None, device: str) -> dict[str, Any]:
        """The conversation exists from now on, for this device and the others."""
        if conversation_id in self.rooms:
            self.rooms[conversation_id].devices.add(device)
            return self._state(self.rooms[conversation_id]).data
        agent = self._store.agent(agent_id) if agent_id else self._store.default_agent()
        if agent is None:
            raise Refused("not_found", f"there is no agent {agent_id!r}")
        folder = self._paths.incognito / conversation_id
        folder.mkdir(mode=0o700, parents=True)
        events = _Events(self._events)
        store = _Store(folder, events, self._store, self._eraser.held)
        store.add_agent(agent.id, agent.name, agent.backend, bool(agent.neutral))
        store.update_agent(agent.id, {
            "models": agent.models, "effort": agent.effort, "web": agent.web, "terminal": 0,
            "memory": 0, "memory_write": 0, "suba_tools": agent.suba_tools})
        store.set_setting("model_choices", self._store.setting("model_choices", {}))
        store.add_conversation(conversation_id, agent.id, agent.name if agent.neutral else "",
                               titled=bool(agent.neutral))
        agents = _Agents(self._paths, self._config, self._vault, folder, conversation_id,
                         self._engine.agents.instructions(agent))
        attachments = Attachments(Paths(folder), private=self._paths)
        engine = Engine(self._config, store, events, agents, self._engine.backends, self._vault, attachments)
        engine.share_places(self._engine)
        notifier = None
        if self._apple is not None:
            notifier = Notifier(self._apple, store, events, devices=self._store, screens=self._events)
            engine.notify = notifier.notify
            engine.spawn(notifier.follow())
        asking = Asking(store)
        service = Service(store, events, engine, asking, self._eraser)
        self.rooms[conversation_id] = Room(conversation_id, agent.id, folder, store, engine, service,
                                           Tools(store, engine, service, asking, attachments), notifier, {device})
        self._seen[conversation_id] = time.monotonic()
        return self._state(self.rooms[conversation_id]).data

    def _state(self, room: Room) -> Event:
        conversation = room.store.conversation(room.conversation_id)
        assert conversation is not None
        return Event("incognito", {"conversations": [room.store.view(conversation)], "messages": [
            room.store.view(message) for message in room.store.messages(room.conversation_id)]})

    def states(self) -> list[Event]:
        """For an app that arrives: these changes are never sent again."""
        return [event for room in self.rooms.values() for event in (self._state(room), *room.engine.live())]

    def service_of(self, kind: str, identifier: str) -> Service | None:
        """The service of the incognito conversation that holds this conversation, message, file or block."""
        for room in self.rooms.values():
            if getattr(room.store, kind)(identifier) is not None:
                return room.service
        return None

    async def close(self, conversation_id: str) -> None:
        """Forget everything, the CLI's session included."""
        room = self.rooms.get(conversation_id)
        if room is None:
            return
        await room.engine.stop(conversation_id)
        if self.rooms.pop(conversation_id, None) is None:
            return  # somebody else was closing it
        self._seen.pop(conversation_id, None)
        if room.notifier is not None:
            room.notifier.close()
        await room.engine.shutdown()
        for session in room.store.sessions(conversation_id):
            self._eraser.held.discard(session.cli_id)
        room.store.close()
        shutil.rmtree(room.folder, ignore_errors=True)
        self._events.publish(Event("incognito", {"deleted": [{"kind": "conversation", "id": conversation_id}]}))
        self._eraser.wake()

    async def keep(self, conversation_id: str) -> None:
        """Make it a conversation like the others. Its agent finds its memory and its rights again."""
        room = self.rooms.get(conversation_id)
        if room is None:
            raise Refused("not_found", "there is no such incognito conversation")
        if room.store.busy(conversation_id):
            raise Refused("conflict", "this conversation is at work")
        files = [file.id for file in room.store.files_of(conversation_id)]
        rows = room.store.export(conversation_id)
        self._paths.files.mkdir(mode=0o700, parents=True, exist_ok=True)
        for file in files:
            shutil.move(room.folder / "files" / file, self._paths.files / file)
        agent = self._store.agent(room.agent_id) or self._store.default_agent()
        assert agent is not None
        await self.close(conversation_id)
        self._store.restore(rows, agent.id)

    async def loop(self) -> None:
        """An app that went away without closing them, or a phone that is lost, whatever the other devices do."""
        while True:
            await asyncio.sleep(_CHECK_S)
            now = time.monotonic()
            for room in list(self.rooms.values()):
                if any(self._events.is_reading(device) for device in room.devices):
                    self._seen[room.conversation_id] = now
                elif now - self._seen.get(room.conversation_id, now) > ALONE_S:
                    await self.close(room.conversation_id)

    async def close_all(self) -> None:
        for conversation_id in list(self.rooms):
            await self.close(conversation_id)
