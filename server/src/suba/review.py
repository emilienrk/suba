"""Keeps the memories: reads quiet conversations again for the facts that the user said, and tidies them at night."""

import asyncio
import json
import logging
import time
from dataclasses import asdict
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

from . import prompts
from .agents import LIMITS, digests
from .config import Config
from .engine import UNAVAILABLE, Engine
from .memory import apply, contents, facts, proposals, tidy, undo, without_nothing, write
from .store import Agent, Store
from .turn import Turn

logger = logging.getLogger(__name__)

QUIET_S = 45 * 60
NIGHT_HOUR = 3
_CHECK_S = 60.0
_LOOK_BACK_S = 7 * 24 * 3600  # an agent that gets a memory does not learn from all its past
_INPUT_CHARS, _EARLIER_CHARS = 12_000, 2000
_LEAST_CHARS = 10  # "ok merci"
_RETRY_S = 6 * 3600
_MAX_FAILURES = 3
_ROOM = 0.8  # what a night leaves of a full memory
_DATE = "%Y-%m-%d %H:%M %Z"


class MemoryReview:
    """One thing at a time: a memory is never tidied while a conversation is reviewed for it."""

    def __init__(self, config: Config, store: Store, engine: Engine) -> None:
        self._config = config
        self._store = store
        self._engine = engine

    async def loop(self) -> None:
        while True:
            await self.run(time.time())
            await asyncio.sleep(_CHECK_S)

    async def run(self, now: float) -> None:
        for conversation_id, progress in self._store.quiet_conversations(now - _LOOK_BACK_S, now - QUIET_S):
            if now >= progress.get("after", 0) and not self._store.busy(conversation_id):
                await self._review(conversation_id, progress, now)
        for agent_id in self._memories():
            self._settle(agent_id)
            await self._tidy(agent_id, now)

    def _memories(self) -> list[str | None]:
        """The general one, and those of the agents that have their own."""
        return [None, *(agent.id for agent in self._store.agents() if agent.has_own_memory)]

    def _date(self, at: float) -> str:
        return datetime.fromtimestamp(at, self._config.tz).strftime(_DATE)

    def _day(self, at: float) -> str:
        return datetime.fromtimestamp(at, self._config.tz).strftime("%A %d/%m/%Y")

    # ── after each conversation ──

    async def _review(self, conversation_id: str, progress: dict[str, Any], now: float) -> None:
        words = self._store.own_words(conversation_id)
        through, at = progress.get("through", 0), progress.get("at", now)
        batch: dict[int, tuple[float, str]] = {}
        for position, (sent, text) in words.items():
            if position <= through and sent <= at:
                continue
            if batch and sum(len(text) for _, text in batch.values()) + len(text) > _INPUT_CHARS:
                break
            batch[position] = sent, text
        agent = self._agent_of(conversation_id)
        if agent is None or sum(len(text) for _, text in batch.values()) < _LEAST_CHARS:
            return
        earlier = "\n".join(text for position, (_, text) in words.items() if position < min(batch))[-_EARLIER_CHARS:]
        agents = self._engine.agents
        files = agents.writable(agent)
        owner = None if agent.writes_memory else agent.id
        turn: Turn | None = None
        try:
            memory = contents(files)
            known = contents({name: path for name, path in agents.readable(agent).items() if name not in files})
            if waiting := self._store.memory_changes(owner, "waiting"):
                known["waiting"] = "\n".join(change.after for change in waiting)
            about = {"name": agent.name, "description": agent.description, "instructions": agents.instructions(agent)}
            shown = {name: without_nothing(text) for name, text in memory.items()}
            data = {"memory": shown, **({"known": known} if known else {}), **({"agent": about} if owner else {}),
                    **({"earlier": earlier} if earlier else {}),
                    "messages": {str(position): {"date": self._day(sent), "text": text}
                                 for position, (sent, text) in batch.items()}}
            prompt = prompts.REVIEW_OWN if owner else prompts.REVIEW
            prompt += prompts.REVIEW_FORMAT.replace("{file}", max(files))
            turn = await self._ask(prompt, data, agent, light="after" not in progress)
            present = self._agent_of(conversation_id)
            if present is None or present.id != agent.id or agents.writable(present) != files:
                return  # its rights changed meanwhile: it is read again with the new ones
            assert turn.run.result is not None
            done, waiting_now = apply(files, proposals(turn.run.result.text),
                                      {str(position): text for position, (_, text) in batch.items()}, self._date(now),
                                      memory, 5 if owner else 2)
        except (OSError, RuntimeError, ValueError) as error:
            logger.warning("the memory review of a conversation failed", exc_info=True)
            failures = progress.get("failures", 0) + (not isinstance(error, _Unavailable))
            if failures < _MAX_FAILURES:
                self._store.set_review(conversation_id, {**progress, "failures": failures, "after": now + _RETRY_S})
                return  # after that, these messages are given up
            done, waiting_now = [], []
        for state, changes in (("done", done), ("waiting", waiting_now)):
            for change in changes:
                self._store.add_memory_change(owner, state, asdict(change))
        self._store.set_review(conversation_id, {"through": max(batch), "at": max(sent for sent, _ in batch.values())})

    async def _ask(self, prompt: str, data: dict[str, Any], agent: Agent, *, light: bool) -> Turn:
        """With a cheap model first, then with the agent's own."""
        turn = await self._engine.ask(prompt + json.dumps(data, ensure_ascii=False), agent, light=light)
        if turn.run.result is None or not turn.ok:
            raise (_Unavailable if turn.failure in UNAVAILABLE else RuntimeError)(turn.run.error)
        return turn

    def _agent_of(self, conversation_id: str) -> Agent | None:
        conversation = self._store.conversation(conversation_id)
        return self._store.agent(conversation.agent_id) if conversation else None

    def _settle(self, agent_id: str | None) -> None:
        """Write the facts that waited for room, now that there is some."""
        files = self.files(agent_id)
        for change in reversed(self._store.memory_changes(agent_id, "waiting")):
            if change.file in files and (position := write(files, change)) is not None:
                self._store.set_memory_change(change.id, "done", position)

    # ── at night ──

    def _night(self, now: float) -> float:
        """When the last one began. A server that was off then tidies when it is back."""
        moment = datetime.fromtimestamp(now, self._config.tz)
        night = moment.replace(hour=NIGHT_HOUR, minute=0, second=0, microsecond=0)
        return (night if night <= moment else night - timedelta(days=1)).timestamp()

    async def _tidy(self, agent_id: str | None, now: float) -> None:
        key = agent_id or ""
        last: dict[str, Any] = self._store.setting("memory_tidied", {}).get(key) or {}
        if not last:
            self._tidied(key, {"at": now})  # the first time is the next night
        if not last or last["at"] >= self._night(now) or now < last.get("after", 0):
            return
        agent = (self._store.agent(agent_id) if agent_id else
                 next((agent for agent in self._store.agents() if agent.writes_memory), self._store.default_agent()))
        files = self.files(agent_id)
        try:
            memory = contents(files)
            known = {name: found for name, text in memory.items() if (found := facts(text))}
            waiting = self._store.memory_changes(agent_id, "waiting")
            full = waiting or any(len(text) > LIMITS[name] for name, text in memory.items())
            if agent is None or not known or (last.get("digests") == digests(memory) and not full):
                return self._tidied(key, {"at": now, "digests": digests(memory)})
            quotes, dates = self._origins(agent_id)
            described: dict[str, dict[str, Any]] = {}
            for name, found in known.items():
                described[name] = {"characters": len(memory[name]), "facts": [
                    {"number": number, "text": line, **({"said": dates[line]} if line in dates else {})}
                    for number, line in found.items()]}
                needed = sum(len(change.after) + 1 for change in waiting if change.file == name)
                aim = max(0, int(LIMITS[name] * _ROOM) - needed)
                if (needed or len(memory[name]) > LIMITS[name]) and aim < len(memory[name]):
                    described[name]["aim"] = aim
            data = {"today": self._day(now), "memory": described}
            turn = await self._ask(prompts.TIDY, data, agent, light="after" not in last)
            if self.files(agent_id) != files:
                return  # its rights changed meanwhile
            assert turn.run.result is not None
            proposed = proposals(turn.run.result.text)
            touched = contents(files) != memory  # what came meanwhile is tidied the next night
            undone = self._store.memory_changes(agent_id, "undone")
            kept = {line for change in undone for line in change.before.splitlines()}
            for change in tidy(files, proposed, known, quotes, kept, self._date(now)):
                self._store.add_memory_change(agent_id, "done", asdict(change))
            self._tidied(key, {"at": now, "digests": {} if touched else digests(contents(files))})
            self._settle(agent_id)
        except (OSError, RuntimeError, ValueError):
            logger.warning("a memory could not be tidied", exc_info=True)
            self._tidied(key, {**last, "after": now + _RETRY_S})

    def _tidied(self, key: str, state: dict[str, Any]) -> None:
        self._store.set_setting("memory_tidied", {**self._store.setting("memory_tidied", {}), key: state})

    def _origins(self, agent_id: str | None) -> tuple[dict[str, str], dict[str, str]]:
        """The user's words that each fact comes from, and when they said them. The latest change wins."""
        changes = self._store.memory_changes(agent_id, "done")[::-1]
        return ({change.after: change.quotes for change in changes},
                {change.after: change.date for change in changes if not change.before or "\n" not in change.before})

    # ── for the app ──

    def files(self, agent_id: str | None) -> dict[str, Path]:
        """Those of the general memory, or of an agent's own: none when it has no such memory."""
        if agent_id is None:
            return self._engine.agents.general_memory()
        agent = self._store.agent(agent_id)
        return self._engine.agents.own_memory(agent) if agent else {}

    def view(self) -> dict[str, Any]:
        """The general memory, then that of each agent that has its own."""
        general, *own = self._memories()
        return {**self._view(general), "agents": [{"id": agent_id, **self._view(agent_id)} for agent_id in own]}

    def _view(self, agent_id: str | None) -> dict[str, Any]:
        """One line for each fact, with the user's words that it comes from when it was found here."""
        quotes, _ = self._origins(agent_id)
        return {"files": [{"name": name, "text": text, "facts": [
            {"text": line, "quotes": quotes.get(line, "")} for line in text.splitlines() if line.strip()]}
            for name, text in contents(self.files(agent_id)).items()],
            "changes": [change.view() for change in self._store.memory_changes(agent_id, "done")]}

    def undo(self, identifier: str) -> bool:
        """False when the entry was changed since. Raises MemoryFull."""
        change = self._store.memory_change(identifier)
        files = self.files(change.agent_id) if change else {}
        if change is None or change.file not in files or not undo(files, change):
            return False
        self._store.set_memory_change(change.id, "undone", change.position)
        return True


class _Unavailable(RuntimeError):
    """The CLI cannot answer now. That is no fault of these messages: they are read later."""
