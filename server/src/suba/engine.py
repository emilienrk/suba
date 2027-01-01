"""What the conversations share: the places, the CLIs, the turns that run, and those that run beside the chat."""

import asyncio
import logging
import time
from collections import deque
from collections.abc import AsyncIterator, Callable, Coroutine, Iterator
from contextlib import AbstractAsyncContextManager, asynccontextmanager, contextmanager
from dataclasses import asdict, dataclass, field
from datetime import datetime
from typing import Any, Protocol

from . import context, prompts, reports
from .agents import Agents, digests
from .attachments import Attachments
from .backends import Backend
from .commands import Commands
from .config import Config
from .conversation import Recorder, Worker, explain, hidden_lines, new_id, outcome, take_files
from .events import Event, Events
from .process import agent_environment
from .run import Access, Failure
from .store import Agent, Message, Session, Store
from .turn import Turn
from .vault import Vault

logger = logging.getLogger(__name__)

# What another CLI may not suffer from.
UNAVAILABLE = (Failure.QUOTA, Failure.LOGIN, Failure.TRANSIENT, Failure.SATURATED)


class Notify(Protocol):
    def __call__(self, kind: str, message_id: str, block_id: str = "", *, silent: bool = False) -> None: ...


def _nobody(kind: str, message_id: str, block_id: str = "", *, silent: bool = False) -> None:
    """Without a key for Apple's notifications."""


@dataclass(frozen=True)
class Choice:
    """Who answers a conversation."""
    agent: Agent
    backend: Backend
    model: str | None
    effort: str | None
    commands: Commands
    sub_agent: bool = False


@dataclass
class Running:
    """A turn at work."""
    turn: Turn
    recorder: Recorder
    agent_id: str
    conversation_id: str
    overlapped: bool  # another turn was at work during a part of it
    over: asyncio.Event = field(default_factory=asyncio.Event)


@dataclass(frozen=True)
class Brief:
    """What a turn beside the chat has to do, and where its answer goes."""
    conversation_id: str
    prompt: str
    opens: bool = False  # it knows nothing of what was said there, and the conversation goes on in its session
    opening: str = ""  # of a neutral agent: what each of its sessions begins with


class Gate:
    """Lets the turns of a CLI in together, and its update alone."""

    def __init__(self) -> None:
        self._inside = 0
        self._empty = asyncio.Event()
        self._open = asyncio.Event()
        self._empty.set()
        self._open.set()

    @asynccontextmanager
    async def shared(self) -> AsyncIterator[None]:
        await self._wait_open()
        self._inside += 1
        self._empty.clear()
        try:
            yield
        finally:
            self._inside -= 1
            if not self._inside:
                self._empty.set()

    @asynccontextmanager
    async def alone(self) -> AsyncIterator[None]:
        await self._wait_open()
        self._open.clear()
        try:
            await self._empty.wait()
            yield
        finally:
            self._open.set()

    async def _wait_open(self) -> None:
        while not self._open.is_set():  # another one may close it before this task wakes up
            await self._open.wait()


class Places:
    """The turns that may run at once, first come, first served. A sub-agent never takes the last place, which is the
    user's, unless there is only one."""

    def __init__(self, count: int) -> None:
        self._free = count
        self._kept = 1 if count > 1 else 0
        self._waiting: deque[tuple[bool, asyncio.Future[None]]] = deque()

    @asynccontextmanager
    async def one(self, sub_agent: bool) -> AsyncIterator[None]:
        turn: asyncio.Future[None] = asyncio.get_running_loop().create_future()
        self._waiting.append((sub_agent, turn))
        self._give()
        try:
            await turn
            yield
        finally:
            if turn.done() and not turn.cancelled():
                self._free += 1
            else:
                self._waiting.remove((sub_agent, turn))
            self._give()

    def _give(self) -> None:
        for waiting in list(self._waiting):
            sub_agent, turn = waiting
            if self._free > (self._kept if sub_agent else 0) and not turn.done():
                self._free -= 1
                self._waiting.remove(waiting)
                turn.set_result(None)


class Engine:
    def __init__(self, config: Config, store: Store, events: Events, agents: Agents, backends: dict[str, Backend],
                 vault: Vault, attachments: Attachments) -> None:
        self.config = config
        self.store = store
        self.events = events
        self.agents = agents
        self.backends = backends
        self.vault = vault
        self.attachments = attachments
        # Told of the ends and of the questions, with the message and its block. For the kinds, see Notifier.
        self.notify: Notify = _nobody
        self.quota_ran_out: Callable[[str, Turn], None] = lambda answer_id, turn: None
        self.workers: dict[str, Worker] = {}  # by conversation
        self.scripts: dict[str, asyncio.Task[tuple[int, str, str]]] = {}  # the commands of tasks at work, by task
        self.signed_in: dict[str, float] = {}  # when an account was last signed in, by CLI
        self.timeout_s = config.turn_timeout_minutes * 60.0
        self._turns: dict[str, Running] = {}  # by id
        self._places = Places(config.parallel)
        self._gates = {name: Gate() for name in backends}
        self._background_lock = asyncio.Lock()
        self._tasks: set[asyncio.Task[None]] = set()

    def share_places(self, other: Engine) -> None:
        """Count with the turns of another engine, and wait for the same updates."""
        self._places, self._gates = other._places, other._gates

    @property
    def installed(self) -> list[str]:
        return [name for name, backend in self.backends.items() if backend.find_binary()]

    @contextmanager
    def environment(self, agent: Agent) -> Iterator[dict[str, str]]:
        with self.vault.environment(self.agents.secret_names(agent)) as secrets:
            yield {**agent_environment(), **secrets}

    async def execute(self, turn: Turn, agent: Agent) -> None:
        with self.environment(agent) as env:
            turn.env = env
            try:
                await turn.execute()
            finally:
                turn.env = {}
                self._count(turn, agent)

    def start(self) -> None:
        """Answer what was waiting when the server stopped."""
        for conversation_id in self.store.waiting():
            self.wake(conversation_id)

    async def shutdown(self) -> None:
        for task in self._tasks:
            task.cancel()
        await asyncio.gather(*self._tasks, return_exceptions=True)

    def spawn(self, work: Coroutine[Any, Any, None]) -> None:
        """Run something in the background, and log its failure."""
        task = asyncio.create_task(work)
        self._tasks.add(task)
        task.add_done_callback(self._spawned_done)

    def _spawned_done(self, task: asyncio.Task[None]) -> None:
        self._tasks.discard(task)
        if not task.cancelled() and (error := task.exception()):
            logger.error("background work failed", exc_info=error)

    # ── conversations ──

    def wake(self, conversation_id: str) -> None:
        """Something new waits in this conversation."""
        if worker := self.workers.get(conversation_id):
            worker.offer()
        else:
            worker = self.workers[conversation_id] = Worker(self, conversation_id)
            self.spawn(worker.run())

    def choice(self, conversation_id: str) -> Choice:
        conversation = self.store.conversation(conversation_id)
        agent = self.store.agent(conversation.agent_id) if conversation else None
        assert conversation is not None and agent is not None  # nothing waits in a deleted conversation
        name = conversation.backend or agent.backend
        backend = self.backends[name]
        model = conversation.model or agent.models.get(name)
        return Choice(agent, backend, model, conversation.effort or agent.effort or self.usual_effort(name, model),
                      Commands(backend, self.agents.skills(agent)), conversation.chief is not None)

    def excess(self, agent: Agent, backend: str) -> str:
        """A right that the agent does not have, and that this CLI cannot be kept from, or ""."""
        return next((right for right in ("terminal", "web")
                     if not getattr(agent, right) and right not in self.backends[backend].withholds), "")

    def usual_effort(self, backend: str, model: str | None) -> str | None:
        """What the user chose for this model, or for its CLI, when neither the conversation nor the agent says."""
        known = self.store.setting("model_choices", {}).get(backend, {})
        if model and (effort := known.get("efforts", {}).get(model)):
            return str(effort)
        carries_its_own = model is not None and self.backends[backend].model_name(model) != model
        return None if carries_its_own else known.get("effort")

    @asynccontextmanager
    async def place(self, backend: str, sub_agent: bool = False) -> AsyncIterator[None]:
        """The right to run a turn. The CLI comes first: waiting for its update must not take a place."""
        async with self._gates[backend].shared(), self._places.one(sub_agent):
            yield

    def updating(self, backend: str) -> AbstractAsyncContextManager[None]:
        """A context without any turn of this CLI: those at work end first, and the next ones wait."""
        return self._gates[backend].alone()

    async def stop(self, *conversation_ids: str, among: set[str] | None = None) -> None:
        """Stop what is at work in these conversations, and empty their queues. Returns once it is over.

        `among` limits it to these messages. A chief comes before its sub-agents: they have nothing to wake it for."""
        for conversation_id in conversation_ids:
            if chief := reports.drop_queue(self.store, conversation_id, among):
                self.wake(chief)
        stopped = [running for id, running in self._turns.items() if running.conversation_id in conversation_ids
                   and (among is None or id in among)]
        for running in stopped:  # all at once, or one may still end well meanwhile
            running.turn.stopped = True
        await asyncio.gather(*(running.turn.stop() for running in stopped))
        for running in stopped:
            await running.over.wait()

    # ── the turns at work ──

    @contextmanager
    def running(self, turn: Turn, recorder: Recorder, agent_id: str, conversation_id: str) -> Iterator[Running]:
        for other in self._turns.values():
            other.overlapped = True
        running = self._turns[turn.id] = Running(turn, recorder, agent_id, conversation_id,
                                                overlapped=bool(self._turns))
        try:
            yield running
        finally:
            del self._turns[turn.id]
            running.over.set()
            self._keep_skills(agent_id)

    def _keep_skills(self, agent_id: str) -> None:
        """An agent that has only some of the skills also has those that it makes."""
        agent = self.store.agent(agent_id)
        try:
            made = self.agents.take_skills(agent) if agent and agent.terminal and not agent.neutral else []
        except OSError:
            logger.exception("the new skills of %s stay in its folder", agent_id)
            return
        if agent and made and agent.skills is not None:
            self.store.update_agent(agent_id, {"skills": [*agent.skills, *made]})

    @property
    def idle(self) -> bool:
        return not self._turns and not self.scripts

    def works(self, agent_id: str) -> bool:
        return any(running.agent_id == agent_id for running in self._turns.values())

    def live(self) -> list[Event]:
        """The state of every answer being written."""
        return [running.recorder.state() for running in self._turns.values()]

    def turn_of(self, agent_id: str, turn_id: str) -> Running:
        """The turn that a tool is called from. Raises ValueError when it cannot be known for sure.

        Not every CLI passes the id on. Without it, the turn is certain only when the agent has a single one."""
        own = {id: running for id, running in self._turns.items() if running.agent_id == agent_id}
        if turn_id in own:
            return own[turn_id]
        if turn_id or len(own) != 1:
            raise ValueError("this call comes from no turn at work" if turn_id or not own else
                             "several turns are at work, and this call does not say which one it comes from")
        return next(iter(own.values()))

    # ── beside the conversations ──

    async def ask(self, prompt: str, agent: Agent, backend: str | None = None, *, light: bool = False) -> Turn:
        """A turn that belongs to no conversation, without the right to do anything. `light`: with a cheap model."""
        async with self._background_lock:
            name = backend or agent.backend
            model = agent.models.get(name)
            if light:
                model = await self.backends[name].light_model(model)
            turn = Turn(new_id(), self.backends[name], lambda: prompt, self.agents.folder(agent), agent_environment(),
                        self.timeout_s, model, access=Access(terminal=False, web=False))
            try:
                await self._run_beside(turn, agent, secrets=False)
            finally:
                if turn.session:
                    self.store.expire(name, turn.session, agent.id)
            return turn

    async def background(self, agent: Agent, kind: str, brief: Callable[[], Brief],
                         on_start: Callable[[Message], None] = lambda answer: None,
                         behind: Callable[[], Worker | None] = lambda: None) -> Message:
        """A turn that no message asks for, in a session of its own: one at a time, next to the places.

        `brief` is asked for when its time comes, once nothing is left of what it has to be `behind`. Its CLI can be
        replaced once, by the fallback of the configuration, which never gives a right that the agent does not have."""
        async with self._background_place(behind):
            model = agent.models.get(agent.backend)
            with self.store.write():
                asked = brief()
                answer = self.store.begin(new_id(), asked.conversation_id, kind, agent.backend, model,
                                          asked.opens)
                on_start(answer)
            recorder = Recorder(self.store, self.events, answer.id, self.vault.mask, hidden=hidden_lines(agent))
            sessions: set[tuple[str, str]] = set()

            def prompt() -> str:
                """A session that knows nothing of what was already done is told of it, after an error too."""
                done = self.store.actions(answer.id)
                kept = turn.session is not None and not turn.run.compacted
                text = asked.prompt if not done or kept else prompts.FALLBACK.format(
                    actions=context.actions(done), prompt=asked.prompt)
                if not asked.opening:
                    return text
                has_opening = kept and recorder.worked  # its last attempt began to answer
                return context.not_a_command(text if has_opening else f"{asked.opening}\n\n{text}", turn.backend,
                                             self.config.tz)

            def attempt(name: str, model: str | None) -> Turn:
                def on_session(cli_id: str | None) -> None:
                    if cli_id is not None:
                        sessions.add((name, cli_id))

                return Turn(answer.id, self.backends[name], prompt, self.agents.folder(agent),
                            {}, self.timeout_s, model,
                            agent.effort or self.usual_effort(name, model), observer=recorder,
                            access=self.agents.access(agent, []), on_session=on_session)

            turn = attempt(agent.backend, model)
            with self.running(turn, recorder, agent.id, asked.conversation_id) as running:
                files: dict[str, str] = {}
                try:
                    files = await self._run_beside(turn, agent)
                    fallback, notice, refusal = self.config.fallback, turn.notice, ""
                    if (fallback and fallback.backend in self.installed
                            and (fallback.backend, fallback.model) != (agent.backend, model)
                            and (turn.failure in UNAVAILABLE or agent.backend not in self.installed)):
                        # On the same CLI, it has what the user gave it.
                        right = self.excess(agent, fallback.backend) if fallback.backend != agent.backend else ""
                        if right:
                            refusal = prompts.NO_FALLBACK.format(right=right, cli=self.backends[fallback.backend].label)
                        else:
                            turn = running.turn = attempt(fallback.backend, fallback.model)
                            notice = "fallback"
                            files = await self._run_beside(turn, agent)
                    failure, error = await explain(turn)
                    error = "\n".join(part for part in (error, refusal) if part)
                    text, sent = await take_files(self, agent, recorder.answer)
                    with self.store.write():
                        self.store.add_files(answer.id, sent)
                        self.store.finish(answer, outcome(turn), text, backend=turn.backend.name,
                                          model=turn.run.context.model or turn.model or "", actions=recorder.actions,
                                          failure=failure, error=self.vault.mask(error), notice=notice,
                                          anchor=turn.run.anchor if asked.opens and turn.ok else "")
                except BaseException as problem:
                    cut = isinstance(problem, asyncio.CancelledError)  # the server stops
                    self.store.finish(answer, "interrupted" if cut else "failed", recorder.answer,
                                      actions=recorder.actions, failure=None if cut else "other",
                                      error="" if cut else f"{type(problem).__name__}: {problem}")
                    raise
                finally:
                    if asked.opens and (turn.ok or recorder.worked) and self._hand_over(running, answer, agent, files):
                        sessions.discard((turn.backend.name, turn.session or ""))
                    for name, cli_id in sessions:  # nothing will resume them
                        self.store.expire(name, cli_id, agent.id)
        finished = self.store.message(answer.id)
        assert finished is not None
        return finished

    @asynccontextmanager
    async def _background_place(self, behind: Callable[[], Worker | None]) -> AsyncIterator[None]:
        while True:
            async with self._background_lock:
                if (worker := behind()) is None:
                    yield
                    return
            await worker.over.wait()  # the others go first meanwhile

    def _hand_over(self, running: Running, answer: Message, agent: Agent, files: dict[str, str]) -> bool:
        """Leave the session of this turn to its conversation. Not when the user has already written there: a session of
        the chat then gets the answer in words. Nor when nothing is left of it: the former session, if any, is still
        the right one. `files` is what the agent read at the start."""
        turn, conversation_id = running.turn, answer.conversation_id
        ended = self.store.message(answer.id)
        if (ended and ended.text.strip() == prompts.SILENT and ended.position == answer.position  # or it sent something
                and not agent.neutral):
            return False
        name, measured = turn.backend.name, turn.run.context
        if not turn.session or self.store.busy(conversation_id) or self.store.session(conversation_id, agent.id, name):
            return False
        if turn.ok and not running.overlapped:
            files = self.agents.files(agent)
        with self.store.write():
            self.store.open_session(conversation_id, agent.id, name, turn.session)
            session = self.store.session(conversation_id, agent.id, name)
            assert session is not None
            self.store.given(answer.id, session.id, answer.rev, digests(files))
            self.store.measured(session, {} if measured.tokens is None else asdict(measured))
        if turn.ok and measured.limit is None:
            self.spawn(self.measure(turn.backend, session))
        return True

    async def measure(self, backend: Backend, session: Session) -> None:
        """For the CLIs that do not say it all during the turn. It may take seconds: the answer does not wait."""
        if measured := await backend.context(session.cli_id):
            self.store.measured(session, asdict(measured))

    async def _run_beside(self, turn: Turn, agent: Agent, *, secrets: bool = True) -> dict[str, str]:
        """Returns the files that the agent had at the start."""
        async with self._gates[turn.backend.name].shared():
            files = await self.agents.prepare(agent)
            if secrets:
                await self.execute(turn, agent)
            else:
                try:
                    await turn.execute()
                finally:
                    self._count(turn, agent)
        self.note_quota(turn)
        return files

    def _count(self, turn: Turn, agent: Agent) -> None:
        """Add what a turn consumed to the totals of the day, however it ended."""
        try:
            day = datetime.now(self.config.tz).date().isoformat()
            for model, tokens in (one for spent in turn.spent for one in spent.items()):
                self.store.add_usage(day, agent.id, turn.backend.name, model, tokens)
        except Exception:  # a count is never worth an answer
            logger.exception("what a turn of %s consumed is not counted", turn.backend.name)

    def note_quota(self, turn: Turn) -> None:
        """Claude only says how much is used during its turns. See Quotas."""
        name = turn.backend.name
        if isinstance(turn.run.usage, dict) and turn.started > self.signed_in.get(name, 0):  # else of a former account
            key = f"quota_reported:{name}"
            self.store.set_setting(key, {**turn.backend.add_limits(self.store.setting(key), turn.run.usage),
                                         "observed_at": time.time()})
