"""One conversation at work: its queue, its turns, and the messages that join them on the way."""

import asyncio
import logging
import secrets
import uuid
from collections.abc import Callable
from dataclasses import asdict
from pathlib import Path
from typing import TYPE_CHECKING, Any

from . import agents, context, prompts, reports
from .asking import KINDS
from .attachments import FileProblem, NewFile
from .blocks import SHOWN
from .events import Event, Events
from .run import Action, Failure, Observer
from .store import Agent, Block, Message, Session, Step, Store, Taken
from .turn import Turn
from .visible import LINES, Mask, Visible, in_code, split_media, split_title

if TYPE_CHECKING:
    from .engine import Choice, Engine

logger = logging.getLogger(__name__)

_ERROR_CHARS = 800
_LABEL_CHARS = 80
_DETAIL_CHARS = 4000
_FAILURES = {Failure.QUOTA: "quota", Failure.LOGIN: "login"}


def new_id() -> str:
    return secrets.token_hex(16)


class Recorder(Observer):
    """Keeps what an agent does on the way to its answer, and shows it live.

    What it writes is its answer until it does something else: that text then becomes a step, like the actions."""

    def __init__(self, store: Store, events: Events, answer_id: str, mask: Mask | None = None,
                 on_work: Callable[[], None] = lambda: None, titled: bool = False,
                 hidden: tuple[str, ...] = LINES) -> None:
        self._store = store
        self._events = events
        self._answer_id = answer_id
        self._mask = mask or Mask()
        self._on_work = on_work  # called when the agent first says or does something, each time it is started
        self._titled = titled  # its answer may end with a title, which is for the server
        self._hidden = hidden  # the lines that are for the server: they are not shown live
        self.title = ""
        self.worked = False
        self._open: dict[str, Step] = {}
        self._n = 1  # the number of the next step, which is also the text being written
        self._step = 0  # the agent's own number for this text
        self._writing = ""
        self._visible = Visible(self._mask, hidden)  # what was sent of it live
        self._answered = ""
        self._said: tuple[int, str] | None = None  # its last text that became a step
        self._rescued = False  # that text is the answer after all
        self._live_texts: set[int] = set()  # the steps whose text is shown as the answer
        self.actions = 0

    @property
    def answer(self) -> str:
        """The answer, or what was written of it, without any secret."""
        return self._mask("\n\n".join(text for text in (self._answered, self._writing.strip()) if text))

    def state(self) -> Event:
        """All that was shown live so far, for an app that arrives in the middle."""
        text = "\n\n".join(text for text in (self._mask(self._answered), self._visible.text) if text)
        return Event("live", {"message": self._answer_id, "steps": [step.view() for step in
                                                                   self._store.steps(self._answer_id)],
                              "step": self._n, "text": text})

    def text(self, step: int, added: str) -> None:
        self._work()
        if step != self._step:
            self._fold()
            self._step = step
        self._writing += added
        if ready := self._visible.add(added):
            self._live_texts.add(self._n)
            self._live(self._n, add=ready)

    def action_started(self, call: str, action: Action) -> None:
        self._open[call] = self._add(action)

    def action_ended(self, call: str, action: Action, ok: bool) -> None:
        step = self._open.pop(call) if call in self._open else self._add(action)
        self._show(self._store.end_step(step, ok))

    def answered(self, text: str, more: bool = False) -> None:
        shorter, title = split_title(text) if self._titled else (text, "")
        # Now: it does not end the answer any more if something follows. In a block of code, it is part of the answer.
        if title and not in_code(text[:text.rindex("TITLE:")]):
            text, self.title = shorter, self._mask(title)
        if not text.strip() and not self._answered and self._said and self._shows():
            step, text = self._said
            self._store.drop_step(self._answer_id, step)
            self._said, self._rescued, more = None, True, False
        self._answered = "\n\n".join(part for part in (self._answered if more or self._rescued else "", text) if part)
        self._start_text(self._n + 1)

    def _shows(self) -> bool:
        """Many agents end with their buttons, and without a word: what these are about was said just before."""
        return any(block.type in SHOWN for block in self._store.blocks(self._answer_id))

    def paused(self) -> None:
        self.worked = False
        self._fold()

    def restarted(self) -> None:
        for step in self._live_texts:
            self._live(step, text="")
        self._live_texts.clear()
        self.worked, self._answered, self.title = False, "", ""
        self._said, self._rescued = None, False
        self._open.clear()
        self._start_text(self._n)

    def _work(self) -> None:
        if not self.worked:
            self.worked = True
            self._on_work()

    def _add(self, action: Action) -> Step:
        self._work()
        self._fold()
        # Masked before it is cut: half a secret would not be recognized.
        label, detail = self._mask(action.label), self._mask(action.detail or action.label)
        step = self._store.add_step(self._answer_id, self._n, action.kind, *_shortened(label, detail))
        self.actions += 1
        self._start_text(self._n + 1)
        self._show(step)
        return step

    def _fold(self) -> None:
        """Something follows the text being written: it is a step."""
        if text := self._mask(self._writing).strip():
            shortened = _shortened(" ".join(text.split()), text)
            self._store.add_step(self._answer_id, self._n, "text", *shortened, ended=True)
            self._said = self._n, text
            self._live_texts.discard(self._n)
            self._start_text(self._n + 1)

    def _start_text(self, n: int) -> None:
        self._n, self._writing, self._visible = n, "", Visible(self._mask, self._hidden)

    def _show(self, step: Step) -> None:
        self._live(step.n, action=step.view())

    def _live(self, step: int, **what: object) -> None:
        """`add` continues the text of a step, and `text` replaces it."""
        self._events.publish(Event("live", {"message": self._answer_id, "step": step, **what}))


def _shortened(label: str, detail: str) -> tuple[str, str]:
    short = label if len(label) <= _LABEL_CHARS else label[:_LABEL_CHARS - 1] + "…"
    return short, "" if detail == short else detail[:_DETAIL_CHARS]


async def explain(turn: Turn) -> tuple[str | None, str]:
    """Why a turn failed: a code, and what the CLI said. (None, "") when it did not."""
    if turn.ok or turn.stopped:
        return None, ""
    if turn.run.timed_out:
        return "timeout", ""
    failure, error = _FAILURES.get(turn.failure or Failure.OTHER, "other"), turn.run.error[-_ERROR_CHARS:]
    if failure == "other" and turn.backend.find_binary() and (problem := await turn.backend.version_problem()):
        error += f"\n\n{turn.backend.label}: {problem}"
    return failure, error


async def take_files(engine: Engine, agent: Agent, text: str) -> tuple[str, list[NewFile]]:
    """An answer without its `MEDIA:` lines, and copies of their files.

    Not for an agent without its terminal: it could then read the copy of a file that it has no right to. To a neutral
    agent without the tools of Suba, nobody said what these lines are: they are its own."""
    if agent.neutral and not agent.suba_tools:
        return text, []
    text, paths = split_media(text)
    if paths and not agent.terminal:
        return f"{text}\n\n✗ {agent.name} cannot send files without its terminal".strip(), []
    files = []
    for path in paths:
        try:
            files.append(await engine.attachments.take(Path(path)))
        except FileProblem as problem:
            text = f"{text}\n\n✗ {problem}".strip()
    return text, files


def hidden_lines(agent: Agent) -> tuple[str, ...]:
    """The lines of its answers that are for the server. Nobody told a neutral agent of a title."""
    return LINES if not agent.neutral else ("MEDIA:",) if agent.suba_tools else ()


def outcome(turn: Turn) -> str:
    return "done" if turn.ok else "stopped" if turn.stopped else "failed"


class Worker:
    """Answers a conversation, one turn after the other, for as long as something waits in it."""

    def __init__(self, engine: Engine, conversation_id: str) -> None:
        self._engine = engine
        self._id = conversation_id
        self._current: ChatTurn | None = None
        self.over = asyncio.Event()

    async def run(self) -> None:
        store = self._engine.store
        try:
            while store.queued(self._id):
                choice = self._engine.choice(self._id)
                async with self._engine.place(choice.backend.name, choice.sub_agent):
                    # The queue may have been emptied during the wait.
                    if taken := store.take(self._id, new_id(), choice.backend.name, choice.model,
                                           choice.commands.is_own_message):
                        self._current = ChatTurn(self._engine, choice, taken)
                        try:
                            await self._current.run()
                        finally:
                            self._current = None
        finally:
            del self._engine.workers[self._id]
            self.over.set()

    def offer(self) -> None:
        """Let the messages that wait join the turn, now or when its current action ends."""
        if self._current is not None:
            self._current.offer()


class ChatTurn:
    """The turn that answers the user, from the messages it takes to the end of its answer."""

    def __init__(self, engine: Engine, choice: Choice, taken: Taken) -> None:
        self._engine = engine
        self._store = engine.store
        self._agent = choice.agent
        self._answer = taken.answer
        self._taken = taken
        self._conversation_id = taken.answer.conversation_id
        self._commands = choice.commands
        conversation = self._store.conversation(self._conversation_id)
        assert conversation is not None  # it is only deleted once nothing works in it
        self._conversation = conversation
        first = next(iter(self._store.turn_messages(taken.answer.id)), None)
        self._own_command = first is not None and self._commands.is_own_message(first)
        self._unnamed = not conversation.titled and not self._own_command and not self._agent.neutral
        self._recorder = Recorder(self._store, engine.events, taken.answer.id, engine.vault.mask, self._on_work,
                                  titled=not self._agent.neutral, hidden=hidden_lines(self._agent))
        self._joining = asyncio.Lock()
        self._files: dict[str, str] = {}  # what the agent can read of the shared files, as they were at the start
        self._told: list[Block] = []  # what the last prompt says of the blocks that the user changed
        self._given = 0  # the last prompt holds everything up to this revision
        self._worked = False  # the agent began to work on it
        self._known = False  # and its session is recorded as knowing it
        # What was sent to it while it works and that it has not read, by the id given to the CLI. Its session does not
        # know it: if the turn is cut, the next one gives it again.
        self._unread: dict[str, tuple[list[str], list[Block]]] = {}
        self._backend_name = choice.backend.name
        session = self._session()
        if session is not None and not session.fork:
            self._store.drop_forks(session)
        self._turn = Turn(
            taken.answer.id, choice.backend, self._prompt, engine.agents.folder(self._agent),
            {}, engine.timeout_s, choice.model, choice.effort,
            session.cli_id if session else None, fork=session is not None and session.fork, observer=self._recorder,
            access=engine.agents.access(self._agent, self._store.files_of(self._conversation_id),
                                         self._own_command, self._conversation_id),
            on_session=self._on_session, on_ready=self.offer, on_read=self._on_read,
            take_messages=self._join_after_pause)

    async def run(self) -> None:
        with self._engine.running(self._turn, self._recorder, self._agent.id, self._conversation_id) as running:
            try:
                self._files = await self._engine.agents.prepare(self._agent)
                await self._engine.execute(self._turn, self._agent)
                async with self._joining:  # a message that was being sent has arrived, or is back in the queue
                    pass
                self._engine.note_quota(self._turn)
                failure, error = await explain(self._turn)
                text, files = await take_files(self._engine, self._agent, self._recorder.answer)
                with self._store.write():
                    self._end_session(running.overlapped)
                    if self._turn.stopped:
                        self._store.close_blocks(self._answer.id, KINDS)
                    self._store.add_files(self._answer.id, files)
                    chief = self._finish(outcome(self._turn), self._take_title(text),
                                         model=self._turn.run.context.model, failure=failure,
                                         error=self._engine.vault.mask(error), notice=self._turn.notice,
                                         anchor=self._turn.run.anchor if self._turn.ok else "")
                    if self._turn.ok and not self._taken.again:
                        self._store.cancel_retries(self._conversation_id)
                if chief:
                    self._engine.wake(chief)
                if not self._store.is_mission(self._answer):  # its chief tells the user
                    self._engine.notify(outcome(self._turn), self._answer.id)
                if self._turn.run.context.limit is None and (session := self._session()):
                    self._engine.spawn(self._engine.measure(self._turn.backend, session))
                if failure == "quota":
                    self._engine.quota_ran_out(self._answer.id, self._turn)
            except asyncio.CancelledError:  # the server stops
                self._finish("interrupted", self._recorder.answer)
                raise
            except Exception as problem:
                logger.exception("a turn failed")
                present = self._store.message(self._answer.id)
                if present is None or present.status != "running":
                    return  # it is over, and was told as it was: only what follows it failed
                if chief := self._finish("failed", self._recorder.answer, failure="other",
                                         error=f"{type(problem).__name__}: {problem}"):
                    self._engine.wake(chief)

    def _finish(self, status: str, text: str, **more: Any) -> str | None:
        """Returns the conversation to wake, when this one is a sub-agent's: see `reports.tell`."""
        with self._store.write():
            self._store.finish(self._answer, status, text, actions=self._recorder.actions, **more)
            return reports.tell(self._store, self._answer.id)

    # ── what the agent is told ──

    def _prompt(self) -> str:
        session = self._session()
        self._unread.clear()  # after a first attempt, the prompt holds them
        opening = self._store.opening(self._conversation_id) if self._agent.neutral else None
        has_opening = opening is not None and session is not None and self._store.knows_any(session, [opening])
        if opening is not None and not has_opening:
            self._own_command = False  # it would run without the opening: it goes after it, as a text
        if self._own_command:
            # Alone, or the CLI would not see a command. What its session missed waits for the next message.
            self._given = session.given_through if session else 0
            self._told, self._worked, self._known = [], False, False
            return self._store.turn_messages(self._answer.id)[0].text
        # After an error, a session that goes on holds its last prompt and what it did since, unless it was summarized.
        knows = session is not None and self._known and not self._turn.run.compacted
        done = [] if knows else [*self._taken.earlier, *self._store.actions(self._answer.id)]
        self._given, self._worked, self._known = self._store.revision, False, False
        missed = self._store.missed(self._answer, session)
        self._told = self._store.changed_blocks(self._conversation_id)
        messages = self._store.turn_messages(self._answer.id)
        goes_on = False
        if opening is not None:  # it comes first and whole, in each new session: it is not one of the exchanges
            missed = [message for message in missed if not message.opening]
            others = [message for message in messages if not message.opening]
            alone = bool(messages) and not others  # it is then all that the turn answers
            goes_on = alone and has_opening and not self._turn.run.compacted
            if alone or has_opening:
                opening = None
            messages = [] if goes_on else others or messages
        return self._not_a_command("\n\n".join(part for part in (
            opening.text if opening else "",
            agents.changes(self._files, session.seen) if session else "",
            context.missed(self._store, missed, self._engine.agents.transcript(self._agent, self._conversation_id),
                           self._conversation.seed if session is None or not session.given_through else "",
                           tasks=not self._agent.neutral),
            prompts.SIDE if self._is_beside() else "",
            context.shown(self._told),
            self._now(),
            prompts.NAME_CONVERSATION if self._unnamed else "",
            prompts.RESUME if self._taken.resumes else "",
            prompts.NOT_NEW if knows and not goes_on else "",
            prompts.EARLIER_ACTIONS.format(actions=context.actions(done)) if done else "",
            prompts.CARRY_ON if goes_on else self._compose(messages) if messages else "") if part))

    def _compose(self, messages: list[Message]) -> str:
        return context.compose(self._store, messages, self._commands.words, self._turn.backend.hears_audio,
                               plain=bool(self._agent.neutral))

    def _now(self) -> str:
        """The time comes first for its own sake, and so that a CLI never takes a text such as /etc for a command."""
        return "" if self._agent.neutral else context.now(self._engine.config.tz)

    def _not_a_command(self, prompt: str) -> str:
        return (context.not_a_command(prompt, self._turn.backend, self._engine.config.tz) if self._agent.neutral
                else prompt)

    def _is_beside(self) -> bool:
        """This is the first turn after a branch, and the other conversation is still at work."""
        if self._conversation.parent is None or self._store.last_answer(self._conversation_id, but=self._answer.id):
            return False
        origin = self._store.message(self._conversation.parent)
        return origin is not None and self._store.busy(origin.conversation_id)

    # ── its session ──

    def _session(self) -> Session | None:
        return self._store.session(self._conversation_id, self._agent.id, self._backend_name)

    def _on_session(self, cli_id: str | None) -> None:
        session = self._session()
        if cli_id is not None:
            self._store.open_session(self._conversation_id, self._agent.id, self._backend_name, cli_id)
            self._note_known()
        elif session is not None:
            self._store.lose_session(session)

    def _on_work(self) -> None:
        self._worked = True
        self._note_known()

    def _note_known(self) -> None:
        """Once the CLI works on the prompt instead of refusing it, its session knows what it says."""
        session = self._session()
        if self._worked and not self._known and session is not None:
            self._known = True
            seen = session.seen if self._own_command else agents.digests(self._files)
            unread = [message for messages, _ in self._unread.values() for message in messages]
            self._store.given(self._answer.id, session.id, self._given, seen, unread)
            self._store.tell_blocks(self._told)

    def _on_read(self, sent: str) -> None:
        messages, told = self._unread.pop(sent, ([], []))
        self._store.tell_blocks(told)
        if self._known and (session := self._session()):  # otherwise _note_known does it for the whole turn
            self._store.heard(session.id, messages)

    def _end_session(self, overlapped: bool) -> None:
        if self._turn.ok:
            self._on_work()  # an answer without any text before it
        session = self._session()
        if session is None or not self._known:
            return
        # What the agent changed itself is known to it. But next to another turn, nobody can tell who changed what: it
        # keeps what it knew at the start, and at worst reads its own change again.
        files = self._engine.agents.files(self._agent) if self._turn.ok and not overlapped else self._files
        seen = session.seen if self._own_command else agents.digests(files)
        measured, former = self._turn.run.context, session.context
        if measured.tokens is None:
            context = {} if self._turn.run.compacted else former
        else:
            context = asdict(measured)
            if measured.limit is None and measured.model in ("", former.get("model")):
                context["limit"] = former.get("limit")  # a turn that is stopped does not say it
        self._store.update_session(session.id, seen, context)

    # ── its answer ──

    def _take_title(self, text: str) -> str:
        """The answer, without the title that may end it. Some models go on giving one after the first answer."""
        if self._agent.neutral:  # nobody asked it for one
            return text
        text, title = split_title(text)
        if self._turn.ok and self._unnamed:
            self._store.name(self._conversation_id, title or self._recorder.title)
        return text

    # ── messages that join it ──

    def offer(self) -> None:
        waiting = self._joinable()
        if self._turn.stopped or not waiting:
            return
        if not self._agent.terminal and any(self._store.files(message.id) for message in waiting):
            return  # the CLI was started with the list of the files that it may read: they need another turn
        if self._turn.backend.live_input:
            self._engine.spawn(self._send_waiting())
        else:
            self._turn.request_pause()

    def _joinable(self) -> list[Message]:
        """What waits, up to what the user holds, or to a command: it needs a turn of its own, as the one that runs may
        be. Not what the sub-agents did either: it is worth neither a pause nor a change of course."""
        waiting = [message for message in self._store.queued(self._conversation_id) if not message.is_report]
        end = next((n for n, message in enumerate(waiting) if message.held or self._commands.is_own_message(message)),
                   len(waiting))
        return [] if self._own_command else waiting[:end]

    def _join(self, messages: list[Message], changed: list[Block]) -> str:
        """Add messages to the turn, and return them as the agent reads them, with the blocks that the user changed."""
        self._store.join(self._answer, messages)
        return "\n\n".join(part for part in (context.shown(changed), self._now(), self._compose(messages)) if part)

    def _join_after_pause(self) -> str:
        """For an agent that is started again with these messages: it may refuse them, like any prompt."""
        self._worked = self._known = False
        messages = self._joinable()
        self._told = self._store.changed_blocks(self._conversation_id) if messages else []
        return self._join(messages, self._told) if messages else ""

    async def _send_waiting(self) -> None:
        """Write the messages that wait to an agent that takes them while it works."""
        async with self._joining:
            while self._turn.run.takes_input and not self._turn.stopped:
                messages = self._joinable()
                if not messages:
                    return
                sent, changed = str(uuid.uuid4()), self._store.changed_blocks(self._conversation_id)
                self._unread[sent] = [message.id for message in messages], changed
                if not await self._turn.send(self._not_a_command(self._join(messages, changed)), sent):  # it just ended
                    self._unread.pop(sent, None)
                    self._store.put_back(messages)  # they open the next turn
                    return
