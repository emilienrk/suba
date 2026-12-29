"""How an agent gives missions to sub-agents: itself, in other conversations, maybe with another CLI.

It never waits for them. See `reports` for how it learns what they did."""

from dataclasses import dataclass
from typing import Any

from . import prompts, reports, shapes
from .conversation import new_id
from .engine import Engine, Running
from .service import Service
from .store import TITLE_CHARS, Agent, Conversation, Message, Store

MOST_AT_WORK = 4  # at once, for one chief
_READ_CHARS = 40_000
_TAKES = {"start": ("title", "text", "backend", "model", "effort"), "write": ("id", "text"), "stop": ("id",),
          "read": ("id", "from"), "list": ()}


@dataclass
class _Given:
    title: str = ""
    text: str = ""
    backend: str | None = None
    model: str | None = None
    effort: str | None = None
    id: str = ""


class Delegation:
    def __init__(self, store: Store, engine: Engine, service: Service) -> None:
        self._store = store
        self._engine = engine
        self._service = service

    async def call(self, turn: Running, agent: Agent, arguments: dict[str, Any]) -> str:
        """Raises ValueError or Refused with what the agent has to correct."""
        chief = self._store.conversation(turn.conversation_id)
        assert chief is not None  # its turn is at work
        if chief.chief is not None:  # the same agent, with the same tools: only the conversation tells
            raise ValueError("you are a sub-agent yourself: do this work, without giving it to another one")
        if chief.origin.startswith("webhook:"):
            raise ValueError("not in the conversation of a webhook: what it says comes from outside")
        action, given = arguments.get("action"), {name: arguments[name] for name in arguments if name != "action"}
        if action not in _TAKES:
            raise ValueError(f"unknown action {action!r} (known: {', '.join(_TAKES)})")
        for name in given:
            if name not in _TAKES[action]:
                raise ValueError(f"{name}: not for {action}, which takes {', '.join(_TAKES[action]) or 'nothing'}")
        start = given.pop("from", 0)
        values = shapes.build(_Given, given)
        if action == "list":
            return self._list(chief)
        if action == "start":
            return await self._start(turn, agent, chief, values)
        one = self._one(chief, values.id)
        if action == "write":
            return self._write(turn, agent, one, values.text)
        if action == "stop":
            if one.id not in self._store.on_mission(chief.id):
                raise ValueError("it is not at work for you")
            await self._service.stop(one.id)
            return "Stopped."
        if not isinstance(start, int) or start < 0:
            raise ValueError("from: a number of characters, from 0")
        return self._read(one, start)

    async def _start(self, turn: Running, agent: Agent, chief: Conversation, given: _Given) -> str:
        title, text = " ".join(given.title.split()), given.text.strip()
        if not title or len(title) > TITLE_CHARS:
            raise ValueError(f"title: from 1 to {TITLE_CHARS} characters, in the user's language")
        if not text:
            raise ValueError("text: the mission is empty")
        used = turn.turn  # what answers now, which may be the fallback of a task
        name = given.backend or used.backend.name
        # Not `used.effort`: the usual one of its model may not be that of another.
        choice = {"backend": name, "effort": given.effort or chief.effort or agent.effort,
                  "model": given.model or (used.model if name == used.backend.name else agent.models.get(name))}
        self._service.check_choice(choice)
        self._check_rights(agent, name)
        if given.model and not await self._engine.backends[name].knows_model(given.model):
            raise ValueError(f"model: {name} has no {given.model!r}")
        self._check_room(turn)  # nothing is awaited from here on
        chief = self._store.conversation(chief.id) or chief  # it may just have been locked
        identifier = new_id()
        with self._store.write():
            self._store.add_conversation(identifier, agent.id, title, titled=True, origin="agent", chief=chief.id,
                                         launched_by=used.id)
            self._store.update_conversations([identifier], {**choice, "locked": chief.locked})
            self._store.receive(new_id(), identifier, text, sender=chief.id)
            self._store.hold_reports(chief.id)
        self._engine.wake(identifier)
        return f"Started, with the id {identifier}. {prompts.DELEGATED}"

    def _write(self, turn: Running, agent: Agent, one: Conversation, text: str) -> str:
        if not text.strip():
            raise ValueError("text: the message is empty")
        self._check_rights(agent, one.backend or agent.backend)
        if one.id not in self._store.on_mission(turn.conversation_id):
            self._check_room(turn)
        with self._store.write():
            self._store.receive(new_id(), one.id, text.strip(), sender=turn.conversation_id)
            self._store.hold_reports(turn.conversation_id)
        self._engine.wake(one.id)
        return f"Sent. {prompts.DELEGATED}"

    def _check_rights(self, agent: Agent, backend: str) -> None:
        """A sub-agent never has more than its chief: not every CLI can be deprived of everything."""
        for right in ("terminal", "web"):
            if not getattr(agent, right) and right not in self._engine.backends[backend].withholds:
                raise ValueError(f"backend: you do not have the right {right!r}, and {backend} cannot be kept from it")

    def _check_room(self, turn: Running) -> None:
        if turn.turn.stopped:
            raise ValueError("the user stopped you")
        if len(self._store.on_mission(turn.conversation_id)) >= MOST_AT_WORK:
            raise ValueError(f"{MOST_AT_WORK} sub-agents are at work already: give this to another one once they have "
                             "finished, when you are woken")

    def _one(self, chief: Conversation, identifier: str) -> Conversation:
        for one in self._store.sub_agents(chief.id):
            if one.id == identifier:
                return one
        raise ValueError(f"you have no sub-agent {identifier!r}: see list")

    def _last(self, one: Conversation) -> Message | None:
        """The last answer to a mission."""
        answers = [message for message in self._store.messages(one.id)
                   if message.role == "agent" and message.finished is not None and self._store.is_mission(message)]
        return answers[-1] if answers else None

    def _read(self, one: Conversation, start: int) -> str:
        last = self._last(one)
        if last is None:
            raise ValueError("it has not answered yet")
        text = reports.answer_of(self._store, last)
        end = start + _READ_CHARS
        return text[start:end] + (f"\n\n[There is more, from: {end}]" if len(text) > end else "")

    def _list(self, chief: Conversation) -> str:
        at_work, lines = self._store.on_mission(chief.id), ["id | title | engine | state"]
        for one in self._store.sub_agents(chief.id):
            last = self._last(one)
            state = "at work" if one.id in at_work else last.status if last else "stopped"
            lines.append(" | ".join((one.id, one.title, " ".join(filter(None, (one.backend, one.model))), state)))
        return "\n".join(lines) if len(lines) > 1 else "No sub-agent."
