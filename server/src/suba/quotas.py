"""How much of each subscription is used. The CLIs take seconds to say it, so the last answer is always kept."""

import asyncio
import logging
import time
from typing import Any

from .backends import Backend
from .engine import Engine
from .store import Store
from .usage import seconds

logger = logging.getLogger(__name__)

_FRESH_S = 60.0


class Quotas:
    def __init__(self, store: Store, engine: Engine) -> None:
        self._store = store
        self._engine = engine
        self._asked: float | None = None  # when the last answer came
        self._refreshing = False

    def view(self) -> dict[str, Any]:
        """The last statement, while a new one is asked for if it is more than a minute old."""
        if not self._refreshing and (self._asked is None or time.monotonic() - self._asked > _FRESH_S):
            self._refreshing = True
            self._engine.spawn(self._ask_all())
        known = self._store.setting("quotas", {})
        return {"refreshing": self._refreshing, "backends": [
            {"name": name, "label": self._engine.backends[name].label, **known.get(name, {"at": None, "windows": []})}
            for name in self._engine.installed]}

    def forget(self, name: str) -> None:
        """Another account may be signed in now: what was known is not about it."""
        self._engine.signed_in[name] = time.time()
        self._store.set_setting(f"quota_reported:{name}", None)
        self._store.set_setting("quotas", {
            other: one for other, one in self._store.setting("quotas", {}).items() if other != name})
        self._asked = None

    async def _ask_all(self) -> None:
        began, signed_in = time.time(), self._engine.signed_in
        try:
            names = self._engine.installed
            found = await asyncio.gather(*(self._ask(self._engine.backends[name]) for name in names))
            known = self._store.setting("quotas", {})
            fresh = {name: one for name, one in zip(names, found, strict=True)
                     if one and signed_in.get(name, 0) < began}
            self._store.set_setting("quotas", {**known, **fresh})
        finally:
            again = any(at >= began for at in signed_in.values())
            self._asked, self._refreshing = None if again else time.monotonic(), False

    async def _ask(self, backend: Backend) -> dict[str, Any] | None:
        # Claude only tells it during its turns.
        reported = self._store.setting(f"quota_reported:{backend.name}")
        try:
            windows = await backend.usage(reported)
        except Exception:  # one CLI must not lose the answers of the others
            logger.warning("the quota of %s cannot be read", backend.name, exc_info=True)
            return None
        now = reported["observed_at"] if reported else time.time()
        at = min((window.at for window in windows if window.at), default=now)  # none of them is older than it says
        return {"at": at, "windows": [
            {"label": window.label, "used": round(window.used, 1), "resets_at": seconds(window.reset)}
            for window in windows if 0 <= window.used <= 100]}
