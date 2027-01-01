"""One execution of a CLI: start it, read its JSON events, pause or stop it, and keep what it said and did."""

import asyncio
import contextlib
import logging
import math
import os
import re
import signal
import time
import traceback
from collections.abc import Callable
from dataclasses import dataclass, field
from enum import Enum, auto
from pathlib import Path
from typing import TYPE_CHECKING, Any

from .process import signal_group, stop_group, wait_exit
from .usage import Context, Spent
from .wire import loads

if TYPE_CHECKING:
    from .backends.base import Backend

logger = logging.getLogger(__name__)

# Quiet time after the result before the turn is over: a child left behind may hold stdout open for hours.
GRACE_S = 3.0
# How long an answer waits for the commands that the agent left running: it may tell of their end, but one may be a
# server that never ends. As long as the longest command that Claude can wait for itself.
COMMANDS_S = 600.0
# Set for the turns where the sub-agents of the CLI are closed: its own hooks read it, see `agents`.
NO_OWN_AGENTS = "SUBA_NO_OWN_AGENTS"
_MAX_LINE = 64 * 1024 * 1024  # an event can carry a whole file
_NOISE_LINES = 40
_SHAPE = (AttributeError, LookupError, TypeError, ValueError)  # what reading an event of another shape raises
_KIND = re.compile(r"[\w./-]{1,60}")
_UNREADABLE = "suba could not read some of what it sent: its format may have changed"


class Failure(Enum):
    QUOTA = auto()      # the subscription's limit is reached
    LOST = auto()       # the session does not exist any more, or cannot take more
    SATURATED = auto()  # the session is too heavy, compacting it may help
    TRANSIENT = auto()  # worth one retry
    LOGIN = auto()
    OTHER = auto()


@dataclass(frozen=True)
class Access:
    """What the agent may use. Each CLI has its own way to withhold the rest."""
    terminal: bool = True  # commands, and every file of the account
    web: bool = True
    read_only: bool = False  # for an incognito conversation: any file, but no command and no change
    readable: tuple[str, ...] = ()  # the files that it may read without the terminal
    images: tuple[str, ...] = ()  # those of them that are images
    private: tuple[str, ...] = ()
    own_agents: bool = True  # the sub-agents of the CLI itself, which the user can neither open nor write to

    @property
    def full(self) -> bool:
        return self.terminal and not self.read_only


@dataclass(frozen=True)
class Action:
    """One tool call of an agent."""
    kind: str  # shell, read, edit, web, agent, skill or tool
    label: str  # one line, of any length
    detail: str = ""  # its whole argument, when it is more than the label


class Observer:
    """Told of everything that an agent says and does, as it happens. This one ignores it."""

    def text(self, step: int, added: str) -> None:
        """More text. Another step number means another message of the agent."""

    def action_started(self, call: str, action: Action) -> None: ...

    def action_ended(self, call: str, action: Action, ok: bool) -> None:
        """Some CLIs only report an action once it is over: it was then never started."""

    def answered(self, text: str, more: bool = False) -> None:
        """The whole answer. Another one replaces it, or follows it when there is `more`."""

    def paused(self) -> None:
        """The agent was paused between two actions, and goes on with new messages."""

    def restarted(self) -> None:
        """Another attempt begins: the answer that was being written is void."""


@dataclass
class Result:
    ok: bool
    text: str = ""
    error: str = ""


@dataclass
class Run:
    """What is asked of the CLI, then what it reported. Backends fill the second part from its events."""
    id: str
    folder: Path  # the agent's, where the CLI is started
    model: str | None = None
    effort: str | None = None
    session: str | None = None  # resumed, or None for a new one
    fork: bool = False
    on_session: Callable[[str], None] | None = None  # called as soon as the CLI gives its session id
    on_ready: Callable[[], None] | None = None  # called once the CLI has its prompt
    on_read: Callable[[str], None] | None = None  # called with the id of a message sent while it works, once it is read
    observer: Observer = field(default_factory=Observer)
    access: Access = field(default_factory=Access)

    prompt: str = ""
    session_id: str | None = None
    anchor: str = ""  # the CLI's id for the last thing that it said: its session can be cut there
    texts: dict[int, str] = field(default_factory=dict)  # step number -> text
    step: int = 0
    actions: list[tuple[Action, bool]] = field(default_factory=list)  # those that ended, and whether they worked
    open_tools: dict[str, Action] = field(default_factory=dict)  # by call id
    taken: list[str] = field(default_factory=list)  # the messages that the CLI puts in its next request to the model
    result: Result | None = None
    settled: bool = False  # the result is in, and nothing says that more is coming
    answered_at: float = 0.0  # when the last result came
    agents_left: bool = False  # agents work in the background: another result follows once they end
    commands_left: bool = False  # so do commands, which may never end
    usage: Any = None
    context: Context = field(default_factory=Context)
    spent: Spent = field(default_factory=Spent)
    told_before: list[Any] | None = None  # by the CLI's own file, of what its session consumed before this run
    compacted: bool = False  # the CLI summarized its session
    noise: list[str] = field(default_factory=list)
    unreadable: set[str] = field(default_factory=set)  # the types of the events that were skipped

    pause_requested: bool = False  # pause between two actions, to hand over a new message
    at_boundary: bool = False  # an action just ended, none is running
    paused: bool = False
    stopped: bool = False
    timed_out: bool = False
    started: float = field(default_factory=time.time)
    process: asyncio.subprocess.Process | None = None
    _input: asyncio.StreamWriter | None = None

    def finish(self, ok: bool, text: str = "", error: str = "", more: bool = False) -> None:
        """`more`: this text follows the one of the last result, in the same answer."""
        former = self.result.text if more and self.ok and self.result else ""
        text = text.strip()
        if ok and self.compacted and not (former or text):
            text = "Conversation compacted."
        whole = "\n\n".join(part for part in (former, text) if part)
        ok = ok and bool(whole or not self.unreadable)  # rather a failure than an answer without its text
        self.result = Result(ok, whole, error.strip())
        self.settled = True
        self.answered_at = time.time()
        if ok:
            self.observer.answered(text, more=bool(former))

    def model_answers(self) -> None:
        """A new message of the agent begins: it has read what the CLI took for it."""
        self.step += 1
        self.settled = False
        taken, self.taken = self.taken, []
        for message in taken:
            if self.on_read:
                self.on_read(message)

    def add_text(self, text: str) -> None:
        self.texts[self.step] = self.texts.get(self.step, "") + text
        self.observer.text(self.step, text)

    def tool_started(self, call: str, action: Action) -> None:
        self.open_tools[call] = action
        self.observer.action_started(call, action)

    def tool_ended(self, call: str, ok: bool, action: Action | None = None) -> None:
        """`action` is for the CLIs that do not say when it starts."""
        known = self.open_tools.pop(call, None) or action
        if known is not None:
            self.actions.append((known, ok))
            self.observer.action_ended(call, known, ok)
        self.at_boundary = not self.open_tools

    def background_wait(self) -> float:
        """How long a result that is in still waits for what the agent left at work."""
        if not self.ok:
            return 0.0
        if self.agents_left:
            return math.inf
        return max(0.0, self.answered_at + COMMANDS_S - time.time()) if self.commands_left else 0.0

    @property
    def ok(self) -> bool:
        return self.result is not None and self.result.ok and not self.timed_out

    @property
    def error(self) -> str:
        unreadable = [_UNREADABLE] if self.unreadable else []
        if self.result is not None:
            return self.result.error or "".join(unreadable)
        return "\n".join([*unreadable, *self.noise]) or "it exited without an answer"

    @property
    def takes_input(self) -> bool:
        return self._input is not None and not self.stopped

    async def send(self, line: str) -> bool:
        """Give a live CLI another message. False when it does not take input any more."""
        if self._input is None or self.stopped:
            return False
        try:
            self._input.write(line.encode())
            await self._input.drain()
        except (BrokenPipeError, ConnectionResetError):
            return False
        return True

    async def stop(self) -> None:
        self.stopped = True
        if self.process is not None:
            await stop_group(self.process)

    def close_input(self) -> None:
        if self._input is not None:
            self._input.close()
            self._input = None


async def execute(run: Run, backend: Backend, prompt: str, env: dict[str, str], deadline: float) -> None:
    """Run the CLI until its result, a pause, a stop or the deadline (epoch seconds)."""
    if run.stopped:
        return
    run.prompt = prompt
    binary = backend.find_binary()
    if binary is None:
        run.finish(False, error=f"{backend.name} is not installed, not on the service's PATH, or disabled")
        return
    arguments, stdin = await backend.command(run, prompt)
    process = run.process = await asyncio.create_subprocess_exec(
        binary, *arguments, cwd=run.folder, env=backend.environment({**env, "AGENT_TURN_ID": run.id}, run.access),
        stdin=asyncio.subprocess.DEVNULL if stdin is None else asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT, limit=_MAX_LINE, start_new_session=True)
    try:
        if run.stopped:  # while the process was starting
            signal_group(process, signal.SIGTERM)
        if stdin is not None:
            run._input = process.stdin
            await run.send(stdin)  # a process that died early says why in its output
            if not backend.live_input:
                run.close_input()
        if run.on_ready:
            run.on_ready()
        await _read_events(run, backend, process, deadline)
        run.close_input()
        await _end(run, process)
    except BaseException:
        signal_group(process, signal.SIGKILL)  # the agent must not outlive its turn
        raise
    finally:
        run.close_input()
        # asyncio has no public way to close a pipe that a child left behind still holds.
        process._transport.close()  # type: ignore[attr-defined]


async def _read_events(run: Run, backend: Backend, process: asyncio.subprocess.Process, deadline: float) -> None:
    assert process.stdout is not None
    while True:
        remaining = max(0.0, deadline - time.time())
        patience = min(max(GRACE_S, run.background_wait()), remaining) if run.settled else remaining
        try:
            async with asyncio.timeout(patience):
                raw = await process.stdout.readline()
        except TimeoutError:
            run.timed_out = not run.settled or math.isinf(run.background_wait())
            return
        except ValueError:  # a line over _MAX_LINE
            logger.warning("%s: an event was too long and was skipped", backend.name)
            continue
        if not raw:
            return
        _handle_line(run, backend, raw.decode(errors="replace").strip())
        if run.settled and not run.background_wait():
            run.close_input()  # a live CLI exits once its input ends
        if run.at_boundary:
            run.at_boundary = False
            if run.pause_requested and not run.settled and not run.stopped:
                run.paused = True
                return


def _handle_line(run: Run, backend: Backend, line: str) -> None:
    try:
        event = loads(line)
    except ValueError:
        event = None
    if isinstance(event, dict):
        known = run.session_id
        try:
            backend.on_event(run, event)
        except _SHAPE as problem:
            _skip(run, backend, event, problem)
        if run.session_id and run.session_id != known and run.on_session:
            run.on_session(run.session_id)
    elif line:
        run.noise = [*run.noise, line][-_NOISE_LINES:]


def _skip(run: Run, backend: Backend, event: dict[str, Any], problem: Exception) -> None:
    """One event that cannot be read costs that event, not the answer. The log tells nothing of what it holds, and the
    message of the error may quote it."""
    name = str(event.get("type") or event.get("event"))
    kind = name if _KIND.fullmatch(name) else "?"
    if kind not in run.unreadable:
        run.unreadable.add(kind)
        place = traceback.extract_tb(problem.__traceback__)[-1]
        logger.warning("%s: skipped an event of type %s that cannot be read (%s at %s:%s)", backend.name, kind,
                       type(problem).__name__, Path(place.filename).name, place.lineno)
    if kind == backend.last_event:
        run.finish(False)


async def _end(run: Run, process: asyncio.subprocess.Process) -> None:
    if run.paused or run.stopped or run.timed_out:
        await stop_group(process)
    elif not await wait_exit(process, GRACE_S):
        # Only the CLI itself: what it left running on purpose (a server, for example) stays.
        with contextlib.suppress(ProcessLookupError):
            os.kill(process.pid, signal.SIGTERM)
        if not await wait_exit(process, GRACE_S):
            signal_group(process, signal.SIGKILL)
