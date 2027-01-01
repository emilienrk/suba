"""Going back to a message: what follows is erased, or stays where it is while a copy goes on from there."""

from .conversation import new_id
from .engine import Engine
from .erasing import Eraser
from .store import Conversation, Message, Session, Store, announced


class TurnAfter(Exception):
    """A turn began after the last message that the app shows."""


class Rewind:
    def __init__(self, store: Store, engine: Engine, eraser: Eraser) -> None:
        self._store = store
        self._engine = engine
        self._eraser = eraser

    # ── in the same conversation ──

    async def delete(self, first: Message, through: Message) -> None:
        """Erase these messages and all between them, here and in the CLIs' sessions. Raises TurnAfter."""
        conversation_id = first.conversation_id
        while True:
            messages = self._store.messages(conversation_id)
            gone = _with_their_turns(messages, first.position, through.position)
            kept = [message for message in messages if message not in gone]
            # The result of a task may have come since: it stays, the user has not seen it yet.
            if any(message.position > through.position and message.kind in ("chat", "copy") and not message.opening
                   for message in kept):
                raise TurnAfter
            if not any(message.status in ("queued", "running") for message in gone):
                break
            for message in gone:  # first: a turn that is only stopped leaves its activity there
                self._store.orphan_activities(conversation_id, message.id)
            await self._engine.stop(conversation_id, among={message.id for message in gone})
        files = [file.id for message in gone for file in self._store.files(message.id)]
        cuts: list[tuple[Session, Message, list[Message]]] = []
        with self._store.write():
            for session in self._store.sessions(conversation_id):
                heard = [message for message in gone if message.position >= session.since]
                if self._store.knows_any(session, heard):
                    if anchor := _anchor(session, kept, heard):
                        known = [message for message in kept if _said_by(session, message, anchor)]
                        cuts.append((session, anchor, known))
                        self._eraser.held.add(session.cli_id)  # until its copy is made
                    self._store.lose_session(session)
            self._store.delete_messages(conversation_id, gone)
        self._engine.attachments.remove(files)
        self._engine.agents.forget(conversation_id)
        for session, anchor, known in cuts:
            await self._cut(session, anchor, known)
        self._store.checkpoint()
        self._eraser.wake()

    async def _cut(self, session: Session, anchor: Message, known: list[Message]) -> None:
        """Without a copy, the next session gets the exchanges that are left, in words."""
        try:
            copy = await self._copy(session, anchor)
        finally:
            self._eraser.held.discard(session.cli_id)
        if copy is None:
            return
        if (self._store.session(session.conversation_id, session.agent_id, session.backend) is None
                and not self._store.busy(session.conversation_id)
                and self._store.conversation(session.conversation_id) is not None):
            self._store.replace_session(session, copy, known, anchor.given_through or 0)
        else:  # a message came meanwhile, and has another session
            self._store.expire(session.backend, copy, session.agent_id)

    async def _copy(self, session: Session, anchor: Message) -> str | None:
        agent = self._store.agent(session.agent_id)
        if agent is None or not anchor.anchor:
            return None
        return await self._engine.backends[session.backend].cut(session.cli_id, anchor.anchor,
                                                               self._engine.agents.folder(agent))

    # ── in a new conversation ──

    async def branch(self, answer: Message, conversation_id: str) -> None:
        """Copy a conversation up to this answer, and the session that gave it. Raises FileProblem.

        Without its session, the copy starts with the exchanges, in words, like any conversation that lost its own."""
        origin = self._store.conversation(answer.conversation_id)
        assert origin is not None
        messages = [message for message in self._store.messages(origin.id)
                    if message.finished is not None and message.position <= answer.position]
        start = self._store.memory_start(origin.id, answer.position)
        copies = self._clone(origin, messages, conversation_id, "" if start else origin.seed)
        choice = self._engine.choice(conversation_id)
        session = self._store.session(origin.id, origin.agent_id, choice.backend.name)
        known = [message for message in messages if message.position >= start]
        if (session is None or session.fork or answer.session_id != session.id
                or not all(_known_at(session, message, answer) for message in known)):
            return
        copy = await self._copy(session, answer)
        if copy is None and not (choice.backend.can_fork and self._ends_with(session, answer)):
            return
        if (self._store.session(conversation_id, origin.agent_id, session.backend) is None
                and not self._store.busy(conversation_id)
                and len(self._store.messages(conversation_id)) == len(messages)):
            self._store.branch_session(
                conversation_id, session, copy or session.cli_id, answer,
                [copies[message.id] for message in known if _said_by(session, message, answer)], fork=copy is None)
        elif copy is not None:  # the user was faster, or the conversation is gone
            self._store.expire(session.backend, copy, origin.agent_id)

    def _clone(self, origin: Conversation, messages: list[Message], conversation_id: str, seed: str) -> dict[str, str]:
        among, files = {message.id for message in messages}, dict[str, str]()
        try:
            for file in self._store.files_of(origin.id):
                if file.message_id in among:
                    files[file.id] = (new_id() if file.deleted else
                                      self._engine.attachments.again(file.id, announced(file)).id)
            return self._store.clone(origin, messages, conversation_id, seed, files)
        except BaseException:
            self._engine.attachments.remove(list(files.values()))
            raise

    def _ends_with(self, session: Session, answer: Message) -> bool:
        """The session knows nothing after this answer, and is not learning it either: a whole copy tells no more."""
        present = self._store.session(answer.conversation_id, session.agent_id, session.backend)
        after = [message for message in self._store.messages(answer.conversation_id)
                 if message.position > answer.position]
        return (present is not None and present.id == session.id and not self._store.knows_any(present, after)
                and not self._store.busy(answer.conversation_id))


def _with_their_turns(messages: list[Message], first: int, through: int) -> list[Message]:
    """The messages of this range, with the answers of its questions and the questions of its answers.

    What a neutral agent begins with stays: the user does not see it, and the next session needs it. But the runs of a
    task may each have their own: a later one goes with all that came after it."""
    gone = {message.id for message in messages if first <= message.position <= through}
    turns = {message.turn_id or message.id for message in messages if message.id in gone}
    erased = {message.id for message in messages
              if not message.opening and (message.id in gone or (message.turn_id or message.id) in turns)}
    openings = [message for message in messages if message.opening]
    for number, opening in enumerate(openings[1:], 2):
        end = openings[number].position if number < len(openings) else None
        its = {message.id for message in messages
               if message.position > opening.position and (end is None or message.position < end)}
        if its and its <= erased:
            erased.add(opening.id)
    return [message for message in messages if message.id in erased]


def _known_at(session: Session, message: Message, answer: Message) -> bool:
    """The session knew this message when it gave this answer."""
    if message.finished is None:
        return False
    own = message.session_id == session.id and message.finished <= (answer.finished or 0)
    return own or message.finished <= (answer.given_through or 0)


def _said_by(session: Session, message: Message, anchor: Message) -> bool:
    return (message.session_id == session.id and message.finished is not None
            and message.finished <= (anchor.finished or 0))


def _anchor(session: Session, kept: list[Message], gone: list[Message]) -> Message | None:
    """The last answer of the session from before it knew anything of what goes away."""
    answers = [message for message in kept if message.session_id == session.id and message.role == "agent"
               and message.anchor and message.finished is not None]
    for answer in sorted(answers, key=lambda message: message.finished or 0, reverse=True):
        if not any(_known_at(session, message, answer) for message in gone):
            return answer
    return None
