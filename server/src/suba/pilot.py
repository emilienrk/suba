"""What an agent may do to Suba itself in the place of the user, when they gave it that right.

What can be taken back is free. Everything else waits for the user's approval, each time: the server says what would be
done, from what is true at that moment, and does exactly that or nothing.

The rest has no way in here, approved or not: a locked or private conversation, a lock, the value of a secret, a device,
the login of a CLI, the export, the right to these very tools or to sub-agents, and the answer to an approval."""

import asyncio
import json
import re
import shlex
import unicodedata
from collections.abc import Awaitable, Callable
from dataclasses import asdict, dataclass, field
from datetime import datetime
from difflib import SequenceMatcher
from typing import Any

from . import prompts, shapes
from .admin import Admin
from .agents import LIMITS, MEMORY_LIMITS
from .asking import Asking, Changed
from .blocks import Approval, Change
from .config import McpServer
from .conversation import new_id
from .engine import Engine, Running
from .files import read_text
from .memory import without_nothing
from .service import Refused, Service
from .store import PAGE, RIGHTS, Agent, Conversation, Message, Store
from .visible import HIDDEN

THIS = "this"  # the conversation that the call comes from
_MOST_DELETED = 20  # at once: the user has to read their titles
_NAME_CHARS = 60
_LINE_CHARS = 200
_TEXT_CHARS = 4000
_MOST_VOICES = 60
_USAGE_WAIT_S = 10.0
_RIGHTS = tuple(right for right in RIGHTS if right not in ("suba", "delegate", "neutral", "suba_tools"))
_ALL = "all"  # what the user reads instead of a null list: all the MCP servers or skills, and those to come

Values = dict[str, Any]

# An agent that is made without a word on its rights has those that the app proposes: no terminal.
_NEW: Values = {
    "description": "", "instructions": "", "model": None, "effort": None, "folder": None, "voice": None,
    "terminal": False, "web": True, "memory": True, "memory_write": True, "own_memory": False, "phone": False,
    "autonomous": False, "secrets": [], "mcp_servers": None, "skills": None, "symbol": None, "color": None}
_NEVER = {
    "suba": "only the user gives or takes back the right to these tools, in the app: Réglages, Outils",
    "delegate": "only the user gives or takes back the right to sub-agents, in the app",
    "locked": "only the user locks a conversation, or takes its lock off",
    "value": "nobody but the user types a secret: ask for it with `show`, type secret",
}


@dataclass
class _Conversations:
    ids: list[str] = field(default_factory=list)
    query: str = ""
    title: str = ""
    pinned: bool = False
    archived: bool = False
    agent: str = ""
    backend: str | None = None
    model: str | None = None
    effort: str | None = None
    text: str = ""
    before: float | None = None
    why: str = ""


@dataclass
class _Files:
    ids: list[str] = field(default_factory=list)
    query: str = ""
    kind: str = ""
    folder: str | None = None
    from_folder: str = ""
    before: float | None = None
    why: str = ""


@dataclass
class _Agents:
    id: str = ""
    name: str = ""
    description: str = ""
    instructions: str = ""
    backend: str = ""
    model: str | None = None
    effort: str | None = None
    folder: str | None = None
    voice: str | None = None
    terminal: bool = False
    web: bool = True
    memory: bool = True
    memory_write: bool = True
    own_memory: bool = False
    phone: bool = False
    autonomous: bool = False
    secrets: list[str] = field(default_factory=list)
    mcp_servers: list[str] | None = None
    skills: list[str] | None = None
    symbol: str = ""
    color: str = ""
    position: int = 0
    why: str = ""


@dataclass
class _Memory:
    file: str = ""
    before: str = ""
    after: str = ""
    id: str = ""
    why: str = ""


@dataclass
class _Server:
    name: str = ""
    url: str = ""
    command: str = ""
    args: list[str] = field(default_factory=list)
    env: list[str] = field(default_factory=list)
    headers: list[str] = field(default_factory=list)
    backends: list[str] | None = None
    language: str = ""
    archive_after_days: int | None = None
    why: str = ""


@dataclass(frozen=True)
class _Call:
    """Where a call comes from, and what it gives."""
    tool: str
    turn: Running
    agent: Agent
    values: Values

    @property
    def only(self) -> str:
        """The agent whose conversations it may know of, or "" for all: the general memory opens those of the others."""
        return "" if self.agent.memory else self.agent.id


@dataclass(frozen=True)
class _Plan:
    """Something that waits for the user's approval, from what is true now."""
    shown: Approval
    do: Callable[[], Awaitable[str]]  # returns what the agent is told
    rests_on: object = None  # what else must not change meanwhile


class Pilot:
    def __init__(self, store: Store, engine: Engine, service: Service, admin: Admin, asking: Asking) -> None:
        self._store = store
        self._engine = engine
        self._service = service
        self._admin = admin
        self._asking = asking
        agent = ("name", "description", "instructions", "backend", "model", "effort", "folder", "voice", *_RIGHTS,
                 "secrets", "mcp_servers", "skills", "symbol", "color", "position")
        # Each tool with its shape, then each action with what it takes.
        self._actions: dict[str, tuple[Any, dict[str, tuple[Callable[[_Call], Awaitable[str]], tuple[str, ...]]]]] = {
            "conversations": (_Conversations, {
                "list": (self._list_conversations, ("query", "agent", "archived", "before")),
                "change": (self._change_conversations, ("ids", "title", "pinned", "archived", "agent", "backend",
                                                        "model", "effort")),
                "delete": (self._delete_conversations, ("ids",)),
                "write": (self._write, ("ids", "agent", "text")),
                "stop": (self._stop, ("ids",)),
                "resume": (self._resume, ("ids",))}),
            "files": (_Files, {
                "list": (self._list_files, ("query", "kind", "folder", "before")),
                "move": (self._move_files, ("ids", "from_folder", "folder"))}),
            "agents": (_Agents, {
                "list": (self._list_agents, ()),
                "get": (self._get_agent, ("id",)),
                "create": (self._create_agent, agent),
                "change": (self._change_agent, ("id", *agent)),
                "delete": (self._delete_agent, ("id",))}),
            "memory": (_Memory, {
                "list": (self._list_memory, ()),
                "change": (self._change_memory, ("file", "before", "after")),
                "undo": (self._undo_memory, ("id",))}),
            "server": (_Server, {
                "status": (self._status, ()), "check": (self._check, ()), "usage": (self._usage, ()),
                "engines": (self._engines, ()), "tools": (self._tools, ()), "voices": (self._voices, ("language",)),
                "secrets": (self._secrets, ()),
                "add_mcp_server": (self._add_mcp_server, ("name", "url", "command", "args", "env", "headers",
                                                          "backends")),
                "remove_mcp_server": (self._remove_mcp_server, ("name",)),
                "delete_secret": (self._delete_secret, ("name",)),
                "change_settings": (self._change_settings, ("archive_after_days",)),
                "update": (self._update, ())}),
        }

    async def call(self, turn: Running, agent: Agent, tool: str, arguments: dict[str, Any]) -> str:
        """Raises ValueError or Refused with what the agent has to correct."""
        kind, actions = self._actions[tool]
        arguments = dict(arguments)
        action = arguments.pop("action", None)
        if action not in actions:
            raise ValueError(f"unknown action {action!r} (known: {', '.join(actions)})")
        run, takes = actions[action]
        for name in _NEVER:
            if name in arguments:
                raise ValueError(f"{name}: {_NEVER[name]}")
        for name in arguments:
            if name not in (*takes, "why"):
                raise ValueError(f"{name}: not for {action}, which takes {', '.join(takes) or 'nothing'}")
        _check_visible(arguments)
        return await run(_Call(tool, turn, agent, shapes.changes(kind, arguments)))

    # ── approvals ──

    async def _approved(self, call: _Call, plan: Callable[[_Call], _Plan]) -> str:
        """Ask the user for what this plan does now, then make the plan again: it is only followed if it is the same."""
        first, answer_id = plan(call), call.turn.turn.id
        if not self._store.devices():
            raise ValueError(prompts.NOBODY_TO_APPROVE)
        shown = self._engine.vault.mask.inside(asdict(first.shown))
        for block in self._store.blocks(answer_id):
            if block.type == "approval" and block.open:
                raise ValueError("the user is already asked to approve something: wait for their answer first")
            if block.type == "approval" and block.state.get("refused") and {**block.data, "why": ""} == shown:
                raise ValueError(prompts.REFUSED)
        shown["why"] = _one_line(call.values.get("why", ""))[:_LINE_CHARS]

        async def work() -> str:
            agent = self._store.agent(call.agent.id)
            if agent is None or call.tool not in self._engine.agents.tools(agent):
                raise Changed("you do not have the right to these tools any more")
            try:
                now = plan(_Call(call.tool, call.turn, agent, call.values))
            except (ValueError, Refused) as error:
                raise Changed(str(error)) from error
            if (now.shown, now.rests_on) != (first.shown, first.rests_on):
                raise Changed("something in it was changed")
            try:
                return await now.do()  # nothing is awaited between this check and what it does
            except Refused as error:
                raise ValueError(str(error)) from error

        return await self._asking.approve(
            answer_id, call.turn.conversation_id, shown, work,
            lambda block_id: self._engine.notify("approval", answer_id, block_id))

    # ── conversations ──

    def _conversation(self, call: _Call, identifier: str, *, other: bool = False) -> Conversation:
        """`other`: not the one of the call. What an agent may not know of does not exist for it."""
        here = call.turn.conversation_id
        if other and identifier in (THIS, here):
            raise ValueError("not for the conversation that you are in: only the user can do that")
        found = self._store.visible(here if identifier == THIS else identifier, call.agent)
        if found is None:
            raise ValueError(f"there is no conversation {identifier!r}")
        return found

    def _those(self, call: _Call, *, other: bool = False) -> list[Conversation]:
        if not call.values.get("ids"):
            raise ValueError(f"ids: give those of the conversations, from list, or {THIS!r}")
        return [self._conversation(call, identifier, other=other) for identifier in dict.fromkeys(call.values["ids"])]

    def _the_one(self, call: _Call) -> Conversation:
        conversation, *more = self._those(call, other=True)
        if more:
            raise ValueError("ids: one conversation at a time")
        return conversation

    async def _list_conversations(self, call: _Call) -> str:
        values, wanted = call.values, call.values.get("agent", "")
        if call.only and wanted not in ("", call.only):
            raise ValueError("the general memory is closed to you, and so are the conversations of the other agents")
        found = self._store.list_conversations(
            PAGE, title=values.get("query", ""), agent=wanted or call.only, archived=values.get("archived", False),
            before=values.get("before"))
        lines = ["id | title | agent | last activity | state"]
        for one in found:
            states = {"this one": one.id == call.turn.conversation_id, "pinned": one.pinned,
                      f"from {one.origin}": one.origin != "app", "at work": self._store.busy(one.id),
                      "unread": self._store.view(one)["unread"]}
            lines.append(" | ".join((one.id, one.title, one.agent_id, self._date(one.active_at),
                                     ", ".join(state for state, isit in states.items() if isit))))
        if len(found) == PAGE:
            lines.append(f"There may be more: list again with before: {found[-1].active_at!r}")
        return "\n".join(lines) if found else "No conversation."

    async def _change_conversations(self, call: _Call) -> str:
        values = {name: value for name, value in call.values.items() if name not in ("ids", "why")}
        if not values:
            raise ValueError("give what changes: title, pinned, archived, agent, backend, model or effort")
        if values.get("model") is not None:
            if not values.get("backend"):
                raise ValueError("model: give its backend too")
            await self._check_model(values["backend"], values["model"])
        ids = [one.id for one in self._those(call)]  # after the wait: one of them may have been locked meanwhile
        if "title" in values and len(ids) > 1:
            raise ValueError("title: one conversation at a time")
        self._service.change_conversations(ids, values)
        return f"Done, for {len(ids)} conversations." if len(ids) > 1 else "Done."

    def _described(self, conversation: Conversation) -> dict[str, Any]:
        """More than a title, which an agent may have changed."""
        return {"id": conversation.id, "title": _visible(conversation.title), "agent": conversation.agent_id,
                "messages": self._store.count_messages(conversation.id), "active_at": conversation.active_at}

    async def _delete_conversations(self, call: _Call) -> str:
        def plan(call: _Call) -> _Plan:
            those = self._those(call, other=True)
            if len(those) > _MOST_DELETED:
                raise ValueError(f"ids: {_MOST_DELETED} at most at once, for the user has to read their titles")
            for one in those:
                if self._store.busy(one.id):
                    raise ValueError(f"{one.id} is at work: stop it first, or leave it")

            async def do() -> str:
                for one in those:
                    await self._service.delete(one.id)
                return f"Approved: {len(those)} conversations deleted." if len(those) > 1 else "Approved: deleted."

            return _Plan(Approval("delete_conversations", conversations=[self._described(one) for one in those],
                                  deletes=True), do)

        return await self._approved(call, plan)

    async def _write(self, call: _Call) -> str:
        """In the user's place: the message says who wrote it."""
        text = call.values.get("text", "").strip()
        if not text or len(text) > _TEXT_CHARS:
            raise ValueError(f"text: from 1 to {_TEXT_CHARS} characters")
        if bool(call.values.get("ids")) == bool(call.values.get("agent")):
            raise ValueError("give either the id of a conversation in ids, or an agent, to open a new one with it")

        def plan(call: _Call) -> _Plan:
            conversation = self._the_one(call) if call.values.get("ids") else None
            agent = self._agent(conversation.agent_id if conversation else call.values["agent"])
            if agent.neutral:  # it would have to be told who writes
                raise ValueError(f"{agent.id} is neutral: only the user writes to it")

            async def do() -> str:
                identifier = conversation.id if conversation else new_id()
                self._service.send(identifier, new_id(), text, agent=agent.id,
                                   shared=prompts.WRITTEN_BY.format(name=call.agent.name))
                return (f"Approved: sent in the conversation {identifier}. {agent.id} answers there, not here, and the "
                        "user reads it in the app.")

            shown = Approval("open", _visible(agent.name), agent.id)
            if conversation is not None:
                shown = Approval("write", _visible(conversation.title), agent.id,
                                 [Change("to", None, _visible(agent.name))])
            shown.changes.append(Change("text", None, text))
            return _Plan(shown, do, conversation and conversation.id)

        return await self._approved(call, plan)

    async def _stop(self, call: _Call) -> str:
        def plan(call: _Call) -> _Plan:
            one = self._the_one(call)
            if not self._store.busy(one.id):
                raise ValueError("nothing is at work in this conversation")

            async def do() -> str:
                await self._service.stop(one.id)
                return "Approved: stopped."

            return _Plan(Approval("stop", _visible(one.title), one.agent_id), do, one.id)

        return await self._approved(call, plan)

    async def _resume(self, call: _Call) -> str:
        def plan(call: _Call) -> _Plan:
            one = self._the_one(call)
            last: Message | None = self._store.last_answer(one.id)
            if last is None or last.status not in ("failed", "stopped", "interrupted"):
                raise ValueError("the last answer of this conversation did not fail and was not cut")

            async def do() -> str:
                (self._service.retry if last.status == "failed" else self._service.resume)(last.id)
                return "Approved: its agent is at work again."

            return _Plan(Approval("resume", _visible(one.title), one.agent_id), do, (one.id, last.id, last.status))

        return await self._approved(call, plan)

    # ── files ──

    async def _list_files(self, call: _Call) -> str:
        values = call.values
        found = self._service.files(values.get("query", ""), values.get("kind", ""), values.get("before"),
                                    values.get("folder") or "", call.only)
        lines = ["id | name | kind | bytes | folder | date | conversation"]
        for one in found["files"]:
            file = self._store.file(one["id"])
            path = f" | {self._store.path_of(file)}" if file and call.agent.terminal else ""
            lines.append(" | ".join((one["id"], one["name"], one["kind"], str(one["size"]), one["folder"] or "",
                                     self._date(one["created_at"]), one["conversation"])) + path)
        if len(found["files"]) == PAGE:
            lines.append(f"There may be more: list again with before: {found['files'][-1]['created_at']!r}")
        folders = ", ".join(f"{one['name']} ({one['files']})" for one in found["folders"]) or "none"
        return "\n".join((*(lines if found["files"] else ["No file."]), f"All the folders: {folders}"))

    async def _move_files(self, call: _Call) -> str:
        """A folder that is renamed is only its files that move."""
        ids, source = call.values.get("ids") or [], call.values.get("from_folder", "")
        if "folder" not in call.values:
            raise ValueError("folder: where they go, or null to take them out of theirs")
        if bool(ids) == bool(source):
            raise ValueError("give either the ids of files, or from_folder for all those of a folder")
        if source and source == " ".join((call.values["folder"] or "").split()):
            raise ValueError("folder: they are already there")
        for identifier in ids:
            file = self._store.file(identifier)
            message = self._store.message(file.message_id) if file else None
            if message is None or self._store.visible(message.conversation_id, call.agent) is None:
                raise ValueError(f"there is no file {identifier!r}")
        moved = 0
        while True:
            if source:
                ids = [one["id"] for one in self._service.files("", "", None, source, call.only)["files"]]
            self._service.change_files(ids, {"folder": call.values["folder"]})
            moved += len(ids)
            if not source or not ids:
                break
        if not moved:
            raise ValueError(f"there is no folder {source!r}")
        return f"Done: {moved} files." if moved > 1 else "Done."

    # ── agents ──

    def _agent(self, identifier: str) -> Agent:
        agent = self._store.agent(identifier)
        if agent is None:
            raise ValueError(f"there is no agent {identifier!r} (known: "
                             f"{', '.join(one.id for one in self._store.agents())})")
        return agent

    def _card(self, agent: Agent) -> Values:
        """All that can be chosen for an agent, by the names that the tool takes."""
        return {
            "name": agent.name, "description": agent.description,
            "instructions": self._engine.agents.instructions(agent).strip(), "backend": agent.backend,
            "model": agent.models.get(agent.backend), "effort": agent.effort, "folder": agent.folder,
            "voice": agent.voice, **{right: bool(getattr(agent, right)) for right in _RIGHTS},
            "memory_write": agent.writes_memory, "secrets": sorted(agent.secrets),
            "mcp_servers": _sorted(agent.mcp_servers), "skills": _sorted(agent.skills),
            "symbol": agent.avatar.get("symbol"), "color": agent.avatar.get("color"),
            "position": [one.id for one in self._store.agents()].index(agent.id)}

    async def _list_agents(self, call: _Call) -> str:
        lines = ["id | name | what it is for | engine | rights"]
        for agent in self._store.agents():
            rights = [right for right in _RIGHTS if self._card(agent)[right]
                      and (not agent.neutral or right in ("terminal", "web"))]
            rights += ["neutral: its instructions are the first message of each of its conversations"] * agent.neutral
            engine = " ".join(part for part in (agent.backend, agent.models.get(agent.backend), agent.effort) if part)
            lines.append(" | ".join((agent.id + (" (you)" if agent.id == call.agent.id else ""), agent.name,
                                     agent.description, engine, ", ".join(rights))))
        return "\n".join(lines) + "\nThe first one that is not neutral answers when the user chooses none."

    async def _get_agent(self, call: _Call) -> str:
        return _json(self._card(self._agent(call.values.get("id", ""))))

    async def _chosen(self, call: _Call, backend: str) -> Values:
        """The values given for an agent, clean, and checked as far as only the CLIs know."""
        values = {name: value for name, value in call.values.items() if name not in ("id", "why")}
        for name, limit in (("name", _NAME_CHARS), ("description", _LINE_CHARS)):
            if name in values:
                values[name] = _one_line(values[name])
                if len(values[name]) > limit:
                    raise ValueError(f"{name}: {limit} characters at most")
        if "instructions" in values:
            values["instructions"] = values["instructions"].strip()
            if len(values["instructions"]) > LIMITS["SOUL.md"]:
                raise ValueError(f"instructions: {LIMITS['SOUL.md']} characters at most")
        for name in ("secrets", "mcp_servers", "skills"):
            if name in values:
                values[name] = _sorted(values[name])
        for name, pattern in (("symbol", r"[a-z0-9.]{1,60}"), ("color", r"#[0-9a-f]{6}")):
            if name in values and not re.fullmatch(pattern, values[name]):
                raise ValueError(f"{name}: expected something like {'star.fill' if name == 'symbol' else '#0f766e'}")
        backend = values.get("backend", backend)
        if backend not in self._engine.installed:
            raise ValueError(f"backend: {backend!r} is not installed (installed: {', '.join(self._engine.installed)})")
        if values.get("model") is not None:
            await self._check_model(backend, values["model"])
        if values.get("voice") is not None and values["voice"] not in [one["id"] for one in await self._admin.voices()]:
            raise ValueError(f"voice: there is no {values['voice']!r}, see `server`, voices")
        return values

    async def _check_model(self, backend: str, model: str) -> None:
        if backend not in self._engine.installed:
            raise ValueError(f"backend: {backend!r} is not installed (installed: {', '.join(self._engine.installed)})")
        if not await self._engine.backends[backend].knows_model(model):
            raise ValueError(f"model: {backend} has no {model!r}, see `server`, engines")

    def _stored(self, card: Values, changed: Values, models: dict[str, str], avatar: Values) -> Values:
        """These changes as the service takes them. `card` is all that the agent will be."""
        values = {name: value for name, value in changed.items() if name not in ("model", "symbol", "color")}
        if "model" in changed or "backend" in changed:
            others = {name: model for name, model in models.items() if name != card["backend"]}
            values["models"] = others | ({card["backend"]: card["model"]} if card["model"] else {})
        if "symbol" in changed or "color" in changed:
            values["avatar"] = avatar | {name: card[name] for name in ("symbol", "color") if card[name]}
        if "memory" in changed:  # alone, it would set the other one too
            values["memory_write"] = card["memory_write"]
        return values

    async def _create_agent(self, call: _Call) -> str:
        default = self._store.agents()[0].backend
        given = await self._chosen(call, default)
        if not given.get("name"):
            raise ValueError("name: an agent needs one")
        card = {"backend": default, **_NEW, "memory_write": given.get("memory", True), **given}
        if "position" in card:
            card["position"] = min(card["position"], len(self._store.agents()))

        def plan(call: _Call) -> _Plan:
            values = self._stored(card, card, {}, {})
            if not card["instructions"]:
                del values["instructions"]  # it gets those of the server
            self._service.check_agent(values, reads=True)

            async def do() -> str:
                return f"Approved: the agent {self._service.add_agent(values)['id']} exists."

            shown = {name: value for name, value in card.items() if value not in (None, "", []) and name != "name"}
            if self._service.mcp_servers():
                shown["mcp_servers"] = card["mcp_servers"]
            if card["terminal"] and self._service.skills():
                shown["skills"] = card["skills"]
            return _Plan(Approval("create_agent", card["name"], None, _differences({}, shown)), do)

        return await self._approved(call, plan)

    async def _change_agent(self, call: _Call) -> str:
        agent = self._agent(call.values.get("id", ""))
        given = await self._chosen(call, agent.backend)

        def plan(call: _Call) -> _Plan:
            agent = self._agent(call.values["id"])
            before = self._card(agent)
            after = {**before, **given}
            after["position"] = min(after["position"], len(self._store.agents()) - 1)
            if after["backend"] != before["backend"] and "model" not in given:
                after["model"] = None  # a model belongs to its CLI
            if "memory" in given and "memory_write" not in given:
                after["memory_write"] = given["memory"]
            changed = {name: value for name, value in after.items() if value != before[name]}
            if not changed:
                raise ValueError("nothing changes: this agent is already so")
            values = self._stored(after, changed, agent.models, agent.avatar)
            self._service.check_agent(values, reads=bool(agent.memory), neutral=bool(agent.neutral))

            async def do() -> str:
                self._service.change_agent(agent.id, values)
                return "Approved: changed. It counts from the next turn on."

            former = {name: before[name] for name in changed}
            return _Plan(Approval("change_agent", _visible(agent.name), agent.id, _differences(former, changed)), do,
                         former)

        return await self._approved(call, plan)

    async def _delete_agent(self, call: _Call) -> str:
        identifier = self._agent(call.values.get("id", "")).id
        if identifier == call.agent.id:
            raise ValueError("you cannot delete yourself: only the user can, in the app")

        def plan(call: _Call) -> _Plan:
            agent = self._service.check_deletion(identifier)
            heir = next(one for one in self._store.agents() if one.id != identifier and not one.neutral)

            async def do() -> str:
                self._service.delete_agent(identifier)
                return f"Approved: deleted. {heir.id} has its conversations and its tasks."

            return _Plan(Approval("delete_agent", _visible(agent.name), identifier,
                                  [Change("heir", None, _visible(heir.name))], deletes=True), do, self._card(agent))

        return await self._approved(call, plan)

    # ── memory ──

    def _owners(self, agent: Agent) -> list[str | None]:
        """Whose memories it may know of: None for the general one."""
        return [*([None] if agent.memory else []), *([agent.id] if agent.has_own_memory else [])]

    async def _list_memory(self, call: _Call) -> str:
        files = self._engine.agents.readable(call.agent)
        if not files:
            raise ValueError("the general memory is closed to you, and you have none of your own")
        parts = []
        for name, path in files.items():
            text = read_text(path) or ""
            parts.append(f"# {name}, {len(text)} of {LIMITS[name]} characters\n\n{text.strip()}")
        changes = [change for owner in self._owners(call.agent) for change in self._store.memory_changes(owner, "done")]
        lines = [f"{one.id} | {one.date} | {one.file} | {' / '.join(one.before.splitlines()) or '(nothing)'} → "
                 f"{one.after or '(nothing)'}" for one in changes[:PAGE]]
        parts.append("# What the server changed, the latest first\n\n" + ("\n".join(lines) or "Nothing."))
        return "\n\n".join(parts)

    async def _change_memory(self, call: _Call) -> str:
        """One fact at a time: one line that replaces another."""
        name = call.values.get("file", "")
        former, fact = (call.values.get(key, "").strip() for key in ("before", "after"))
        if len(former.splitlines()) > 1 or len(fact.splitlines()) > 1 or former == fact:
            raise ValueError("before: the line to replace, or nothing to add one. after: the new line, or nothing to "
                             "remove it")

        def plan(call: _Call) -> _Plan:
            files = self._engine.agents.readable(call.agent)
            if name not in files:
                raise ValueError(f"file: expected one of {', '.join(files) or 'none: no memory is open to you'}")
            text = read_text(files[name]) or ""
            lines = without_nothing(text).splitlines()
            found = [number for number, line in enumerate(lines) if line.strip() == former] if former else []
            if former and len(found) != 1:
                raise ValueError(f"before: {len(found)} lines of {name} are exactly this one, see list")
            at = found[0] if found else len(lines)
            updated = "\n".join([*lines[:at], *([fact] if fact else []), *lines[at + len(found):]])
            owner = None if name in MEMORY_LIMITS else call.agent.id
            self._admin.check_memory(name, updated, owner)

            async def do() -> str:
                self._admin.change_memory(name, updated, owner)
                return f"Approved: {name} is changed."

            return _Plan(Approval("change_memory", name, owner, [Change("fact", former or None, fact or None)],
                                  deletes=not fact), do, text)

        return await self._approved(call, plan)

    async def _undo_memory(self, call: _Call) -> str:
        def plan(call: _Call) -> _Plan:
            done = [one for owner in self._owners(call.agent) for one in self._store.memory_changes(owner, "done")]
            change = next((one for one in done if one.id == call.values.get("id")), None)
            if change is None:
                raise ValueError("id: there is no such change, see list")

            async def do() -> str:
                self._admin.undo_memory(change.id)
                return f"Approved: {change.file} is as it was before."

            return _Plan(Approval("undo_memory", change.file, change.agent_id,
                                  [Change("fact", change.after or None, change.before or None)],
                                  deletes=not change.before), do, change.id)

        return await self._approved(call, plan)

    # ── the server ──

    async def _status(self, call: _Call) -> str:
        settings = {"archive_after_days": self._service.settings()["archive_after_days"]}  # the only one it can change
        return _json({**self._admin.status(), "settings": settings})

    async def _check(self, call: _Call) -> str:
        return "\n".join(f"{one['level']}: {one['text']}" for one in await self._admin.checks())

    async def _usage(self, call: _Call) -> str:
        view, waited = self._admin.usage(), 0.0
        while view["refreshing"] and waited < _USAGE_WAIT_S:
            await asyncio.sleep(0.2)
            view, waited = self._admin.usage(), waited + 0.2
        lines = []
        for one in view["backends"]:
            windows = [f"{window['label']}: {window['used']} % used"
                       + (f", until {self._date(window['resets_at'])}" if window["resets_at"] else "")
                       for window in one["windows"]]
            said = f", said on {self._date(one['at'])}" if one["at"] else ""
            lines.append(f"{one['label']}{said}: {'; '.join(windows) or 'not known'}")
        return "\n".join(lines) or "No engine is installed."

    async def _engines(self, call: _Call) -> str:
        return _json([{**{key: one[key] for key in ("name", "label", "version", "problem", "efforts")},
                       "models": [model["id"] for model in one["models"]]}
                      for one in await self._service.backends() if one["installed"]])

    async def _tools(self, call: _Call) -> str:
        return _json({"mcp_servers": self._service.mcp_servers(), "skills": self._service.skills()})

    async def _voices(self, call: _Call) -> str:
        language = call.values.get("language", "")
        found = [one for one in await self._admin.voices() if one["language"].lower().startswith(language.lower())]
        if len(found) > _MOST_VOICES:
            raise ValueError(f"language: {len(found)} voices, give one such as fr or fr-FR")
        return "\n".join(f"{one['id']} | {one['name']}" for one in found) or "No voice."

    async def _secrets(self, call: _Call) -> str:
        return "\n".join(f"{one['name']}: {', '.join(one['agents']) or 'no agent'}"
                         for one in self._service.secrets()) or "No secret."

    async def _delete_secret(self, call: _Call) -> str:
        def plan(call: _Call) -> _Plan:
            secret = next((one for one in self._service.secrets() if one["name"] == call.values.get("name")), None)
            if secret is None:
                raise ValueError(f"name: there is no secret {call.values.get('name')!r}, see secrets")
            users = [_visible(self._agent(identifier).name) for identifier in secret["agents"]]

            async def do() -> str:
                self._service.delete_secret(secret["name"])
                return "Approved: deleted."

            changes = [Change("agents", users, [])] if users else []
            return _Plan(Approval("delete_secret", secret["name"], changes=changes, deletes=True), do)

        return await self._approved(call, plan)

    async def _add_mcp_server(self, call: _Call) -> str:
        values = call.values
        if HIDDEN in json.dumps(values, ensure_ascii=False):
            raise ValueError("write ${NAME} in the place of a secret, never its value")
        server = McpServer(
            values.get("command") or None, values.get("args", []), _pairs("env", values.get("env", []), "="),
            values.get("url") or None, _pairs("headers", values.get("headers", []), ":"),
            values.get("backends") or None)
        if (server.url and (server.args or server.env)) or (server.command and server.headers):
            raise ValueError("args and env go with a command, and headers with a url")
        name = values.get("name", "")

        def plan(call: _Call) -> _Plan:
            self._admin.check_new_mcp_server(name, server)

            async def do() -> str:
                self._admin.add_mcp_server(name, server)
                return f"Approved: {name} is there from the next turn on, for the agents that have every MCP server."

            # Whole, as it will be used: a command is code that will run on the server.
            line = shlex.join([server.command, *server.args]) if server.command else None
            shown = {"url": server.url, "command": line,
                     "env": "\n".join(f"{key}={value}" for key, value in server.env.items()),
                     "headers": "\n".join(f"{key}: {value}" for key, value in server.headers.items()),
                     "backends": server.backends,
                     "agents": [_visible(agent.name) for agent in self._store.agents() if agent.mcp_servers is None]}
            return _Plan(Approval("add_mcp_server", name, changes=[
                Change(field, None, value) for field, value in shown.items() if value]), do)

        return await self._approved(call, plan)

    async def _remove_mcp_server(self, call: _Call) -> str:
        name = call.values.get("name", "")

        def plan(call: _Call) -> _Plan:
            self._admin.check_added_mcp_server(name)
            users = [_visible(agent.name) for agent in self._store.agents()
                     if agent.mcp_servers is None or name in agent.mcp_servers]

            async def do() -> str:
                self._admin.remove_mcp_server(name)
                return "Approved: removed."

            changes = [Change("agents", users, [])] if users else []
            return _Plan(Approval("remove_mcp_server", name, changes=changes, deletes=True), do)

        return await self._approved(call, plan)

    async def _change_settings(self, call: _Call) -> str:
        if "archive_after_days" not in call.values:
            raise ValueError("archive_after_days: a number of days, or null for never")
        values = {"archive_after_days": call.values["archive_after_days"]}

        def plan(call: _Call) -> _Plan:
            self._service.check_settings(values)
            before = {name: self._service.settings()[name] for name in values}
            if before == values:
                raise ValueError("nothing changes: it is already so")

            async def do() -> str:
                self._service.change_settings(values)
                return "Approved: changed."

            return _Plan(Approval("change_settings", changes=_differences(before, values)), do)

        return await self._approved(call, plan)

    async def _update(self, call: _Call) -> str:
        def plan(call: _Call) -> _Plan:
            status = self._admin.status()
            if status["update"]["running"]:
                raise ValueError("an update is already running")

            async def do() -> str:
                self._admin.update()
                return "Approved: it begins once the agents have finished, you included. The server may then restart."

            return _Plan(Approval("update", changes=[Change("version", status["version"], None)]), do)

        return await self._approved(call, plan)

    def _date(self, at: float) -> str:
        return f"{datetime.fromtimestamp(at, self._engine.config.tz):%Y-%m-%d %H:%M}"


def _differences(before: Values, after: Values) -> list[Change]:
    """One for each value, the rights together: that is what the user reads."""
    changes = []
    for name, value in after.items():
        if name in _RIGHTS:
            continue
        former = before.get(name)
        if name == "instructions" and former:
            former, value = _different_lines(former, value)
        elif name in ("mcp_servers", "skills"):
            former = _ALL if name in before and former is None else former
            value = _ALL if value is None else value
        changes.append(Change(name, former, value))
    if set(after) & set(_RIGHTS):
        had, has = ([right for right in _RIGHTS if card.get(right)] for card in (before, after))
        changes.append(Change("rights", had if before else None, has))
    return changes


def _different_lines(before: str, after: str) -> tuple[str, str]:
    old, new = before.splitlines(), after.splitlines()
    removed: list[str] = []
    added: list[str] = []
    for kind, start, end, first, last in SequenceMatcher(None, old, new, autojunk=False).get_opcodes():
        if kind != "equal":
            removed += old[start:end]
            added += new[first:last]
    return "\n".join(removed), "\n".join(added)


def _is_hidden(char: str) -> bool:
    """Nobody sees it, or it changes the order of what is seen. The joiners make emojis."""
    return ((unicodedata.category(char) in ("Cc", "Cf", "Co", "Cs", "Zl", "Zp") and char not in "\n\t\u200c\u200d")
            or "\U000e0100" <= char <= "\U000e01ef")


def _check_visible(value: Any) -> None:
    """The user must see all that they approve."""
    if isinstance(value, str) and (hidden := next(filter(_is_hidden, value), None)):
        raise ValueError(f"a text holds a character that cannot be seen, U+{ord(hidden):04X}: take it out")
    for item in value.values() if isinstance(value, dict) else value if isinstance(value, list) else ():
        _check_visible(item)


def _visible(text: str) -> str:
    return "".join(char for char in text if not _is_hidden(char))


def _pairs(field: str, lines: list[str], separator: str) -> dict[str, str]:
    pairs = {}
    for line in lines:
        key, found, value = line.partition(separator)
        if not found or not key.strip() or "\n" in line:
            raise ValueError(f"{field}: expected lines such as NAME{separator}value, not {line!r}")
        pairs[key.strip()] = value.strip()
    return pairs


def _one_line(text: str) -> str:
    return " ".join(text.split())


def _sorted(names: list[str] | None) -> list[str] | None:
    return None if names is None else sorted(set(names))


def _json(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False)
