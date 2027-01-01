"""Runs again by itself what an exhausted quota stopped, once the subscription has room again."""

import asyncio
import logging
import time

from .engine import Engine
from .service import Refused, Service
from .store import Store
from .turn import Turn
from .usage import seconds

logger = logging.getLogger(__name__)

_CHECK_S = 20.0
_MARGIN_S = 60.0  # after the time that the CLI gives
_LEAST_S = 300.0  # when that time is wrong, and already past
_LIMIT_S = 86400.0  # after the message: later than that, the user may not want it any more
_FULL = 99.0  # percent


class Comeback:
    def __init__(self, store: Store, engine: Engine, service: Service) -> None:
        self._store = store
        self._engine = engine
        self._service = service

    def quota_ran_out(self, answer_id: str, turn: Turn) -> None:
        self._engine.spawn(self._plan(answer_id, turn))  # asking the CLI takes seconds: the failure shows at once

    async def _plan(self, answer_id: str, turn: Turn) -> None:
        back = await _returns_at(turn)
        answer = self._store.message(answer_id)
        if back is None or answer is None or answer.failure != "quota":  # the user may already have run it again
            return
        at = max(back + _MARGIN_S, time.time() + _LEAST_S)
        if at <= answer.created_at + _LIMIT_S:
            self._store.plan_retry(answer_id, at)

    async def loop(self) -> None:
        while True:
            # In a conversation, one after the other: the next one waits until it is idle.
            for answer in self._store.due_retries(time.time()):
                if not self._store.busy(answer.conversation_id):
                    try:
                        self._service.retry(answer.id)
                    except Refused:
                        logger.warning("a turn could not run again", exc_info=True)
                        self._store.cancel_retries(answer.conversation_id)
            await asyncio.sleep(_CHECK_S)


async def _returns_at(turn: Turn) -> float | None:
    """When the subscription has room again, or None when the CLI does not say."""
    reported = turn.run.usage if isinstance(turn.run.usage, dict) else None
    if reported and reported.get("status") == "rejected" and (at := seconds(reported.get("resetsAt"))):
        return at
    try:
        async with asyncio.timeout(20):
            windows = await turn.backend.usage(reported)
    except (OSError, TimeoutError, ValueError, TypeError, AttributeError, KeyError):
        logger.warning("%s does not say when its quota returns", turn.backend.name, exc_info=True)
        return None
    model = turn.run.context.model or turn.model or ""
    full = [seconds(window.reset) for window in windows if window.used >= _FULL and turn.backend.limits(window, model)]
    return max((at for at in full if at is not None), default=None) if None not in full else None
