"""One answer from an agent, whatever it takes: retries, a lost session, messages that join on the way."""

import asyncio
import contextlib
import logging
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

from . import prompts
from .backends import Backend
from .run import Access, Action, Failure, Observer, Run, execute
from .usage import Tokens

logger = logging.getLogger(__name__)

RETRY_DELAY_S = 5.0


@dataclass
class Turn:
    id: str  # of the message that it writes
    backend: Backend
    # Builds the prompt. Called again when the session was lost, to include the exchanges that it knew.
    prompt: Callable[[], str]
    folder: Path
    env: dict[str, str]
    timeout_s: float
    model: str | None = None
    effort: str | None = None
    session: str | None = None
    fork: bool = False
    observer: Observer = field(default_factory=Observer)
    access: Access = field(default_factory=Access)
    on_session: Callable[[str | None], None] = lambda session: None
    on_ready: Callable[[], None] = lambda: None  # the agent runs: messages can join from now on
    on_read: Callable[[str], None] = lambda message: None  # the agent has read what was sent with this id
    # Takes the messages that wait to join the turn, as one text ("" when there is none).
    take_messages: Callable[[], str] | None = None

    started: float = field(default_factory=time.time)
    stopped: bool = False
    notice: str = ""  # a code for the app, about how the answer was obtained
    run: Run = field(init=False)
    spent: list[dict[str, Tokens]] = field(default_factory=list)  # by model, for each run
    _earlier_actions: list[tuple[Action, bool]] = field(default_factory=list)
    _pause_wanted: bool = False
    _stop_asked: asyncio.Event = field(default_factory=asyncio.Event)

    def __post_init__(self) -> None:
        self.run = self._new_run()

    # ── what happened ──

    @property
    def ok(self) -> bool:
        return self.run.ok and not self.stopped

    @property
    def actions(self) -> list[tuple[Action, bool]]:
        return [*self._earlier_actions, *self.run.actions]

    @property
    def failure(self) -> Failure | None:
        if self.ok or self.stopped or self.run.timed_out:
            return None
        return self.backend.classify(self.run.error)

    # ── acting on it while it runs ──

    async def stop(self) -> None:
        self.stopped = True
        self._stop_asked.set()
        await self.run.stop()

    async def send(self, text: str, message: str) -> bool:
        """Give a message to an agent that takes them while it works. on_read tells when it has read it."""
        return await self.run.send(self.backend.input_line(text, message))

    def request_pause(self) -> None:
        """Pause the agent when its current action ends, to hand it the messages of take_messages."""
        self._pause_wanted = True
        self.run.pause_requested = True

    # ── running ──

    async def execute(self) -> None:
        await self._attempt(self.prompt())
        if self.failure is Failure.SATURATED and await self._compact():
            await self._attempt(self.prompt())
        if self.failure in (Failure.LOST, Failure.SATURATED) and self.session:
            self.notice = "new_session"
            self.session, self.fork = None, False
            self.on_session(None)
            await self._attempt(self.prompt())
        elif self.failure is Failure.TRANSIENT:
            with contextlib.suppress(TimeoutError):
                async with asyncio.timeout(RETRY_DELAY_S):
                    await self._stop_asked.wait()
            await self._attempt(self.prompt())
        if self.ok and self.backend.leaked_reasoning(self.run):
            await self._attempt(prompts.ANSWER_ONLY)

    def _new_run(self) -> Run:
        return Run(self.id, self.folder, self.model, self.effort, self.session, self.fork, self._session_reported,
                   self.on_ready, self.on_read, self.observer, self.access)

    def _next_run(self) -> None:
        self._earlier_actions += self.run.actions
        self.run = self._new_run()

    def _session_reported(self, session: str) -> None:
        self.session, self.fork = session, False
        self.on_session(session)

    async def _run(self, prompt: str) -> None:
        try:
            await execute(self.run, self.backend, prompt, self.env, self.started + self.timeout_s)
        finally:
            try:  # now: the next run may go on with the same session, whose counts then hold both
                self.spent.append(await self.backend.spent(self.run))
            except Exception:  # a count is never worth an answer
                logger.exception("what a run of %s consumed is not counted", self.backend.name)

    async def _attempt(self, prompt: str) -> None:
        """One run of the CLI, plus one more each time it is paused for new messages."""
        self.observer.restarted()
        while not self.stopped:
            self._next_run()
            self.run.pause_requested = self._pause_wanted
            await self._run(prompt)
            if not self.run.paused or self.take_messages is None:
                return
            self._pause_wanted = False
            self.observer.paused()
            message = self.take_messages()
            prompt = prompts.JOINED.format(message=message) if message else prompts.CARRY_ON

    async def _compact(self) -> bool:
        """Have the CLI summarize its session in place. True when it did."""
        if not self.session or "compact" not in self.backend.forwarded or self.stopped:
            return False
        self._next_run()
        await self._run("/compact")
        return self.run.compacted and not self.stopped
