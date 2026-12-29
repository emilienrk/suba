"""Updates of the CLIs, each checked with one real message, and of suba itself."""

import asyncio
import os
import shutil
import sys
import time
import tomllib
from pathlib import Path
from typing import Any

from . import prompts
from .backends import Backend
from .engine import Engine
from .process import capture

SERVICE = "suba.service"
_UPDATE_TIMEOUT_S = 900
_CLI_TIMEOUT_S = 300  # a CLI may wait for an answer that nobody can give
_IDLE_CHECK_S = 5.0
_LAST = "last_update"
_SERVER = Path(__file__).resolve().parents[2]
_REPOSITORY = _SERVER.parent  # the app is in there too
# The new version loads, and accepts the configuration.
_CHECK = "from suba import cli, config, paths; config.load(paths.Paths.default())"


class Updates:
    def __init__(self, engine: Engine) -> None:
        self._engine = engine
        # The last ones are kept: suba may start again right after them.
        last = engine.store.setting(_LAST, {})
        self._results: list[dict[str, Any]] = last.get("results", [])
        self._at: float | None = last.get("at")
        self._steps: list[str] = []
        self._step = ""
        self.running = False

    def view(self) -> dict[str, Any]:
        """`problem`: outdated, failed, silent (it does not answer) or broken (its answer is wrong).

        `step` is one of `steps`, the names of what is updated, then `waiting` for the agents and `restarting`. Empty
        when there is nothing under way."""
        return {"running": self.running, "results": self._results, "steps": self._steps, "step": self._step,
                "at": self._at}

    def _keep(self) -> None:
        self._at = time.time()
        self._engine.store.set_setting(_LAST, {"results": self._results, "at": self._at})

    def start(self) -> bool:
        if self.running or self._step:
            return False
        self.running = True
        self._engine.spawn(self._everything())
        return True

    async def nightly(self) -> str:
        """The CLIs only. What failed, in words, or ""."""
        if self.running or self._step:
            return ""
        self._steps = list(self._engine.installed)
        try:
            await self._update_clis()
        finally:
            self._step = ""
        self._keep()
        failed = [one for one in self._results if one["problem"] not in ("", "outdated")]
        return "\n".join(f"{one['name']} {one['before']} → {one['after']}: {one['problem']}. {one['detail']}"
                         for one in failed)

    async def _everything(self) -> None:
        """The CLIs, then suba, which starts again when its own code changed."""
        try:
            self._steps = [*self._engine.installed, "suba"]
            await self._update_clis()
            self._step = "suba"
            changed = await self._update_suba()
            self._keep()
        finally:
            self.running, self._step = False, ""
        if changed and "INVOCATION_ID" in os.environ:  # set by systemd
            self._step = "waiting"
            while not self._engine.idle:
                await asyncio.sleep(_IDLE_CHECK_S)
            self._step = "restarting"
            code, _ = await capture(["systemctl", "--user", "--no-block", "restart", SERVICE])
            if code != 0:
                self._step = ""

    async def _update_clis(self) -> None:
        self._results = []
        for name in self._engine.installed:
            self._step = name
            self._results.append(await self._update(self._engine.backends[name]))

    async def _update(self, backend: Backend) -> dict[str, Any]:
        before = await backend.version()
        result = {"name": backend.name, "before": before, "after": before, "problem": "", "detail": ""}
        if problem := await backend.version_problem():
            return {**result, "problem": "outdated", "detail": problem}
        async with self._engine.updating(backend.name):  # never replace a CLI that is working
            code, output = await backend.query(*backend.update_command, timeout=_CLI_TIMEOUT_S)
        result["after"] = await backend.version()
        if code != 0:
            return {**result, "problem": "failed", "detail": output[-300:]}
        agent = self._engine.store.default_agent()
        if result["after"] == before or agent is None:
            return result
        try:
            async with asyncio.timeout(_CLI_TIMEOUT_S):
                turn = await self._engine.ask(prompts.SMOKE_TEST, agent, backend.name)
        except TimeoutError:
            return {**result, "problem": "silent"}
        text = turn.run.result.text if turn.run.result and turn.ok else ""
        if "OK" not in text.upper():
            return {**result, "problem": "broken", "detail": (text or turn.run.error)[-300:]}
        if turn.run.unreadable:
            events = ", ".join(sorted(turn.run.unreadable))
            return {**result, "problem": "broken", "detail": f"It sent events that suba cannot read: {events}"}
        if not turn.actions:
            return {**result, "problem": "broken", "detail": "No tool call was seen in what it sent"}
        return result

    async def _update_suba(self) -> bool:
        """Whether it has to start again. Goes back when the new version does not start."""
        git = ["git", "-C", str(_REPOSITORY)]
        # --inexact keeps the optional extras.
        sync = [shutil.which("uv") or "uv", "sync", "--managed-python", "--inexact", "--no-dev", "--project",
                str(_SERVER)]
        version = _version()
        _, before = await capture([*git, "rev-parse", "HEAD"])
        code, output = await capture([*git, "pull", "--ff-only"], timeout=_UPDATE_TIMEOUT_S)
        _, after = await capture([*git, "rev-parse", "HEAD"])
        result = {"name": "suba", "before": before[:8], "after": after[:8], "problem": "", "detail": ""}
        self._results.append(result)
        if code != 0:
            result |= {"problem": "failed", "detail": output[-300:]}
            return False
        if version != (new := _version()):  # says more than a commit
            result |= {"before": version, "after": new}
        same, _ = await capture([*git, "diff", "--quiet", before, after, "--", str(_SERVER)])
        if before == after or same == 0:
            return False
        for step in (sync, [sys.executable, "-c", _CHECK]):
            code, output = await capture(step, timeout=_UPDATE_TIMEOUT_S)
            if code != 0:
                await capture([*git, "reset", "--keep", before])
                await capture(sync, timeout=_UPDATE_TIMEOUT_S)
                result |= {"after": result["before"], "problem": "failed", "detail": output[-300:]}
                return False
        return True


def _version() -> str:
    """That of the code on the disk, which may be newer than the one that runs."""
    return str(tomllib.loads((_SERVER / "pyproject.toml").read_text())["project"]["version"])
