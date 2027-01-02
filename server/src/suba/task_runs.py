"""What happens when a task runs, or when an application calls a webhook: where the answer goes, and who hears of it."""

import asyncio
import time
from collections.abc import Awaitable, Callable
from typing import Any

from . import context, prompts
from .config import Config, Webhook
from .conversation import Worker, new_id
from .engine import Brief, Engine
from .process import capture_both
from .store import Agent, Message, Store, Task

UPDATES = "updates"
_COMMAND_TIMEOUT_S = 600.0
_ERROR_CHARS = 500


def hear_done(store: Store, engine: Engine, task: Task, wake: bool = False) -> None:
    """The conversation of a task that the user is done with keeps a line of it, for its agent to know. With `wake`, it
    works on it at once."""
    if task.conversation_id is None or task.command:
        return
    conversation = store.conversation(task.conversation_id)
    agent = store.agent(conversation.agent_id) if conversation else None
    if agent is not None and agent.neutral and not wake:
        return  # it was not told that there was a task
    identifier = f"{_noted(task)}{new_id()}"[:64]
    if wake:
        if agent is not None and agent.neutral and store.opening(task.conversation_id) is None:
            store.add_opening(task.conversation_id, engine.agents.opening(agent))
        store.receive(identifier, task.conversation_id, prompts.TASK_DONE_NOW.format(name=task.name), kind="event")
        engine.wake(task.conversation_id)
    else:
        store.note(identifier, task.conversation_id, prompts.TASK_DONE.format(name=task.name))


def hear_not_done(store: Store, task: Task) -> None:
    """Nothing is left of what no agent has heard. Otherwise, it hears that it is not true any more."""
    if task.conversation_id is None or task.command:
        return
    noted = [message for message in store.messages(task.conversation_id) if message.id.startswith(_noted(task))]
    if noted and not store.is_known(noted[-1]):
        store.delete_message(noted[-1])
    elif noted:
        store.note(f"{_noted(task)}{new_id()}"[:64], task.conversation_id, prompts.TASK_NOT_DONE.format(name=task.name))


def _noted(task: Task) -> str:
    return f"done-{task.id}-"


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
                await self._report(task, problem, "failed")
            self._note(task, result="failed" if problem else "succeeded")
        elif task.command:
            await self._run_command(task)
        elif task.text:
            await self._remind(task)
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
        """Where a run answers, and whether it knows nothing of what was said there. A single run answers where it was
        asked for, unless it is to have its own conversation, or another agent talks there. The others have one each, or
        share one that is only theirs."""
        known, agent = self._store.task(task.id) or task, self._agent(task.agent_id)
        present = self._store.conversation(known.conversation_id) if known.conversation_id else None
        its = present is not None and present.task_id == known.id
        if its and present and present.agent_id != agent.id and (
                agent.neutral or self._agent(present.agent_id).neutral):
            present, its = None, False  # a neutral one is alone in the conversations that it began
        elsewhere = known.own or (known.prompt and present is not None and present.agent_id != agent.id)
        if present and ((its or not elsewhere) if known.once else (its and known.runs != "apart")):
            opens = known.runs == "together" and not known.once
            if opens and present.agent_id != agent.id:  # the user goes on with the one that ran
                self._store.update_conversations([present.id], {"agent_id": agent.id, "backend": None, "model": None,
                                                                "effort": None})
            return present.id, opens
        identifier = new_id()
        with self._store.write():
            self._store.add_conversation(identifier, agent.id, task.name, titled=True, origin="task", task_id=task.id)
            if self._store.task(task.id):
                self._store.update_task(task.id, {"conversation_id": identifier})
        return identifier, True

    def _exchange(self, task: Task) -> Worker | None:
        """What the user and the last run are saying to each other: a run without any memory of it waits for its end."""
        known = self._store.task(task.id) or task
        together = known.runs == "together" and not known.once
        return self._engine.workers.get(known.conversation_id or "") if together else None

    async def _run_command(self, task: Task) -> None:
        """No agent: what the command prints is sent as it is, and nothing when it prints nothing."""
        self._note(task, started_at=time.time(), backend="", result="running", message=None)
        agent = self._agent(task.agent_id)
        folder = self._engine.agents.folder(agent)
        folder.mkdir(parents=True, exist_ok=True)

        async def run() -> tuple[int, str, str]:
            with self._engine.environment(agent) as env:
                return await capture_both(["bash", "-c", task.command], env, folder, _COMMAND_TIMEOUT_S)

        script = asyncio.create_task(run())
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
            await self._report(task, mask((errors or output)[-_ERROR_CHARS:] or f"exit code {code}"), "failed")
        elif output not in ("", prompts.SILENT):
            await self._report(task, mask(output), "done")
        self._note(task, result="succeeded" if code == 0 else "failed")

    async def _remind(self, task: Task) -> None:
        """No agent: it hears of it with what the user answers."""
        now = time.time()
        self._note(task, started_at=now, backend="", result="running", message=None)
        due = task.next_run if task.next_run is not None and task.next_run <= now else now
        await self._report(task, task.text, "done", {"title": task.name, "text": task.text, "at": due,
                                                      "task": task.id})
        self._note(task, result="succeeded")

    async def _report(self, task: Task, text: str, status: str, reminder: dict[str, Any] | None = None) -> None:
        """A message that no agent wrote."""
        while worker := self._exchange(task):
            await worker.over.wait()
        with self._store.write():
            conversation_id, opens = self._conversation(task)
            answer = self._store.begin(new_id(), conversation_id, "task", "", None, opens)
            if reminder:
                self._store.add_block(answer.id, "reminder", reminder)
            if status == "done":
                self._store.finish(answer, status, text)
            else:
                self._store.finish(answer, status, "", failure="other", error=text)
            self._note(task, message=answer.id)
        self._announce(answer.id, status, silent=not task.rings)

    def _neutral_brief(self, task: Task, agent: Agent) -> Brief:
        """Its own first message, what was said if the runs follow each other, and the words of the task."""
        text = self._engine.agents.opening(agent)
        conversation_id, opens = self._conversation(task)
        opening = self._store.opening(conversation_id)
        if opening is None or (opens and opening.text != text):
            self._store.add_opening(conversation_id, text)
        elif not opens:
            text = opening.text
        follows = (self._store.task(task.id) or task).runs == "following"
        said = context.lately(self._store, conversation_id, tasks=False) if follows else ""
        return Brief(conversation_id, f"{said}\n\n{task.prompt}".strip(), opens, text)

    async def _run_prompt(self, task: Task) -> None:
        agent = self._agent(task.agent_id)
        if agent.neutral:
            try:
                self._engine.agents.opening(agent)
            except ValueError as problem:
                await self._report(task, str(problem), "failed")
                self._note(task, result="failed")
                return

        def brief() -> Brief:
            if agent.neutral:
                return self._neutral_brief(task, agent)
            conversation_id, opens = self._conversation(task)
            template = prompts.TASK_ON_DEMAND if task.on_demand else prompts.TASK
            prompt = template.format(name=task.name, schedule=task.schedule, prompt=task.prompt)
            follows = (self._store.task(task.id) or task).runs == "following"
            if follows and (said := context.lately(self._store, conversation_id)):
                prompt = f"{prompts.TASK_FOLLOWS.format(exchanges=said)}\n\n{prompt}"
            return Brief(conversation_id, prompt, opens)

        def started(answer: Message) -> None:
            self._note(task, started_at=time.time(), backend=answer.backend, result="running", message=answer.id)

        answer = await self._engine.background(agent, "task", brief, started,
                                               lambda: self._exchange(task))
        silent = not agent.neutral and self._is_silent(answer)  # a neutral one was not told how to say nothing
        # In one go: nobody may take the answer of a run that is over for something that it says.
        self._note(task, backend=answer.backend, result={"done": "succeeded"}.get(answer.status, answer.status),
                   **({"message": None} if silent else {}))
        if not silent:
            self._announce(answer.id, answer.status, silent=not task.rings)

    def _is_silent(self, answer: Message) -> bool:
        """The agent had nothing to say: nothing is left of its turn, nor of a conversation that only had this."""
        if answer.status != "done" or answer.text.strip() != prompts.SILENT:
            return False
        if any(one.launched_by == answer.id for one in self._store.sub_agents(answer.conversation_id)):
            return False  # they are at work, and will wake it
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
        if agent.neutral:  # it would have to be told what this is
            agent = self._agent(None)
        if self._store.conversation(conversation_id) is None:
            self._store.add_conversation(conversation_id, agent.id, name, titled=True, origin=f"webhook:{name}")
        prompt = prompts.WEBHOOK.format(name=name, prompt=route.prompt or prompts.WEBHOOK_DEFAULT, payload=payload)
        answer = await self._engine.background(agent, "webhook", lambda: Brief(conversation_id, prompt))
        if not self._is_silent(answer):
            self._announce(answer.id, answer.status, silent=False)
