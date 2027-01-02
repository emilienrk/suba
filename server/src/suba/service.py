"""The only way in: what the app and the webhooks can ask. The API and the tests call the same functions."""

import asyncio
import hmac
import re
import secrets
import unicodedata
from collections.abc import AsyncIterator, Callable
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

from . import blocks, glance, prompts, voice
from .asking import Asking
from .attachments import MAX_PREVIEW, PART_SIZE, FileProblem, NewFile, clean_name, is_late, missing_after, parts_of
from .commands import listed, skills
from .config import EFFORTS
from .conversation import new_id
from .engine import Engine
from .erasing import Eraser
from .events import Event, Events, Subscription
from .rewind import Rewind, TurnAfter
from .store import PAGE, TITLE_CHARS, Agent, Block, File, Found, Message, Store, announced

FOLDER_CHARS = 60
MAX_CATCH_UP = 500  # messages: beyond that, the app starts again from bootstrap
ID = re.compile(r"[A-Za-z0-9_-]{1,64}")  # they are also file names


class Refused(Exception):
    """The request cannot be done, and `code` says why to the app: invalid, not_found, conflict…"""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code


@dataclass
class AgentChanges:
    """What the user can choose for an agent."""
    name: str = ""
    description: str = ""
    avatar: dict[str, Any] = field(default_factory=dict)
    backend: str = ""
    models: dict[str, str] = field(default_factory=dict)
    effort: str | None = None
    folder: str | None = None
    voice: str | None = None
    terminal: bool = True
    web: bool = True
    memory: bool = True
    memory_write: bool = True
    own_memory: bool = False
    phone: bool = False
    autonomous: bool = False
    suba: bool = False
    delegate: bool = False
    secrets: list[str] = field(default_factory=list)
    mcp_servers: list[str] | None = None
    skills: list[str] | None = None
    neutral: bool = False
    suba_tools: bool = False
    instructions: str = ""
    position: int = 0


@dataclass
class ModelChoices:
    """What the user chose for the models of a CLI."""
    pinned: list[str] = field(default_factory=list)
    hidden: list[str] = field(default_factory=list)
    effort: str | None = None
    efforts: dict[str, str] = field(default_factory=dict)  # by model, over `effort`


class Service:
    def __init__(self, store: Store, events: Events, engine: Engine, asking: Asking, eraser: Eraser) -> None:
        self._store = store
        self._events = events
        self._engine = engine
        self._asking = asking
        self._eraser = eraser
        self._rewind = Rewind(store, engine, eraser)
        self._attachments = engine.attachments
        self.more_states: Callable[[], list[Event]] = list  # what else an app that arrives has to know

    def start(self) -> None:
        """Go on with what was waiting when the server stopped."""
        for file in self._store.unfinished_files():
            if file.missing == []:
                self._engine.spawn(self._write_down(file))
        self._engine.start()

    def keep_house(self) -> None:
        """Every hour."""
        self._store.archive_inactive()
        self._store.drop_old_copy()
        self._store.forget_done_tasks()
        for file in self._store.unfinished_files():
            if is_late(file.created_at) and (message := self._store.message(file.message_id)):
                self._remove_message(message)  # its files will not come any more
        self._store.checkpoint()

    # ── reading ──

    def bootstrap(self) -> dict[str, Any]:
        """Everything but the messages, and the revision to follow the events from."""
        return {**self._store.everything(), "settings": self.settings()}

    def follow(self, epoch: str, after: int, device: str = "") -> Subscription:
        """The events after this revision: first what moved since, as a single change, then the answers being written.

        A `reset` instead, when the app is too far behind or knows another database."""
        # Nothing here waits, so nothing can be written between the subscription and the catch-up.
        subscription = self._events.subscribe(device)
        if (epoch != self._store.setting("epoch") or after > self._store.revision
                or self._store.changed_messages(after) > MAX_CATCH_UP):
            subscription.put(Event("reset", {}))
            return subscription
        if change := self._store.changes(after):
            subscription.put(change)
        for state in [*self._engine.live(), *self.more_states()]:
            subscription.put(state)
        return subscription

    def show(self, device: str, conversation: str | None) -> None:
        """What this device has on its screen: nothing rings about it."""
        self._events.show(device, conversation)

    def page(self, conversation_id: str, *, before: int | None = None,
             around: int | None = None) -> list[dict[str, Any]]:
        """The last messages, those before a position, or those on both sides of it."""
        self._check_exists(conversation_id)
        if around is None:
            messages = self._store.page(conversation_id, PAGE, before=before)
        else:
            messages = [*self._store.page(conversation_id, PAGE // 2, before=around),
                        *self._store.page_from(conversation_id, around, PAGE // 2)]
        return [self._store.view(message) for message in messages]

    def steps(self, message_id: str) -> list[dict[str, Any]]:
        return [step.view() for step in self._store.steps(self._message(message_id).id)]

    async def search(self, text: str, *, without: str = "", agent: str = "", before: int | None = None) -> list[Found]:
        """Conversations by their title, then messages. See Store.search."""
        return await asyncio.to_thread(self._store.search, text, without=without, agent=agent, before=before)

    # ── messages ──

    def send(self, conversation_id: str, message_id: str, text: str, *, agent: str | None = None, shared: str = "",
             files: list[NewFile] | None = None, attach: list[str] | None = None,
             choice: dict[str, Any] | None = None, hold: bool = False, opening: bool = False) -> dict[str, Any]:
        """A message of the user. Sent twice, it is received once. `hold`: it waits for the end of the answer.

        The first one creates the conversation, with this agent, and this `choice` of a backend, a model and an effort.

        `files` are still to come, in parts, and `attach` are already on the server.

        With a neutral agent, a conversation begins with what the user wrote for it once and for all: `opening` asks for
        that message alone, and any other first message comes after it."""
        files = files or []
        self.check_choice(choice or {})
        for identifier in (conversation_id, message_id, *(file.id for file in files)):
            if not ID.fullmatch(identifier):
                raise Refused("invalid", f"{identifier!r} is not an identifier")
        if known := self._store.message(message_id):
            if known.conversation_id != conversation_id:
                raise Refused("conflict", "this message is in another conversation")
            return {**self._store.view(known), "uploads": self._uploads(known.id)}
        first = self._opening(conversation_id, agent)
        if opening:
            if first is None or text.strip() or shared.strip() or files or attach:
                raise Refused("invalid", "opening: alone, for a new conversation with a neutral agent")
        elif not (text.strip() or shared.strip() or files or attach):
            raise Refused("invalid", "the message is empty")
        for file in files:
            file.name = clean_name(file.name)
            if self._store.file(file.id):
                raise Refused("conflict", f"there is already a file {file.id}")
        try:
            self._attachments.announce(files)
            again = [self._attachments.again(known.id, announced(known)) for known in map(self._file, attach or [])]
        except FileProblem as problem:
            raise Refused(problem.code, str(problem)) from problem
        asked = self._asking.asks(conversation_id)
        with self._store.write():
            if self._store.conversation(conversation_id) is None:
                title = first[0] if first else text.strip() or shared.strip() or (files or again)[0].name
                self._store.add_conversation(conversation_id, self._agent(agent), title, titled=first is not None)
                if choice:
                    self._store.update_conversations([conversation_id], choice)
            if first:
                self._store.receive(message_id if opening else new_id(), conversation_id, first[1], opening=True)
            if asked:
                self._store.let_join(conversation_id)
            held = not asked and (hold or self._store.holds(conversation_id)) and self._can_hold(conversation_id, text)
            if not opening:
                self._store.receive(message_id, conversation_id, text, shared=shared, files=files, complete=again,
                                    key=secrets.token_urlsafe(24), held=held)
        self._asking.wrote_instead(conversation_id)
        self._engine.wake(conversation_id)
        return {**self._view(message_id), "uploads": self._uploads(message_id)}

    def _opening(self, conversation_id: str, agent_id: str | None) -> tuple[str, str] | None:
        """The title and the first message of a conversation with a neutral agent, as long as it does not have it: it is
        about to begin, or it only has what no agent wrote, such as the reminders of a task."""
        conversation = self._store.conversation(conversation_id)
        agent = self._existing_agent(conversation.agent_id if conversation else agent_id or self._agent(None))
        if not agent.neutral or self._store.opening(conversation_id):
            return None
        try:
            return agent.name, self._engine.agents.opening(agent)
        except ValueError as problem:
            raise Refused("conflict", str(problem)) from problem

    def _can_hold(self, conversation_id: str, text: str) -> bool:
        """Not for a sub-agent, whose mission the user corrects, nor for a command of the CLI, which never joins."""
        choice = self._engine.choice(conversation_id)
        return not choice.sub_agent and not choice.commands.is_own(text)

    def join(self, message_id: str) -> dict[str, Any]:
        """Let a held message join the answer being written, after those that wait before it. Nothing to do for one
        that an agent already has."""
        message = self._message(message_id)
        if message.held:
            self._store.let_join(message.conversation_id, message.position)
            self._asking.wrote_instead(message.conversation_id)
            self._engine.wake(message.conversation_id)
        return self._view(message_id)

    def _uploads(self, message_id: str) -> list[dict[str, Any]]:
        return [{"id": file.id, "part_size": PART_SIZE, "parts": parts_of(file.size), "missing": file.missing,
                 "key": file.upload_key} for file in self._store.files(message_id) if file.missing]

    def _agent(self, identifier: str | None) -> str:
        agent = self._store.agent(identifier) if identifier else self._store.default_agent()
        if agent is None:
            raise Refused("not_found", f"there is no agent {identifier!r}")
        return agent.id

    def retry(self, answer_id: str, backend: str | None = None) -> dict[str, Any]:
        """Run a failed turn again, with another CLI if one is given."""
        answer = self._message(answer_id)
        if answer.kind != "chat" or answer.status != "failed":
            raise Refused("conflict", "only a turn that failed can run again")
        if backend is not None:
            self._check_installed(backend)
        self._check_idle(answer.conversation_id)
        self._store.queue_again(answer, backend)
        self._engine.wake(answer.conversation_id)
        return self._view(answer_id)

    def resume(self, answer_id: str) -> dict[str, Any]:
        """Go on with a turn that was stopped or cut, in a new one."""
        answer = self._message(answer_id)
        last = self._store.last_answer(answer.conversation_id)
        if (answer.status not in ("stopped", "interrupted") or last is None or last.id != answer_id
                or answer.position < self._store.memory_start(answer.conversation_id)):
            raise Refused("conflict", "only the last turn can be resumed, once it was stopped or cut")
        self._check_idle(answer.conversation_id)
        resumed = new_id()
        self._store.queue_resume(resumed, answer)
        self._engine.wake(answer.conversation_id)
        return self._view(resumed)

    def delete_message(self, message_id: str) -> None:
        """Take back a message that no agent has had yet."""
        message = self._message(message_id)
        if (message.status not in ("waiting", "queued", "stopped") or message.role != "user" or message.turn_id
                or message.sender or message.opening):
            raise Refused("conflict", "the agent already has this message")
        self._remove_message(message)

    async def go_back(self, message_id: str, through_id: str) -> None:
        """Erase a message and what follows it, up to the last one that the app shows."""
        first, through = self._message(message_id), self._message(through_id)
        if first.conversation_id != through.conversation_id or first.position > through.position:
            raise Refused("invalid", "through: not a later message of the same conversation")
        try:
            await self._rewind.delete(first, through)
        except TurnAfter:
            raise Refused("conflict", "the agent has started something else since") from None
        await self._drop_sub_agents(first.conversation_id)
        if self._store.release(first.conversation_id):
            self._engine.wake(first.conversation_id)

    async def branch(self, answer_id: str, conversation_id: str) -> dict[str, Any]:
        """A copy of a conversation, up to this answer. Each one then has its own life."""
        answer = self._message(answer_id)
        if not ID.fullmatch(conversation_id):
            raise Refused("invalid", f"{conversation_id!r} is not an identifier")
        known = self._store.conversation(conversation_id)
        if known is not None and known.parent != answer_id:
            raise Refused("conflict", "there is already such a conversation")
        if known is None:
            if answer.role != "agent" or answer.finished is None:
                raise Refused("conflict", "a conversation starts from an answer that is over")
            try:
                await self._rewind.branch(answer, conversation_id)
            except FileProblem as problem:
                raise Refused(problem.code, str(problem)) from problem
        return {"conversation": conversation_id, "messages": self.page(conversation_id)}

    def commands(self, backend: str, agent_id: str | None = None) -> list[dict[str, Any]]:
        if backend not in self._engine.backends:
            raise Refused("not_found", f"there is no backend {backend!r}")
        agent = self._existing_agent(agent_id or self._agent(None))
        found = listed(self._engine.backends[backend], self._engine.agents.skills(agent)) if agent.terminal else []
        return [{"name": one.name, "description": one.description, "skill": one.skill} for one in found]

    def _remove_message(self, message: Message) -> None:
        files = [file.id for file in self._store.files(message.id)]
        self._store.delete_message(message)
        self._attachments.remove(files)
        if self._store.release(message.conversation_id):  # those that waited behind it
            self._engine.wake(message.conversation_id)

    # ── files ──

    def _file(self, identifier: str) -> File:
        file = self._store.file(identifier)
        if file is None or file.missing is not None or file.deleted:
            raise Refused("not_found", "there is no such file")
        return file

    def file(self, identifier: str) -> tuple[File, Path]:
        file = self._file(identifier)
        return file, self._store.path_of(file)

    def files(self, text: str, kind: str, before: float | None, folder: str = "", agent: str = "") -> dict[str, Any]:
        return {"files": self._store.find_files(text, kind, before, PAGE, folder, agent),
                "folders": self._store.folders(agent)}

    def change_files(self, identifiers: list[str], values: dict[str, Any]) -> None:
        """The folder that they are in, or None for no folder."""
        files = [self._file(identifier) for identifier in identifiers]
        if "folder" not in values:
            return
        folder = values["folder"]
        if folder is not None:
            folder = " ".join(folder.split())
            if not 0 < len(folder) <= FOLDER_CHARS:
                raise Refused("invalid", f"folder: from 1 to {FOLDER_CHARS} characters, or null")
        self._store.put_in_folder(files, folder)

    def delete_files(self, identifiers: list[str]) -> None:
        """Erase their content. Their messages stay, and say so. Nothing to do for one that is already gone."""
        files = [file for file in map(self._store.file, identifiers) if file and not file.deleted]
        if any(file.missing is not None for file in files):
            raise Refused("conflict", "a file that is still coming goes with its message")
        if files:
            self._store.mark_deleted(files)
            # Another message with the same content has a link of its own to it.
            self._attachments.remove([file.id for file in files])

    def missing_parts(self, identifier: str) -> dict[str, Any]:
        file = self._store.file(identifier)
        if file is None:
            raise Refused("not_found", "there is no such file")
        return {"missing": file.missing or [], "part_size": PART_SIZE, "parts": parts_of(file.size),
                "key": file.upload_key if file.missing else None}

    async def receive_part(self, identifier: str, key: str, part: int, content: AsyncIterator[bytes]) -> None:
        """The message goes to its agent as soon as its last part is there."""
        file = self._store.file(identifier)
        if file is None or not hmac.compare_digest(key.encode(), (file.upload_key or "").encode()) or is_late(
                file.created_at):
            raise Refused("unauthorized", "this key does not open this file")
        if not 0 <= part < parts_of(file.size):
            raise Refused("invalid", f"there is no part {part}")
        if part not in (file.missing or []):
            return
        try:
            await self._attachments.write_part(identifier, file.size, part, content)
        except FileProblem as problem:
            raise Refused(problem.code, str(problem)) from problem
        file = self._store.file(identifier)  # other parts may have come meanwhile
        if file is None or part not in (file.missing or []):
            return
        if missing_after(file.missing or [], part) is not None:
            self._store.update_file(file, missing=[number for number in file.missing or [] if number != part])
            return
        self._attachments.complete(identifier, file.name)
        if file.kind == "voice" and (transcript := str(file.info.get("transcript") or "")):
            self._store.set_transcript(file, transcript)
        elif file.kind == "voice" and voice.can_transcribe():
            conversation_id = self._message(file.message_id).conversation_id
            self._engine.spawn(self._write_down(file))
            if not self._engine.choice(conversation_id).backend.hears_audio:
                self._store.update_file(file, missing=[])  # the turn waits for the words
                return
        self._complete(file)

    async def _write_down(self, file: File) -> None:
        """A voice note that the iPhone did not transcribe."""
        text = await voice.transcribe(self._store.path_of(file), self._engine.config.stt_model)
        present = self._store.file(file.id)
        if present is not None and text:
            self._store.set_transcript(present, text)
        if present is not None and present.missing is not None:
            self._complete(present)

    def _complete(self, file: File) -> None:
        self._store.update_file(self._store.file(file.id) or file, missing=None)
        message = self._message(file.message_id)
        if self._store.release(message.conversation_id):
            self._engine.wake(message.conversation_id)

    def set_preview(self, identifier: str, content: bytes) -> None:
        file = self._store.file(identifier)
        if file is None or file.deleted:
            raise Refused("not_found", "there is no such file")
        if len(content) > MAX_PREVIEW or not content.startswith((b"\xff\xd8", b"\x89PNG")):
            raise Refused("invalid", "a preview is a JPEG or a PNG of 1 MB at most")
        self._attachments.preview(identifier).write_bytes(content)

    def preview(self, identifier: str) -> Path:
        path = self._attachments.preview(self._file(identifier).id)
        if not path.exists():
            raise Refused("not_found", "this file has no preview")
        return path

    # ── blocks ──

    def answer_block(self, block_id: str, raw: dict[str, Any]) -> dict[str, Any]:
        """What the user did with a block. It reaches the agent at once, as a message, or with the next message."""
        block = self._store.block(block_id)
        message = self._store.message(block.message_id) if block else None
        if block is None or message is None:
            raise Refused("not_found", "there is no such block")
        if not block.open:
            raise Refused("conflict", "this block is closed")
        if block.type == "approval":
            return self._decide(block, message, blocks.answer(block.type, block.data, raw))
        if block.type == "secret":
            self._keep_secret(message, block.data["name"], raw.get("value"), block.data.get("kind", "variable"))
            answer = blocks.Answer({"saved": True}, prompts.SECRET_GIVEN.format(name=block.data["name"]))
            if any(other.open and other.type in blocks.WAKING for other in self._store.blocks(message.id)):
                answer = blocks.Answer(answer.state)  # the answer to that other block will wake the agent
        else:
            answer = blocks.answer(block.type, block.data, raw)
        heard = self._asking.answered(block_id, answer.words)
        with self._store.write():
            self._store.answer_block(block, answer.state, open=not answer.closes, told=heard)
            if answer.words and not heard:
                kind = "event" if block.type in ("secret", "phone") else "chat"
                self._store.receive(f"{block_id}-answer", message.conversation_id, answer.words, kind=kind,
                                    mission=self._store.is_mission(message))
        if answer.words and not heard:
            self._engine.wake(message.conversation_id)
        return self._view(message.id)

    def _decide(self, block: Block, message: Message, answer: blocks.Answer) -> dict[str, Any]:
        """Unlike the other answers, this one is never kept for later: it counts only while the agent waits for it."""
        heard = message.status == "running" and self._asking.decided(block, approved="approved" in answer.state)
        self._store.answer_block(block, answer.state if heard else block.state, open=False, told=True)
        if not heard:
            raise Refused("conflict", "nobody waits for this answer any more")
        return self._view(message.id)

    def _keep_secret(self, message: Message, name: str, value: object, kind: str) -> None:
        if not isinstance(value, str):
            raise Refused("invalid", "value: expected a text")
        if name in self._engine.vault.names:
            raise Refused("conflict", "replace existing secrets in Settings")
        self.set_secret(name, value=value, kind=kind)
        conversation = self._store.conversation(message.conversation_id)
        agent = self._store.agent(conversation.agent_id) if conversation else None
        if agent is not None and name not in agent.secrets:
            self._store.update_agent(agent.id, {"secrets": [*agent.secrets, name]})

    # ── agents ──

    def agent(self, identifier: str) -> dict[str, Any]:
        agent = self._existing_agent(identifier)
        return {**agent.view(), "instructions": self._engine.agents.instructions(agent)}

    def _existing_agent(self, identifier: str) -> Agent:
        return next(agent for agent in self._store.agents() if agent.id == self._agent(identifier))

    def add_agent(self, values: dict[str, Any]) -> dict[str, Any]:
        name = str(values.get("name") or "").strip()
        if not name:
            raise Refused("invalid", "name: an agent needs one")
        plain = unicodedata.normalize("NFKD", name).encode("ascii", "ignore").decode().lower()
        base = re.sub(r"[^a-z0-9]+", "-", plain).strip("-")[:40] or "agent"
        known = {agent.id for agent in self._store.agents()}
        names = (base, *(f"{base}-{number}" for number in range(2, 1000)))
        identifier = next(name for name in names if name not in known)
        neutral = bool(values.get("neutral"))
        self.check_agent({"instructions": "", **values} if neutral else values, reads=True, neutral=neutral)
        installed = self._engine.installed
        self._store.add_agent(identifier, name, values.get("backend") or (installed or ["claude"])[0], neutral)
        return self.change_agent(identifier, values)

    def change_agent(self, identifier: str, values: dict[str, Any]) -> dict[str, Any]:
        agent = self._existing_agent(identifier)
        if bool(values.get("neutral", agent.neutral)) != bool(agent.neutral):
            raise Refused("conflict", "neutral: an agent is made so, or not, for good")
        self.check_agent(values, reads=bool(agent.memory), neutral=bool(agent.neutral))
        values = dict(values)
        if "memory" in values:  # an older app only knows this one, for both
            values.setdefault("memory_write", values["memory"])
        instructions = values.pop("instructions", None)
        if instructions is not None:
            self._engine.agents.set_instructions(agent, instructions)
        if values:
            self._store.update_agent(identifier, values)
        return self.agent(identifier)

    def check_agent(self, values: dict[str, Any], *, reads: bool, neutral: bool = False) -> None:
        """Raises Refused for what an agent cannot be. `reads`: whether it has the general memory so far."""
        if "name" in values and not values["name"].strip():
            raise Refused("invalid", "name: it cannot be empty")
        if neutral and "instructions" in values and not (values["instructions"] or "").strip():
            raise Refused("invalid", "instructions: a neutral agent needs its first message")
        if "backend" in values and values["backend"] not in self._engine.backends:
            raise Refused("invalid", f"backend: unknown {values['backend']!r}")
        self.check_choice({"effort": values.get("effort")})
        if values.get("position", 0) < 0:
            raise Refused("invalid", "position: from 0")
        for name in values.get("models") or {}:
            if name not in self._engine.backends:
                raise Refused("invalid", f"models: unknown backend {name!r}")
        for name in values.get("mcp_servers") or []:
            if name not in self._engine.config.mcp_servers:
                raise Refused("invalid", f"mcp_servers: {name!r} is not in config.yaml")
        for name in values.get("skills") or []:
            if name not in self._engine.agents.all_skills():
                raise Refused("invalid", f"skills: there is no {name!r}")
        for name in values.get("secrets") or []:
            if name not in self._engine.vault.names:
                raise Refused("invalid", f"secrets: there is no {name!r}")
        if values.get("memory_write") and not values.get("memory", reads):
            raise Refused("invalid", "memory_write: an agent has to read the general memory to write in it")
        folder = values.get("folder")
        if folder is not None and not Path(folder).expanduser().is_dir():
            raise Refused("invalid", f"folder: {folder} is not a folder on the server")

    def check_deletion(self, identifier: str) -> Agent:
        """The agent, if it can be deleted now. Raises Refused."""
        agent = self._existing_agent(identifier)
        if not any(other.id != identifier and not other.neutral for other in self._store.agents()):
            raise Refused("conflict", "the last agent that is not neutral cannot be deleted")
        if self._engine.works(identifier):
            raise Refused("conflict", "this agent is at work")
        return agent

    def delete_agent(self, identifier: str) -> None:
        agent = self.check_deletion(identifier)
        self._store.delete_agent(identifier)
        self._engine.agents.remove(agent)

    async def backends(self) -> list[dict[str, Any]]:
        """The CLIs, with what the user can choose for each. Asking them takes a few seconds."""
        async def describe(name: str) -> dict[str, Any]:
            backend = self._engine.backends[name]
            view = {"name": name, "label": backend.label, "installed": name in self._engine.installed,
                    "withholds": list(backend.withholds), "efforts": list(EFFORTS), "accounts": list(backend.logins),
                    "providers": backend.has_providers}
            if not view["installed"]:
                return {**view, "version": "", "problem": "not_installed", "models": []}
            version, outdated, problem, models = await asyncio.gather(
                backend.version(), backend.version_problem(), backend.login_problem(), backend.models())
            return {**view, "version": version, "detail": outdated or problem,
                    "problem": "outdated" if outdated else "login" if problem else "",
                    "models": [{"id": model, "label": label, **backend.details.get(model, {})}
                               for model, label in backend.model_choices(models).items()]}

        return await asyncio.gather(*map(describe, self._engine.backends))

    def mcp_servers(self) -> list[dict[str, Any]]:
        """Those of config.yaml, and the CLIs that get them. The rest of their settings may hold a secret."""
        return [{"name": name, "backends": [backend for backend in self._engine.backends
                                            if server.backends is None or backend in server.backends]}
                for name, server in self._engine.config.mcp_servers.items()]

    def skills(self) -> list[dict[str, Any]]:
        return [{"name": one.name, "description": one.description} for one in skills(self._engine.agents.all_skills())]

    # ── secrets ──

    def secrets(self) -> list[dict[str, Any]]:
        """Their names and who has them, never their values."""
        agents = self._store.agents()
        return [{"name": name, "kind": self._engine.vault.kind(name),
                 "agents": [agent.id for agent in agents if name in agent.secrets]}
                for name in self._engine.vault.names]

    def set_secret(self, name: str, *, value: str | None = None, agents: list[str] | None = None,
                   kind: str = "variable") -> None:
        """A new value, or the agents that have it, or both."""
        chosen = {self._agent(identifier) for identifier in agents} if agents is not None else None
        try:
            if value is not None:
                self._engine.vault.set(name, value, kind)
        except ValueError as error:
            raise Refused("invalid", str(error)) from error
        if name not in self._engine.vault.names:
            raise Refused("not_found", "there is no such secret")
        if chosen is not None:
            for agent in self._store.agents():
                if (name in agent.secrets) != (agent.id in chosen):
                    others = [one for one in agent.secrets if one != name]
                    self._store.update_agent(agent.id, {"secrets": [*others, *([name] if agent.id in chosen else [])]})

    def delete_secret(self, name: str) -> None:
        self.set_secret(name, agents=[])
        self._engine.vault.remove(name)

    # ── conversations ──

    async def stop(self, conversation_id: str) -> None:
        """Stop its turn, what was to run again, and its sub-agents, even when its own answer is over. What still waited
        goes to the agent with the next message."""
        self._check_exists(conversation_id)
        those = self._with_sub_agents(conversation_id)
        for one in those:
            self._store.cancel_retries(one)
        await self._engine.stop(*those)

    async def _drop_sub_agents(self, conversation_id: str) -> None:
        """Those that nothing in the conversation asks for any more."""
        gone = [one.id for one in self._store.sub_agents(conversation_id)
                if one.launched_by and self._store.message(one.launched_by) is None]
        if gone:
            self._store.forget_reports(conversation_id, gone)  # first, or the end of one would tell of the others
            await self._engine.stop(*gone)
            for one in gone:
                await self.delete(one)
            self._store.forget_reports(conversation_id, gone)

    def _with_sub_agents(self, conversation_id: str) -> list[str]:
        return [conversation_id, *(one.id for one in self._store.sub_agents(conversation_id))]

    def read(self, conversation_id: str, position: int) -> None:
        self._check_exists(conversation_id)
        self._store.mark_read(conversation_id, position)

    def change_conversations(self, identifiers: list[str], values: dict[str, Any]) -> None:
        """Its title, pinned, locked, archived, its agent, and its backend, model and effort (null: the agent's).

        They count from the next turn on. A sub-agent is the agent of its chief: it is locked, archived and given to
        another agent with it."""
        for identifier in identifiers:
            self._check_exists(identifier)
            conversation = self._store.conversation(identifier)
            if "agent" in values and conversation is not None and conversation.chief is not None:
                raise Refused("invalid", "agent: a sub-agent is that of its chief")
        if "title" in values:
            title = " ".join(values["title"].split())[:TITLE_CHARS]
            if not title:
                raise Refused("invalid", "a title cannot be empty")
            values |= {"title": title, "titled": 1}
        if "agent" in values:
            # What was chosen for the other agent goes with it.
            agent = self._agent(values.pop("agent"))
            if self._existing_agent(agent).neutral:
                raise Refused("invalid", "agent: a neutral one only has the conversations that it began")
            values = {"backend": None, "effort": None, **values, "agent_id": agent}
        if "backend" in values:
            values = {"model": None, **values}  # a model belongs to its CLI
        self.check_choice(values)
        if values:
            shared: dict[str, Any] = {name: value for name, value in values.items()
                                      if name in ("agent_id", "locked", "archived")}
            followers = [one.id for identifier in identifiers for one in self._store.sub_agents(identifier)]
            with self._store.write():
                self._store.update_conversations(identifiers, values)
                if shared:
                    self._store.update_conversations([one for one in followers if one not in identifiers], shared)

    async def delete(self, conversation_id: str) -> None:
        """Erase it, with everything it holds, its sub-agents included. Nothing to do when it is already gone."""
        if self._store.conversation(conversation_id) is None:
            return
        for one in self._with_sub_agents(conversation_id):
            self._store.orphan_activities(one)  # first: a turn that is only stopped leaves its activity there
        while any(map(self._store.busy, self._with_sub_agents(conversation_id))):  # a message may arrive meanwhile
            await self._engine.stop(*self._with_sub_agents(conversation_id))
        for one in reversed(self._with_sub_agents(conversation_id)):  # the chief last: what a crash leaves has one
            files = [file.id for file in self._store.files_of(one)]
            self._store.delete_conversation(one)
            self._attachments.remove(files)
            self._engine.agents.forget(one)
        self._eraser.wake()

    # ── the server ──

    def devices(self) -> list[dict[str, Any]]:
        return [device.view() for device in self._store.devices()]

    def change_device(self, identifier: str, values: dict[str, Any]) -> dict[str, Any]:
        if self._store.device(identifier) is None:
            raise Refused("not_found", "there is no such device")
        if values:
            self._store.update_device(identifier, values)
        return next(device for device in self.devices() if device["id"] == identifier)

    def glance(self, device_id: str, token: str, environment: str) -> dict[str, Any]:
        """What the widgets of this device show. Apple tells them when that changes, if they have a token."""
        device = self._store.device(device_id)
        if device is None:
            raise Refused("unknown_device", "this device is not paired any more")
        shown = glance.glance(self._store, device)
        self._store.set_widgets(device_id, token, environment, glance.digest(shown))
        return shown

    def settings(self) -> dict[str, Any]:
        return self._store.settings()

    def check_settings(self, values: dict[str, Any]) -> None:
        days = values.get("archive_after_days")
        if days is not None and days < 1:
            raise Refused("invalid", "archive_after_days: at least 1, or null for never")
        for name, choices in values.get("model_choices", {}).items():
            if name not in self._engine.backends:
                raise Refused("invalid", f"model_choices: unknown backend {name!r}")
            for effort in (choices.effort, *choices.efforts.values()):
                self.check_choice({"effort": effort})

    def change_settings(self, values: dict[str, Any]) -> dict[str, Any]:
        self.check_settings(values)
        if "model_choices" in values:
            values = {**values, "model_choices": {name: asdict(one) for name, one in values["model_choices"].items()}}
        if values:
            self._store.change_settings(values)
        return self.settings()

    def set_activity(self, message_id: str, device_id: str, token: str) -> None:
        """Apple's token for the Live Activity that shows this answer. Nothing to do once it is over."""
        message = self._message(message_id)
        # The app starts it when it sends a message: the answer may not exist yet.
        self._store.set_activity(message.turn_id or message.id, device_id, token)

    # ── checks ──

    def _message(self, identifier: str) -> Message:
        message = self._store.message(identifier)
        if message is None:
            raise Refused("not_found", "there is no such message")
        return message

    def _view(self, message_id: str) -> dict[str, Any]:
        return self._store.view(self._message(message_id))

    def _check_exists(self, conversation_id: str) -> None:
        if self._store.conversation(conversation_id) is None:
            raise Refused("not_found", "there is no such conversation")

    def _check_idle(self, conversation_id: str) -> None:
        if self._store.busy(conversation_id):
            raise Refused("conflict", "this conversation is at work")

    def check_choice(self, values: dict[str, Any]) -> None:
        if values.get("backend") is not None:
            self._check_installed(values["backend"])
        if values.get("effort") is not None and values["effort"] not in EFFORTS:
            raise Refused("invalid", f"effort: expected one of {', '.join(EFFORTS)}")

    def _check_installed(self, backend: str) -> None:
        if backend not in self._engine.installed:
            raise Refused("invalid", f"{backend} is not installed or enabled")
