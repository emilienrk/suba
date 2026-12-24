"""Reads quiet conversations again to keep the few lasting facts that the user said about themselves."""

import asyncio
import json
import logging
import secrets
import time
from dataclasses import asdict
from datetime import datetime
from pathlib import Path
from typing import Any

from . import prompts
from .config import Config
from .engine import Engine
from .memory import Change, apply, contents, proposals, undo
from .store import Agent, Store

logger = logging.getLogger(__name__)

QUIET_S = 45 * 60
_CHECK_S = 60.0
_INPUT_CHARS = 12_000
_LEAST_MESSAGES, _LEAST_CHARS = 8, 3000
_RETRY_S = 6 * 3600
_MAX_FAILURES = 3
_KEPT_CHANGES = 300  # their quotes explain the facts of the memory


class MemoryReview:
    def __init__(self, config: Config, store: Store, engine: Engine) -> None:
        self._config = config
        self._store = store
        self._engine = engine

    async def loop(self) -> None:
        while True:
            await self.run()
            await asyncio.sleep(_CHECK_S)

    async def run(self) -> None:
        now = time.time()
        today = datetime.fromtimestamp(now, self._config.tz).date().isoformat()
        for conversation_id, progress in self._store.quiet_conversations(now - QUIET_S):
            if progress.get("on") == today or now < progress.get("after", 0) or self._store.busy(conversation_id):
                continue
            messages = self._store.typed(conversation_id, progress.get("through", 0))
            if len(messages) >= _LEAST_MESSAGES and sum(map(len, messages.values())) >= _LEAST_CHARS:
                await self._review(conversation_id, progress, messages, today)

    async def _review(self, conversation_id: str, progress: dict[str, Any], messages: dict[int, str],
                      today: str) -> None:
        batch: dict[str, str] = {}
        for position, text in messages.items():
            if batch and sum(map(len, batch.values())) + len(text) > _INPUT_CHARS:
                break
            batch[str(position)] = text
        agent = self._agent_of(conversation_id)
        if agent is None:
            return
        agents = self._engine.agents
        files = agents.writable(agent)
        changes: list[Change] = []
        try:
            memory = contents(files)
            known = contents({name: path for name, path in agents.readable(agent).items() if name not in files})
            data = json.dumps({"memory": memory, **({"known": known} if known else {}), "messages": batch},
                              ensure_ascii=False)
            turn = await self._engine.ask(prompts.REVIEW + data, agent)
            if turn.run.result is None or not turn.ok:
                raise RuntimeError(turn.run.error)
            now = self._agent_of(conversation_id)
            if now is None or now.id != agent.id or agents.writable(now) != files:
                return  # its rights changed meanwhile: it is read again with the new ones
            date = datetime.now(self._config.tz).strftime("%Y-%m-%d %H:%M %Z")
            changes = apply(files, proposals(turn.run.result.text), batch, date, memory)
        except (OSError, RuntimeError, ValueError):
            logger.warning("the memory review of a conversation failed", exc_info=True)
            failures = progress.get("failures", 0) + 1
            if failures < _MAX_FAILURES:
                again = {"failures": failures, "after": time.time() + _RETRY_S}
                self._store.set_review(conversation_id, {**progress, **again})
                return  # after that, these messages are given up
        self._store.set_review(conversation_id, {"through": max(map(int, batch)), "on": today})
        if changes:
            owner = None if agent.writes_memory else agent.id
            made = [{"id": secrets.token_hex(4), "agent": owner, **asdict(change)} for change in changes]
            self._store.set_setting("memory_changes", [*made, *self.changes()][:_KEPT_CHANGES])

    def _agent_of(self, conversation_id: str) -> Agent | None:
        conversation = self._store.conversation(conversation_id)
        return self._store.agent(conversation.agent_id) if conversation else None

    def changes(self) -> list[dict[str, Any]]:
        """The latest first. `agent`: whose own memory it is, None or absent for the general one."""
        found: list[dict[str, Any]] = self._store.setting("memory_changes", [])
        return found

    def files(self, agent_id: str | None) -> dict[str, Path]:
        """Those of the general memory, or of an agent's own: none when it has no such memory."""
        if agent_id is None:
            return self._engine.agents.general_memory()
        agent = self._store.agent(agent_id)
        return self._engine.agents.own_memory(agent) if agent else {}

    def view(self) -> dict[str, Any]:
        """The general memory, then that of each agent that has its own."""
        return {**self._view(None), "agents": [
            {"id": agent.id, **self._view(agent.id)} for agent in self._store.agents() if agent.has_own_memory]}

    def _view(self, agent_id: str | None) -> dict[str, Any]:
        """One line for each fact, with the user's words that it comes from when it was found here."""
        changes = [change for change in self.changes() if change.get("agent") == agent_id]
        quotes = {change["after"]: change["quotes"] for change in reversed(changes)}
        return {"files": [{"name": name, "text": text, "facts": [
            {"text": line, "quotes": quotes.get(line, "")} for line in text.splitlines() if line.strip()]}
            for name, text in contents(self.files(agent_id)).items()], "changes": changes[:10]}

    def undo(self, identifier: str) -> bool:
        """False when the entry was changed since."""
        known = next((change for change in self.changes() if change["id"] == identifier), None)
        if known is None:
            return False
        files = self.files(known.get("agent"))
        change = Change(**{name: value for name, value in known.items() if name not in ("id", "agent")})
        if not files or not undo(files, change):
            return False
        self._store.set_setting("memory_changes", [one for one in self.changes() if one["id"] != identifier])
        return True
