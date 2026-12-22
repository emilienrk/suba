"""Erases from the CLIs' own files the sessions that are of no more use here."""

import asyncio
import logging
from pathlib import Path

from .backends import Backend
from .store import Store

logger = logging.getLogger(__name__)

_RETRY_S = 3600.0


class Eraser:
    def __init__(self, store: Store, backends: dict[str, Backend]) -> None:
        self._store = store
        self._backends = backends
        self._wake = asyncio.Event()
        self.held: set[str] = set()  # sessions still being copied, or at work

    def wake(self) -> None:
        self._wake.set()

    async def loop(self) -> None:
        while True:
            self._wake.clear()
            await self.run()
            try:
                async with asyncio.timeout(_RETRY_S):  # a CLI may be missing, or its file in use
                    await self._wake.wait()
            except TimeoutError:
                continue

    async def run(self) -> None:
        for backend, cli_id, folder in self._store.expired():
            if cli_id in self.held:
                continue
            try:
                erased = await self._backends[backend].forget(cli_id, Path(folder))
            except OSError:
                logger.exception("a session of %s was not erased", backend)
                continue
            if erased:
                self._store.erased(backend, cli_id)
            else:
                logger.warning("a session of %s was not erased: the next try is in an hour", backend)
