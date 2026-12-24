"""When the tasks run: missed runs are caught up once, and an interrupted one never starts again by itself."""

import asyncio
import logging
import secrets
import time
from collections.abc import Awaitable, Callable
from typing import Any
from zoneinfo import ZoneInfo

from .cron import next_time
from .store import RUNS, Store, Task

logger = logging.getLogger(__name__)

_MAX_SLEEP_S = 30.0  # the clock may jump (suspend, NTP)


def _check_runs(runs: str) -> None:
    if runs not in RUNS:
        raise ValueError(f"runs: expected one of {', '.join(RUNS)}")


class Scheduler:
    def __init__(self, store: Store, tz: ZoneInfo, run: Callable[[Task], Awaitable[None]],
                 interrupted: Callable[[Task], None]) -> None:
        self._store = store
        self._tz = tz
        self._run = run
        self._interrupted = interrupted
        self._running: dict[str, asyncio.Task[None]] = {}
        self._changed = asyncio.Event()

    def get(self, identifier: str) -> Task:
        """Raises ValueError."""
        task = self._store.task(identifier)
        if task is None:
            raise ValueError(f"there is no task {identifier!r}")
        return task

    def add(self, name: str, schedule: str, *, prompt: str = "", command: str = "", agent_id: str | None = None,
            conversation_id: str | None = None, ring: bool | None = None,
            runs: str = "apart") -> Task:
        """Raises ValueError when something is missing or the schedule is wrong."""
        prompt, command = prompt.strip(), command.strip()
        if not name.strip() or bool(prompt) == bool(command):
            raise ValueError("a task needs a name, and either a prompt or a command")
        _check_runs(runs)
        identifier = secrets.token_hex(4)
        self._store.add_task(identifier, name.strip(), schedule.strip(), next_time(schedule, self._tz, time.time()),
                             prompt=prompt, command=command, agent_id=agent_id, conversation_id=conversation_id,
                             ring=ring, runs=runs)
        self._changed.set()
        return self.get(identifier)

    def update(self, task: Task, values: dict[str, Any]) -> Task:
        """Change what is given: name, schedule, prompt or command, ring, runs, agent_id. Raises ValueError."""
        if task.builtin:
            raise ValueError(f"{task.name} is built in: change it in config.yaml")
        if not values or (values.get("prompt") and values.get("command")):
            raise ValueError("give what changes, and either a prompt or a command")
        _check_runs(values.get("runs", task.runs))
        values = {key: value.strip() if isinstance(value, str) else value for key, value in values.items()}
        if values.get("prompt"):
            values["command"] = ""  # one replaces the other
        elif values.get("command"):
            values["prompt"] = ""
        if "schedule" in values:
            next_run = next_time(values["schedule"], self._tz, time.time())
            values["next_run"] = None if task.next_run is None else next_run
        return self._write(task, values)

    def _write(self, task: Task, values: dict[str, Any]) -> Task:
        self._store.update_task(task.id, values)
        self._changed.set()
        return self.get(task.id)

    def set_builtin(self, identifier: str, name: str, schedule: str, enabled: bool) -> None:
        """Create, update or remove a built-in task to match the configuration."""
        known = self._store.task(identifier)
        if known is not None and (not enabled or known.schedule != schedule):
            self._store.delete_task(identifier)
            known = None
        if known is None and enabled:
            self._store.add_task(identifier, name, schedule, next_time(schedule, self._tz, time.time()), builtin=True)

    def pause(self, task: Task) -> Task:
        return self._write(task, {"next_run": None})

    def resume(self, task: Task) -> Task:
        return self._write(task, {"next_run": next_time(task.schedule, self._tz, time.time())})

    def delete(self, task: Task) -> None:
        if task.builtin:
            raise ValueError(f"{task.name} is built in: pause it, or disable it in config.yaml")
        self._store.delete_task(task.id)
        self._changed.set()

    def start(self, task: Task) -> bool:
        """Run a task now. False when it is already running."""
        if task.id in self._running:
            return False
        self._running[task.id] = asyncio.create_task(self._run_logged(task))
        return True

    async def loop(self) -> None:
        for task in self._store.tasks():
            if task.last.get("result") == "running":
                self._write(task, {"last": {**task.last, "result": "interrupted"}, **self._advanced(task)})
                self._interrupted(task)
        try:
            while True:
                now = time.time()
                tasks = [task for task in self._store.tasks() if task.next_run is not None]
                for task in tasks:
                    if (task.next_run or 0) <= now:
                        self.start(task)
                upcoming = min((task.next_run or 0 for task in tasks if task.id not in self._running),
                               default=now + _MAX_SLEEP_S)
                self._changed.clear()
                try:
                    async with asyncio.timeout(min(_MAX_SLEEP_S, max(0.05, upcoming - time.time()))):
                        await self._changed.wait()
                except TimeoutError:
                    continue
        finally:
            running = list(self._running.values())
            for work in running:
                work.cancel()
            await asyncio.gather(*running, return_exceptions=True)

    async def _run_logged(self, task: Task) -> None:
        try:
            await self._run(task)
        except Exception:
            logger.exception("task %s failed", task.id)
        finally:
            del self._running[task.id]
        present = self._store.task(task.id)
        if present is None:
            return
        if present.once and (present.next_run is None or present.next_run <= time.time()):
            self._store.delete_task(task.id)
        elif advanced := self._advanced(present):
            self._store.update_task(task.id, advanced)
        self._changed.set()

    def _advanced(self, task: Task) -> dict[str, float | None]:
        if task.next_run is None or task.next_run > time.time():
            return {}
        return {"next_run": None if task.once else next_time(task.schedule, self._tz, time.time())}
