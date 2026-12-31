"""The questions that an agent is waiting on, in the middle of its work, and what is only done once the user agrees."""

import asyncio
from collections.abc import Callable, Coroutine
from dataclasses import dataclass
from typing import Any

from . import prompts
from .store import Block, Store

WAIT_S = 600.0
KINDS = ("question", "phone", "approval")

Work = Callable[[], Coroutine[Any, Any, str]]


class Changed(ValueError):
    """What the user was shown is not true any more."""


@dataclass
class _Waiting:
    conversation_id: str
    answer: asyncio.Future[str]  # in words
    work: Work | None = None  # what the user's approval starts
    started: asyncio.Task[str] | None = None


class Asking:
    def __init__(self, store: Store) -> None:
        self._store = store
        self._waiting: dict[str, _Waiting] = {}  # by block
        self._works: set[asyncio.Task[str]] = set()

    async def ask(self, answer_id: str, conversation_id: str, kind: str, data: dict[str, Any],
                  notify: Any = lambda block_id: None) -> str:
        """Show a block and wait for its answer, in words. After ten minutes, the block stays open without us."""
        block_id = self._store.add_block(answer_id, kind, data)
        future: asyncio.Future[str] = asyncio.get_running_loop().create_future()
        self._waiting[block_id] = _Waiting(conversation_id, future)
        notify(block_id)
        try:
            async with asyncio.timeout(WAIT_S):
                return await future
        except TimeoutError:
            return prompts.NO_ANSWER
        finally:
            self._forget(block_id)

    def answered(self, block_id: str, words: str) -> bool:
        """False when nobody waits for it any more."""
        waiting = self._waiting.get(block_id)
        if waiting is None or waiting.answer.done():
            return False
        waiting.answer.set_result(words)
        return True

    def asks(self, conversation_id: str) -> bool:
        """The agent does nothing until the user answers, or writes."""
        return any(waiting.conversation_id == conversation_id and not waiting.answer.done()
                   for waiting in self._waiting.values())

    def wrote_instead(self, conversation_id: str) -> None:
        """The user sent a message: the agent must not wait for the answer to get it."""
        for block_id, waiting in self._waiting.items():
            block = self._store.block(block_id)
            if waiting.conversation_id == conversation_id and not waiting.answer.done() and block is not None:
                self._store.answer_block(block, block.state, open=False, told=True)
                waiting.answer.set_result(prompts.WROTE_INSTEAD if waiting.work else prompts.ANSWERED_ELSEWHERE)

    def _forget(self, block_id: str) -> None:
        """Nobody waits for it any more. An approval that did not come is then a no."""
        waiting = self._waiting.pop(block_id, None)
        if waiting and waiting.work and (block := self._store.block(block_id)) and block.open:
            self._store.answer_block(block, block.state, open=False, told=True)

    def close(self) -> None:
        """The server stops, while its database is still there."""
        for block_id in list(self._waiting):
            self._forget(block_id)

    # ── approvals ──

    async def approve(self, answer_id: str, conversation_id: str, data: dict[str, Any], work: Work,
                      notify: Any = lambda block_id: None) -> str:
        """Show what `work` would do, and do it once, if the user presses the button that says so while the agent waits.
        Anything else is a no, for good: the block is then closed. Returns what became of it, in words."""
        block_id = self._store.add_block(answer_id, "approval", data)
        future: asyncio.Future[str] = asyncio.get_running_loop().create_future()
        waiting = self._waiting[block_id] = _Waiting(conversation_id, future, work)
        notify(block_id)
        try:
            await asyncio.wait({future}, timeout=WAIT_S)
        finally:  # nothing can be decided between the end of the wait and this
            self._forget(block_id)
        if waiting.started is not None:
            return await asyncio.shield(waiting.started)
        return future.result() if future.done() else prompts.NOT_APPROVED

    def decided(self, block: Block, *, approved: bool) -> bool:
        """The user pressed a button of an approval. False when nobody waits for it: nothing is done then."""
        waiting = self._waiting.get(block.id)
        if waiting is None or waiting.work is None or waiting.answer.done():
            return False
        if approved:  # by the server itself: the agent may be stopped meanwhile
            waiting.started = asyncio.create_task(self._carry_out(block, waiting.work))
            self._works.add(waiting.started)
            waiting.started.add_done_callback(self._works.discard)
        waiting.answer.set_result(prompts.REFUSED)
        return True

    async def _carry_out(self, block: Block, work: Work) -> str:
        """The block then says how it went."""
        state: dict[str, Any] = {"approved": True, "problem": "failed"}
        try:
            words = await work()
            state = {"approved": True, "done": True}
        except Changed as error:
            state["problem"] = "changed"
            words = prompts.CHANGED_MEANWHILE.format(problem=error)
        except ValueError as error:
            words = prompts.APPROVED_IN_VAIN.format(problem=error)
        finally:
            if present := self._store.block(block.id):  # its own conversation may be gone
                self._store.answer_block(present, state, open=False, told=True)
        return words
