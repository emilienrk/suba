"""What the app can ask about the server itself: its tasks, its memory, its quotas, its CLIs and its state."""

import asyncio
import hmac
import json
import logging
import re
import shutil
import sqlite3
import tarfile
import tempfile
from collections.abc import Coroutine
from contextlib import closing
from dataclasses import asdict
from datetime import datetime, timedelta
from importlib.metadata import version
from pathlib import Path
from typing import Any

from . import doctor, voice
from .agents import LIMITS, OWN_MEMORY
from .config import VARIABLE, Config, ConfigError, McpServer, added_mcp_servers, check_mcp_server
from .engine import Engine
from .files import write_atomic
from .login import Login
from .memory import MemoryFull
from .paths import Paths
from .providers import Providers
from .quotas import Quotas
from .review import MemoryReview
from .scheduler import Scheduler
from .service import Refused
from .store import Store, Task
from .task_runs import TaskRuns, hear_done, hear_not_done
from .updates import Updates
from .vault import Vault

logger = logging.getLogger(__name__)

_WEBHOOK_NAME = re.compile(r"[A-Za-z0-9_-]{1,48}")
_MAX_WAITING = 20
_SHORTEST_SECRET = 16
_MOST_DAYS = 366


class Admin:
    def __init__(self, config: Config, paths: Paths, store: Store, engine: Engine, vault: Vault, scheduler: Scheduler,
                 runs: TaskRuns, review: MemoryReview, updates: Updates, reader: voice.Reader) -> None:
        self._config = config
        self._paths = paths
        self._store = store
        self._engine = engine
        self._vault = vault
        self._scheduler = scheduler
        self._runs = runs
        self._review = review
        self._updates = updates
        self._reader = reader
        self._quotas = Quotas(store, engine)
        self._logins: dict[str, Login] = {}
        self._providers = {name: Providers(backend, store) for name, backend in engine.backends.items()
                           if backend.has_providers}
        self._events: set[asyncio.Task[None]] = set()

    # ── tasks ──

    def _task(self, identifier: str) -> Task:
        task = self._store.task(identifier)
        if task is None:
            raise Refused("not_found", "there is no such task")
        return task

    def change_task(self, identifier: str, values: dict[str, Any]) -> dict[str, Any]:
        """`paused` too, and `agent`: null for the default one."""
        task, values = self._task(identifier), dict(values)
        paused = values.pop("paused", None)
        if "agent" in values:
            values["agent_id"] = values.pop("agent")
            if values["agent_id"] is not None and self._store.agent(values["agent_id"]) is None:
                raise Refused("not_found", f"there is no agent {values['agent_id']!r}")
        try:
            if values:
                task = self._scheduler.update(task, values)
            if not task.on_demand and paused is not None and paused is (task.next_run is not None):
                task = self._scheduler.pause(task) if paused else self._scheduler.resume(task)
        except ValueError as error:
            raise Refused("invalid", str(error)) from error
        return task.view()

    def delete_task(self, identifier: str) -> None:
        try:
            self._scheduler.delete(self._task(identifier))
        except ValueError as error:
            raise Refused("conflict", str(error)) from error

    def finish_task(self, identifier: str, wake: bool) -> dict[str, Any]:
        """Twice is once: its agent hears of it only the first time."""
        task = self._task(identifier)
        if task.done_at is not None:
            return task.view()
        if wake and (task.command or task.conversation_id is None):
            raise Refused("conflict", "no agent knows of this task")
        task = self._finished(task, done=True)
        hear_done(self._store, self._engine, task, wake)
        return task.view()

    def unfinish_task(self, identifier: str) -> dict[str, Any]:
        task = self._task(identifier)
        if task.done_at is None:
            return task.view()
        task = self._finished(task, done=False)
        hear_not_done(self._store, task)
        return task.view()

    def _finished(self, task: Task, *, done: bool) -> Task:
        try:
            return self._scheduler.done(task, done)
        except ValueError as error:
            raise Refused("conflict", str(error)) from error

    def run_task(self, identifier: str) -> None:
        if not self._scheduler.start(self._task(identifier)):
            raise Refused("conflict", "this task is already running")

    def call_webhook(self, name: str, secret: str, payload: str) -> None:
        """Returns at once: the agent answers later, in the conversation of this name."""
        expected = self._vault.value("WEBHOOK_SECRET") or ""
        if len(expected) < _SHORTEST_SECRET or not hmac.compare_digest(secret.encode(), expected.encode()):
            raise Refused("unauthorized", "X-Webhook-Secret is wrong, or WEBHOOK_SECRET is not set (16 characters)")
        if not _WEBHOOK_NAME.fullmatch(name):
            raise Refused("invalid", f"{name!r} cannot be the name of a webhook")
        if len(self._events) >= _MAX_WAITING:
            raise Refused("busy", "too many events are waiting")
        event = asyncio.create_task(self._logged(self._runs.webhook(name, payload)))
        self._events.add(event)
        event.add_done_callback(self._events.discard)

    async def _logged(self, work: Coroutine[Any, Any, None]) -> None:
        try:
            await work
        except Exception:
            logger.exception("a webhook failed")

    async def shutdown(self) -> None:
        for event in self._events:
            event.cancel()
        logins = [login.cancel() for login in self._logins.values()]
        await asyncio.gather(*self._events, *logins, return_exceptions=True)

    # ── memory ──

    def memory(self) -> dict[str, Any]:
        return self._review.view()

    def check_memory(self, name: str, text: str, agent: str | None = None) -> Path:
        """The file where this text can go. Raises Refused."""
        files = self._review.files(agent)
        if not files:
            raise Refused("not_found", f"there is no agent {agent!r} with a memory of its own")
        if name not in files:
            raise Refused("invalid", f"file: expected one of {', '.join(files)}")
        if len(text) > max(LIMITS[name], len(files[name].read_text("utf-8")) - 1 if files[name].exists() else 0):
            raise Refused("too_large", f"{name} is limited to {LIMITS[name]} characters")
        return files[name]

    def change_memory(self, name: str, text: str, agent: str | None = None) -> dict[str, Any]:
        """The general one, or that of an agent."""
        write_atomic(self.check_memory(name, text, agent), text.strip() + "\n")
        return self.memory()

    def undo_memory(self, identifier: str) -> dict[str, Any]:
        try:
            undone = self._review.undo(identifier)
        except MemoryFull as error:
            raise Refused("too_large", "this memory has no room for what it would give back") from error
        if not undone:
            raise Refused("conflict", "this fact has changed since")
        return self.memory()

    # ── the MCP servers ──

    def check_new_mcp_server(self, name: str, server: McpServer) -> None:
        """Raises Refused for one that cannot be added."""
        if name in self._config.mcp_servers:
            raise Refused("conflict", f"there is already an MCP server {name!r}")
        try:
            check_mcp_server(name, server)
        except ConfigError as error:
            raise Refused("invalid", str(error)) from error
        # Neither a letter that looks like another one, nor a name before the @ that looks like that of the site.
        if server.url and not re.fullmatch(r"https?://[A-Za-z0-9.:\[\]-]+(?:[/?][!-~]*)?", server.url):
            raise Refused("invalid", "url: expected an address such as https://mail.example/mcp")
        for secret in VARIABLE.findall(json.dumps(asdict(server))):
            if secret not in self._vault.names:  # not those of suba itself
                raise Refused("invalid", f"there is no secret {secret!r} to put in place of ${{{secret}}}")

    def add_mcp_server(self, name: str, server: McpServer) -> None:
        """From the next turn on, for the agents that have them all. config.yaml, and its comments, stay as they are."""
        self.check_new_mcp_server(name, server)
        self._write_mcp_servers({**added_mcp_servers(self._paths), name: server})
        self._config.mcp_servers[name] = server

    def check_added_mcp_server(self, name: str) -> None:
        """Raises Refused for one that cannot be removed."""
        if name not in self._config.mcp_servers:
            raise Refused("not_found", f"there is no MCP server {name!r}")
        if added_mcp_servers(self._paths).get(name) != self._config.mcp_servers[name]:
            raise Refused("conflict", f"{name} is in config.yaml: only the user can remove it, there")

    def remove_mcp_server(self, name: str) -> None:
        """Also from the lists of the agents: another one of this name must not come to them by itself."""
        self.check_added_mcp_server(name)
        self._write_mcp_servers({one: server for one, server in added_mcp_servers(self._paths).items() if one != name})
        del self._config.mcp_servers[name]
        for agent in self._store.agents():
            if name in (agent.mcp_servers or ()):
                left = [one for one in agent.mcp_servers or () if one != name]
                self._store.update_agent(agent.id, {"mcp_servers": left})

    def _write_mcp_servers(self, servers: dict[str, McpServer]) -> None:
        described = {name: {key: value for key, value in asdict(server).items() if value}
                     for name, server in servers.items()}
        write_atomic(self._paths.mcp, json.dumps(described, indent=2, ensure_ascii=False) + "\n", 0o600)

    # ── the CLIs ──

    def usage(self) -> dict[str, Any]:
        return self._quotas.view()

    def usage_history(self, days: int) -> dict[str, Any]:
        """What the agents consumed during these last days, today included."""
        if not 1 <= days <= _MOST_DAYS:
            raise Refused("invalid", f"days: expected 1 to {_MOST_DAYS}")
        today = datetime.now(self._config.tz).date()
        return {"today": today.isoformat(), "rows": self._store.usage_since(str(today - timedelta(days=days - 1)))}

    def _backend(self, name: str) -> Any:
        if name not in self._engine.installed:
            raise Refused("not_found", f"{name} is not installed or enabled")
        return self._engine.backends[name]

    async def start_login(self, name: str, account: str | None) -> dict[str, Any]:
        """Returns once the link is there. Another attempt replaces the one that waits."""
        backend = self._backend(name)
        if account is not None and account not in backend.logins:
            raise Refused("invalid", f"account: expected one of {', '.join(backend.logins)}")
        if name in self._logins:
            await self._logins[name].cancel()
        login = self._logins[name] = Login(backend, account, lambda: self._quotas.forget(name))
        await login.waiting.wait()
        return login.view()

    def login(self, name: str) -> dict[str, Any]:
        if name not in self._logins:
            raise Refused("not_found", "no login has begun")
        return self._logins[name].view()

    def give_login_code(self, name: str, code: str) -> dict[str, Any]:
        if name not in self._logins or not self._logins[name].give_code(code.strip()):
            raise Refused("conflict", "no login waits for a code")
        return self._logins[name].view()

    async def cancel_login(self, name: str) -> None:
        if name in self._logins:
            await self._logins.pop(name).cancel()

    def _providers_of(self, name: str) -> Providers:
        self._backend(name)
        if name not in self._providers:
            raise Refused("not_found", f"{name} works with its own account only")
        return self._providers[name]

    async def providers(self, name: str) -> dict[str, Any]:
        return await self._providers_of(name).view()

    async def set_provider_key(self, name: str, provider: str, key: str, answers: dict[str, str],
                               replaces: str) -> dict[str, Any]:
        """`replaced` is false when the former key is still there, beside the new one that serves."""
        providers = self._providers_of(name)
        if not (key := _key(key)):
            raise Refused("invalid", "key: expected a single line")
        answers = {field: answer.strip() for field, answer in answers.items()}
        replaced = await providers.set_key(provider, key, answers, replaces)
        await self._providers_changed(name)
        return {"replaced": replaced}

    async def disconnect_provider(self, name: str, connection: str) -> None:
        await self._providers_of(name).disconnect(connection)
        await self._providers_changed(name)

    async def add_provider(self, name: str, label: str, url: str, models: list[str], key: str) -> dict[str, Any]:
        """One with an address of its own. Without `models`, they are those that this address lists."""
        found = await self._providers_of(name).add(label.strip(), url.strip(), models, _key(key))
        await self._providers_changed(name)
        return {"id": found}

    async def change_provider(self, name: str, identifier: str, label: str, url: str, models: list[str],
                              key: str) -> dict[str, Any]:
        """Without `key`, the one that it has stays."""
        replaced = await self._providers_of(name).change(identifier, label.strip(), url.strip(), models, _key(key))
        await self._providers_changed(name)
        return {"replaced": replaced}

    async def remove_provider(self, name: str, identifier: str) -> None:
        await self._providers_of(name).remove(identifier)
        await self._providers_changed(name)

    async def _providers_changed(self, name: str) -> None:
        self._quotas.forget(name)
        await self._backend(name).models(fresh=True)

    # ── voice ──

    async def voices(self) -> list[dict[str, str]]:
        self._check_reader()
        found = await self._reader.voices()
        if not found:
            raise Refused("unreachable", "no voice could be listed")
        return found

    async def speech(self, message_id: str) -> bytes:
        """An answer read aloud, as an MP3. Its text goes to Google or to Microsoft."""
        message = self._store.message(message_id)
        if message is None or message.role != "agent" or not message.text:
            raise Refused("not_found", "there is no such answer")
        self._check_reader()
        if len(message.text) > voice.MAX_CHARS:
            raise Refused("too_large", f"an answer of over {voice.MAX_CHARS} characters is not read aloud")
        conversation = self._store.conversation(message.conversation_id)
        agent = self._store.agent(conversation.agent_id) if conversation else None
        sound = await self._reader.speak(message.text, agent.voice if agent else None)
        if sound is None:
            raise Refused("unavailable", "nothing could be read aloud")
        return sound

    def _check_reader(self) -> None:
        if not self._reader.available:
            raise Refused("unavailable", "no `tts` extra, and no key for Google's voices")

    # ── the server ──

    def status(self) -> dict[str, Any]:
        """Bytes, and the last update."""
        return {"version": version("suba"), "files": self._engine.attachments.used(),
                "database": self._paths.database.stat().st_size, "free": shutil.disk_usage(self._paths.home).free,
                "update": self._updates.view()}

    async def checks(self) -> list[dict[str, str]]:
        """Like `suba doctor`. Takes a few seconds."""
        checks = await doctor.report(self._config, self._paths, self._engine.backends)
        return [{"level": check.level, "text": check.text} for check in checks]

    def update(self) -> None:
        self._updates.start()

    async def export(self) -> Path:
        """An archive of everything but the secrets. The caller deletes it."""
        return await asyncio.to_thread(self._write_archive)

    def _write_archive(self) -> Path:
        with tempfile.TemporaryDirectory() as folder, tempfile.NamedTemporaryFile(
                prefix="suba-", suffix=".tar.gz", delete=False) as file:
            copy = Path(folder) / "data.db"
            with closing(sqlite3.connect(self._paths.database)) as source, closing(sqlite3.connect(copy)) as target:
                source.backup(target)
            with tarfile.open(fileobj=file, mode="w:gz") as archive:
                archive.add(copy, "suba/data.db")
                for path in (self._paths.config, self._paths.mcp, self._paths.workspace, self._paths.files):
                    if path.exists():
                        archive.add(path, f"suba/{path.name}")
                for name in ("SOUL.md", OWN_MEMORY):
                    for path in self._paths.agents.glob(f"*/{name}"):
                        archive.add(path, f"suba/agents/{path.parent.name}/{name}")
            return Path(file.name)


def _key(text: str) -> str:
    """As it was copied, or "" when there is none."""
    key = text.strip()
    if not key.isprintable():
        raise Refused("invalid", "key: expected a single line")
    return key
