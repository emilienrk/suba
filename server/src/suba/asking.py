"""The questions that an agent is waiting on, in the middle of its work."""

import asyncio
from typing import Any

from . import prompts
from .store import Store

WAIT_S = 600.0
KINDS = ("question", "phone")


class Asking:
    def __init__(self, store: Store) -> None:
        self._store = store
        self._waiting: dict[str, tuple[str, asyncio.Future[str]]] = {}  # block -> its conversation, and the answer

    async def ask(self, answer_id: str, conversation_id: str, kind: str, data: dict[str, Any],
                  notify: Any = lambda block_id: None) -> str:
        """Show a block and wait for its answer, in words. After ten minutes, the block stays open without us."""
        block_id = self._store.add_block(answer_id, kind, data)
        future: asyncio.Future[str] = asyncio.get_running_loop().create_future()
        self._waiting[block_id] = (conversation_id, future)
        notify(block_id)
        try:
            async with asyncio.timeout(WAIT_S):
                return await future
        except TimeoutError:
            return prompts.NO_ANSWER
        finally:
            del self._waiting[block_id]

    def answered(self, block_id: str, words: str) -> bool:
        """False when nobody waits for it any more."""
        _, future = self._waiting.get(block_id, ("", None))
        if future is None or future.done():
            return False
        future.set_result(words)
        return True

    def wrote_instead(self, conversation_id: str) -> None:
        """The user sent a message: the agent must not wait for the answer to get it."""
        for block_id, (where, future) in self._waiting.items():
            block = self._store.block(block_id)
            if where == conversation_id and not future.done() and block is not None:
                self._store.answer_block(block, block.state, open=False, told=True)
                future.set_result(prompts.ANSWERED_ELSEWHERE)
