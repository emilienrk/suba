"""Reads quiet conversations again to keep the few lasting facts that the user said about themselves."""

import asyncio
import json
import logging
import secrets
import time
from dataclasses import asdict
from datetime import datetime
from typing import Any

from . import prompts
from .config import Config
from .engine import Engine
from .memory import Change, apply, contents, proposals, undo
from .paths import Paths
from .store import Store

logger = logging.getLogger(__name__)

QUIET_S = 45 * 60
_CHECK_S = 60.0
_INPUT_CHARS = 12_000
_LEAST_MESSAGES, _LEAST_CHARS = 8, 3000
_RETRY_S = 6 * 3600
_MAX_FAILURES = 3
_KEPT_CHANGES = 300  # their quotes explain the facts of the memory


class MemoryReview:
    def __init__(self, config: Config, paths: Paths, store: Store, engine: Engine) -> None:
        self._config = config
        self._workspace = paths.workspace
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
        conversation = self._store.conversation(conversation_id)
        agent = self._store.agent(conversation.agent_id) if conversation else None
        if agent is None:
            return
        changes: list[Change] = []
        try:
            memory = contents(self._workspace)
            data = json.dumps({"memory": memory, "messages": batch}, ensure_ascii=False)
            turn = await self._engine.ask(prompts.REVIEW + data, agent)
            if turn.run.result is None or not turn.ok:
                raise RuntimeError(turn.run.error)
            date = datetime.now(self._config.tz).strftime("%Y-%m-%d %H:%M %Z")
            changes = apply(self._workspace, proposals(turn.run.result.text), batch, date, memory)
        except (OSError, RuntimeError, ValueError):
            logger.warning("the memory review of a conversation failed", exc_info=True)
            failures = progress.get("failures", 0) + 1
            if failures < _MAX_FAILURES:
                again = {"failures": failures, "after": time.time() + _RETRY_S}
                self._store.set_review(conversation_id, {**progress, **again})
                return  # after that, these messages are given up
        self._store.set_review(conversation_id, {"through": max(map(int, batch)), "on": today})
        if changes:
            made = [{"id": secrets.token_hex(4), **asdict(change)} for change in changes]
            self._store.set_setting("memory_changes", [*made, *self.changes()][:_KEPT_CHANGES])

    def changes(self) -> list[dict[str, Any]]:
        """The latest first."""
        found: list[dict[str, Any]] = self._store.setting("memory_changes", [])
        return found

    def view(self) -> dict[str, Any]:
        """One line for each fact, with the user's words that it comes from when it was found here."""
        changes = self.changes()
        quotes = {change["after"]: change["quotes"] for change in reversed(changes)}
        return {"files": [{"name": name, "text": text, "facts": [
            {"text": line, "quotes": quotes.get(line, "")} for line in text.splitlines() if line.strip()]}
            for name, text in contents(self._workspace).items()], "changes": changes[:10]}

    def undo(self, identifier: str) -> bool:
        """False when the entry was changed since."""
        known = next((change for change in self.changes() if change["id"] == identifier), None)
        if known is None:
            return False
        change = Change(**{name: value for name, value in known.items() if name != "id"})
        if not undo(self._workspace, change):
            return False
        self._store.set_setting("memory_changes", [one for one in self.changes() if one["id"] != identifier])
        return True
