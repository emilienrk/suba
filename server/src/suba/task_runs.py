"""What happens when a task runs, or when an application calls a webhook: where the answer goes, and who hears of it."""

import asyncio
import time
from collections.abc import Awaitable, Callable
from typing import Any

from . import context, prompts
from .config import Config, Webhook
from .conversation import new_id
from .engine import Brief, Engine
from .process import capture_both
from .store import Agent, Message, Store, Task

UPDATES = "updates"
_COMMAND_TIMEOUT_S = 600.0
_ERROR_CHARS = 500


class TaskRuns:
    def __init__(self, config: Config, store: Store, engine: Engine, nightly: Callable[[], Awaitable[str]]) -> None:
        self._config = config
        self._store = store
        self._engine = engine
        self._nightly = nightly

    def interrupted(self, task: Task) -> None:
        """By a restart. Its actions may have happened: the user decides."""
        if message_id := task.last.get("message"):
            self._engine.notify("failed", message_id)

    async def run(self, task: Task) -> None:
        try:
            await self._run(task)
        except Exception:
            self._note(task, result="failed")
            raise

    async def _run(self, task: Task) -> None:
        if task.builtin:
            self._note(task, started_at=time.time(), backend="", result="running", message=None)
            if problem := await self._nightly():
                self._report(task, problem, "failed")
            self._note(task, result="failed" if problem else "succeeded")
        elif task.command:
            await self._run_command(task)
        else:
            await self._run_prompt(task)

    def _note(self, task: Task, **what: Any) -> None:
        if present := self._store.task(task.id):  # it may have been deleted meanwhile
            self._store.update_task(task.id, {"last": {**present.last, **what}})

    def _agent(self, identifier: str | None) -> Agent:
        agent = (self._store.agent(identifier) if identifier else None) or self._store.default_agent()
        assert agent is not None  # the last one cannot be deleted
        return agent

    def _conversation(self, task: Task) -> tuple[str, bool]:
        """Where a run answers, and whether it was made for it. A single run answers where it was asked for, and those
        of a task that follows on share theirs. Any other run has its own."""
        known = self._store.task(task.id) or task
        if (known.once or known.follows) and known.conversation_id and self._store.conversation(known.conversation_id):
            return known.conversation_id, False
        identifier = new_id()
        with self._store.write():
            agent = self._agent(task.agent_id)
            self._store.add_conversation(identifier, agent.id, task.name, titled=True, origin="task", task_id=task.id)
            if self._store.task(task.id):
                self._store.update_task(task.id, {"conversation_id": identifier})
        return identifier, True

    async def _run_command(self, task: Task) -> None:
        """No agent: what the command prints is sent as it is, and nothing when it prints nothing."""
        self._note(task, started_at=time.time(), backend="", result="running", message=None)
        agent = self._agent(task.agent_id)
        folder = self._engine.agents.folder(agent)
        folder.mkdir(parents=True, exist_ok=True)
        script = asyncio.create_task(capture_both(["bash", "-c", task.command], self._engine.environment(agent), folder,
                                                  _COMMAND_TIMEOUT_S))
        self._engine.scripts[task.id] = script
        try:
            code, output, errors = await script
        except asyncio.CancelledError:
            current = asyncio.current_task()
            if current is None or current.cancelling():  # the server stops: the next start says so
                raise
            self._note(task, result="stopped")
            return
        finally:
            del self._engine.scripts[task.id]
        mask = self._engine.vault.mask
        if code != 0:
            self._report(task, mask((errors or output)[-_ERROR_CHARS:] or f"exit code {code}"), "failed")
        elif output not in ("", prompts.SILENT):
            self._report(task, mask(output), "done")
        self._note(task, result="succeeded" if code == 0 else "failed")

    def _report(self, task: Task, text: str, status: str) -> None:
        """A message that no agent wrote."""
        with self._store.write():
            answer = self._store.begin(new_id(), self._conversation(task)[0], "task", "", None)
            if status == "done":
                self._store.finish(answer, status, text)
            else:
                self._store.finish(answer, status, "", failure="other", error=text)
            self._note(task, message=answer.id)
        self._announce(answer.id, status, silent=not task.rings)

    async def _run_prompt(self, task: Task) -> None:
        def brief() -> Brief:
            conversation_id, new = self._conversation(task)
            prompt = prompts.TASK.format(name=task.name, schedule=task.schedule, prompt=task.prompt)
            if task.follows and (said := context.lately(self._store, conversation_id)):
                prompt = f"{prompts.TASK_FOLLOWS.format(exchanges=said)}\n\n{prompt}"
            return Brief(conversation_id, prompt, opens=new)

        def started(answer: Message) -> None:
            self._note(task, started_at=time.time(), backend=answer.backend, result="running", message=answer.id)

        answer = await self._engine.background(self._agent(task.agent_id), "task", brief, started)
        self._note(task, backend=answer.backend, result={"done": "succeeded"}.get(answer.status, answer.status))
        if self._is_silent(answer):
            self._note(task, message=None)
        else:
            self._announce(answer.id, answer.status, silent=not task.rings)

    def _is_silent(self, answer: Message) -> bool:
        """The agent had nothing to say: nothing is left of its turn, nor of a conversation that only had this."""
        if answer.status != "done" or answer.text.strip() != prompts.SILENT:
            return False
        conversation = self._store.conversation(answer.conversation_id)
        alone = [message.id for message in self._store.messages(answer.conversation_id)] == [answer.id]
        if conversation and conversation.origin == "task" and alone:
            self._store.delete_conversation(conversation.id)
        else:
            self._store.delete_message(answer)
        return True

    def _announce(self, message_id: str, status: str, silent: bool) -> None:
        if status == "done":
            self._engine.notify("task", message_id, silent=silent)
        elif status == "failed":
            self._engine.notify("failed", message_id)

    async def webhook(self, name: str, payload: str) -> None:
        """An agent handles the event in a session of its own. Each name has its conversation."""
        route = self._config.webhooks.get(name, Webhook())
        conversation_id, agent = f"webhook-{name}", self._agent(route.agent)
        if self._store.conversation(conversation_id) is None:
            self._store.add_conversation(conversation_id, agent.id, name, titled=True, origin=f"webhook:{name}")
        prompt = prompts.WEBHOOK.format(name=name, prompt=route.prompt or prompts.WEBHOOK_DEFAULT, payload=payload)
        answer = await self._engine.background(agent, "webhook", lambda: Brief(conversation_id, prompt))
        if not self._is_silent(answer):
            self._announce(answer.id, answer.status, silent=False)
