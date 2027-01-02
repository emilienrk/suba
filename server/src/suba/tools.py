"""What the agents ask through our MCP server. The errors go back to them, in words."""

from datetime import datetime
from pathlib import Path
from typing import Any

from . import blocks, context, prompts
from .agents import PILOT
from .asking import Asking
from .attachments import Attachments, FileProblem
from .cron import date
from .delegation import Delegation
from .engine import Engine, Running
from .pilot import Pilot
from .scheduler import Scheduler
from .service import Refused, Service
from .store import Agent, Store, Task
from .task_runs import hear_done

_TURNS_KEPT = 20  # more than can work at once


class Tools:
    def __init__(self, store: Store, engine: Engine, service: Service, asking: Asking,
                 attachments: Attachments, scheduler: Scheduler | None = None, pilot: Pilot | None = None,
                 delegation: Delegation | None = None) -> None:
        """Without the last three, for a conversation that is not kept."""
        self._scheduler = scheduler
        self._pilot = pilot
        self._delegation = delegation
        self._store = store
        self._engine = engine
        self._service = service
        self._asking = asking
        self._attachments = attachments
        self._made: dict[str, list[str]] = {}  # by turn, the tasks with a date whose place it did not choose

    async def call(self, agent_id: str, turn_id: str, name: str, arguments: dict[str, Any]) -> str:
        """Raises ValueError with what the agent did wrong."""
        turn = self._engine.turn_of(agent_id, turn_id)
        agent = self._store.agent(agent_id)
        # The list was given to the MCP server when it started: a right may have been withdrawn since.
        if agent is None or name not in self._engine.agents.tools(agent):
            raise ValueError(f"unknown tool {name!r}")
        arguments = self._engine.vault.mask.inside(arguments)
        try:
            if name in PILOT and self._pilot is not None:
                return self._engine.vault.mask(await self._pilot.call(turn, agent, name, arguments))
            if name == "delegate" and self._delegation is not None:
                return await self._delegation.call(turn, agent, arguments)
            handler = {"show": self._show, "ask_user": self._ask_user, "iphone": self._iphone, "send": self._send,
                       "history": self._history, "task": self._task}[name]
            return await handler(turn, agent, arguments)
        except (FileProblem, Refused) as error:
            raise ValueError(str(error)) from error

    async def _show(self, turn: Running, agent: Agent, arguments: dict[str, Any]) -> str:
        kind = str(arguments.pop("type", ""))
        if kind not in blocks.SHOWN:
            raise ValueError(f"unknown type {kind!r} (known: {', '.join(blocks.SHOWN)})")
        data = blocks.check(kind, arguments)
        if kind == "secret" and self._scheduler is None:
            raise ValueError("this conversation is private: it has no secrets")
        if kind == "secret" and agent.neutral:
            raise ValueError("you are not given any secret")
        if kind == "secret" and not self._engine.vault.accepts(data["name"]):
            raise ValueError(f"{data['name']!r} cannot be the name of a secret: use capital letters, digits and _")
        if kind == "secret" and data["name"] in self._engine.vault.names:
            raise ValueError("this secret already exists: ask the user to manage its access in Settings")
        if kind == "album" and not agent.terminal:
            raise ValueError("without a terminal, you cannot send files")
        if kind == "album":
            files = [await self._attachments.take(Path(file)) for file in data["files"]]
            self._store.add_files(turn.turn.id, files)
            data["files"] = [file.id for file in files]
        self._store.add_block(turn.turn.id, kind, data)
        return {"checklist": "Shown. What the user checks comes with their next message.",
                "secret": "Shown. The secret will be in your environment at your next turn: finish this one.",
                "buttons": "Shown under your final answer. Write it now, with all that they need to choose: what you "
                           "wrote before is folded away. Their choice comes as their next message.",
                "form": "Shown under your final answer. Write it now: what you wrote before is folded away. Their "
                        "answers come as their next message."}.get(kind, "Shown.")

    async def _ask_user(self, turn: Running, agent: Agent, arguments: dict[str, Any]) -> str:
        return await self._wait(turn, "question", blocks.check("question", arguments))

    async def _iphone(self, turn: Running, agent: Agent, arguments: dict[str, Any]) -> str:
        data = blocks.check("phone", arguments)
        if not self._store.devices():
            return prompts.NO_PHONE
        return await self._wait(turn, "phone", data)

    async def _wait(self, turn: Running, kind: str, data: dict[str, Any]) -> str:
        return await self._asking.ask(turn.turn.id, turn.conversation_id, kind, data,
                                      lambda block_id: self._engine.notify(kind, turn.turn.id, block_id))

    async def _send(self, turn: Running, agent: Agent, arguments: dict[str, Any]) -> str:
        text, file = str(arguments.get("text") or "").strip(), arguments.get("file")
        if not (text or file):
            raise ValueError("give a text or a file")
        files = [await self._attachments.take(Path(str(file)))] if file else []
        answer = self._store.message(turn.turn.id)
        assert answer is not None
        self._store.say(answer, text, files)
        return "Sent."

    async def _task(self, turn: Running, agent: Agent, arguments: dict[str, Any]) -> str:
        assert self._scheduler is not None  # the tool is only for the conversations that are kept
        action = arguments.get("action")
        flags = {key: arguments[key] for key in ("ring", "own") if arguments.get(key) is not None}
        words = ("name", "schedule", "prompt", "command", "text", "runs")
        given: dict[str, Any] = {key: str(arguments[key]) for key in words if arguments.get(key)}
        other = arguments.get("agent")
        if other is not None and self._store.agent(str(other)) is None:
            known = ", ".join(one.id for one in self._store.agents())
            raise ValueError(f"there is no agent {other!r} (known: {known})")
        for key, value in flags.items():
            if not isinstance(value, bool):
                raise ValueError(f"{key}: expected true or false")
        if given.get("command") and not agent.terminal:
            raise ValueError("without a terminal, you cannot run commands: give a prompt or a text")
        if action == "list":
            return "\n".join(f"{task.id}: {task.name} ({task.schedule}"
                             f"{'' if task.once or task.runs == 'apart' else f', {task.runs}'}"
                             f"{', own conversation' if task.once and task.own else ''}"
                             f"{_state(task)})\n  {_content(task)}"
                             for task in self._store.tasks()) or "No task."
        if action == "create":
            once = date(given.get("schedule", "")) is not None
            here = self._store.conversation(turn.conversation_id)
            home = (here and here.chief) or turn.conversation_id  # the user does not see those of the sub-agents
            task = self._scheduler.add(
                given.pop("name", ""), given.pop("schedule", ""), **given, **flags,
                agent_id=str(other or agent.id), conversation_id=home if once else None)
            if once and not task.text and "own" not in flags:
                self._part(turn, task)
            if task.next_run is None:
                return f"Task {task.id} created. The user can run it on demand in Suba or Raccourcis."
            first = datetime.fromtimestamp(task.next_run, self._engine.config.tz)
            return f"Task {task.id} created, first run {first:%Y-%m-%d %H:%M %Z}. The user sees it among their tasks."
        task = self._scheduler.get(str(arguments.get("id")))
        if task.on_demand and action in ("pause", "resume"):
            raise ValueError(f"{task.name} runs only on demand: it cannot be paused")
        if action == "run":
            return f"{task.name}: " + ("started." if self._scheduler.start(task) else "already running.")
        if action == "update":
            values: dict[str, Any] = {**given, **flags, **({} if other is None else {"agent_id": str(other)})}
            self._scheduler.update(task, values)
        elif action == "done":
            if task.done_at is None:
                task = self._scheduler.done(task)
                if task.conversation_id != turn.conversation_id:  # otherwise its agent is the one that says so
                    hear_done(self._store, self._engine, task)
        elif action == "delete":
            self._scheduler.delete(task)
        elif action == "pause":
            self._scheduler.pause(task)
        elif action == "resume":
            self._scheduler.resume(task)
        else:
            raise ValueError(f"unknown action {action!r}")
        return f"{task.name}: {action} done."

    def _part(self, turn: Running, task: Task) -> None:
        """Several made at once would all answer in the same conversation: each one gets its own."""
        made = self._made.setdefault(turn.turn.id, [])
        made.append(task.id)
        while len(self._made) > _TURNS_KEPT:
            del self._made[next(iter(self._made))]
        if len(made) > 1:
            for identifier in made:
                if self._store.task(identifier):
                    self._store.update_task(identifier, {"own": True})

    async def _history(self, turn: Running, agent: Agent, arguments: dict[str, Any]) -> str:
        only = "" if agent.memory else agent.id  # the general memory is closed to it, and so are the other agents
        if identifier := str(arguments.get("conversation") or ""):
            conversation = self._store.visible(identifier, agent)
            if conversation is None:
                raise ValueError(f"there is no conversation {identifier!r}")
            text = context.whole(self._store, identifier)
            cut = "[the beginning is omitted]\n" if len(text) > context.CONTEXT_CHARS else ""
            return f"# {conversation.title}\n\n{cut}{text[-context.CONTEXT_CHARS:]}"
        query = str(arguments.get("query") or "")
        if not query.strip():
            raise ValueError("give a query, or a conversation")
        results = await self._service.search(query, without=turn.conversation_id, agent=only)
        lines = [f"- {datetime.fromtimestamp(found.at, self._engine.config.tz):%Y-%m-%d %H:%M}, conversation "
                 f"{found.conversation_id} ({found.title}): {found.extract or 'its title matches'}"
                 for found in results if not found.locked]
        return "\n".join(lines) or "Nothing found."


def _state(task: Task) -> str:
    return ", over" if task.waits else ", done" if task.done_at else ", paused" if task.paused else ""


def _content(task: Task) -> str:
    return f"command: {task.command}" if task.command else f"text: {task.text}" if task.text else task.prompt
