"""The server: builds every part, keeps the database tidy, and answers on the network and on the local socket."""

import asyncio
import contextlib
import fcntl
import logging
import shutil
import signal
import socket
from collections.abc import AsyncIterator, Iterator
from contextlib import asynccontextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import uvicorn

from . import ipc, reports
from .admin import Admin
from .agents import Agents
from .api.app import Api
from .api.auth import Auth
from .api.relay import Relays
from .asking import Asking
from .attachments import Attachments
from .backends import create
from .comeback import Comeback
from .config import BACKENDS, Config, load
from .delegation import Delegation
from .engine import Engine
from .erasing import Eraser
from .events import Events
from .files import remove_all
from .glance import keep_fresh
from .google_voice import Budget, Google
from .incognito import PREFIX, Incognito
from .paths import Paths
from .pilot import Pilot
from .push import Apple, Notifier
from .review import MemoryReview
from .scheduler import Scheduler
from .service import Refused, Service
from .store import Agent, Store
from .task_runs import UPDATES, TaskRuns
from .tools import Tools
from .updates import Updates
from .vault import Vault
from .voice import Reader

logger = logging.getLogger(__name__)

_HOUSEKEEPING_S = 3600.0


class AlreadyRunning(Exception):
    """Another server uses the same home directory."""


@dataclass(frozen=True)
class Suba:
    """The parts of a server at work that are useful from outside."""
    service: Service
    admin: Admin
    incognito: Incognito
    store: Store
    engine: Engine
    auth: Auth
    eraser: Eraser
    pilot: Pilot
    port: int


@asynccontextmanager
async def serve(paths: Paths, config: Config, *, rehearsal: bool = False) -> AsyncIterator[Suba]:
    """The whole server, for as long as the block lasts. Raises AlreadyRunning, DatabaseError or OSError.

    A rehearsal, on a copy of the data, only starts and answers. Whatever acts by itself stays off: it would do again,
    for real, what waits there, such as a turn, a task, a notification or the erasing of a session."""
    paths.home.mkdir(mode=0o700, parents=True, exist_ok=True)
    with Lock(paths.lock):
        for directory in paths.secret_files.glob("run-*"):
            if directory.is_dir() and not directory.is_symlink():
                shutil.rmtree(directory)  # left by an interrupted daemon
        remove_all([paths.trial])  # and by an interrupted update
        events = Events()
        with contextlib.closing(Store(paths.database, events.publish)) as store:
            vault, attachments, asking = Vault(paths), Attachments(paths), Asking(store)
            engine = Engine(config, store, events, Agents(paths, config, vault), create(config, paths), vault,
                            attachments)
            eraser = Eraser(store, engine.backends)
            service = Service(store, events, engine, asking, eraser)
            auth = Auth(store, events)
            await engine.agents.prepare(_ensure_agent(store, engine))  # the memory and the CLIs need its files at once
            reports.recover(store)
            apple = Apple(config.push) if config.push else None
            if apple is not None and not rehearsal:
                notifier = Notifier(apple, store, events)
                engine.notify = notifier.notify
                engine.spawn(notifier.follow())
                engine.spawn(notifier.tidy())
                engine.spawn(keep_fresh(apple, store, events))
            incognito = Incognito(config, paths, store, events, engine, eraser, vault, apple)
            service.more_states = incognito.states
            comeback = Comeback(store, engine, service)
            engine.quota_ran_out = comeback.quota_ran_out
            updates = Updates(engine, paths)
            runs = TaskRuns(config, store, engine, updates.nightly)
            scheduler = Scheduler(store, config.tz, runs.run, runs.interrupted)
            scheduler.set_builtin(UPDATES, "Updates", config.updates.schedule, config.updates.enabled)
            review = MemoryReview(config, store, engine)
            reader = Reader(Google(config.google_voice, vault), Budget(store, config.google_voice.monthly_characters))
            admin = Admin(config, paths, store, engine, vault, scheduler, runs, review, updates, reader)
            pilot = Pilot(store, engine, service, admin, asking)
            tools = Tools(store, engine, service, asking, attachments, scheduler, pilot,
                          Delegation(store, engine, service))
            requests = LocalRequests(tools, incognito, auth, updates)
            relays = Relays(config.api.relay, vault)
            listener = socket.create_server((config.api.host, config.api.port))
            local = await ipc.serve(paths.socket, requests.answer)
            if not rehearsal:
                service.start()
                engine.spawn(_keep_house(service))
                engine.spawn(eraser.loop())
                engine.spawn(incognito.loop())
                engine.spawn(scheduler.loop())
                engine.spawn(comeback.loop())
                if config.memory_review:
                    engine.spawn(review.loop())
            try:
                async with _listening(Api(service, admin, incognito, auth, relays), listener):
                    try:
                        yield Suba(service, admin, incognito, store, engine, auth, eraser, pilot,
                                   listener.getsockname()[1])
                    finally:
                        events.close()  # the streams would hold the end of the server
            finally:
                asking.close()
                local.close()
                await incognito.close_all()
                await admin.shutdown()
                await engine.shutdown()
                await relays.close()
                if apple is not None:
                    await apple.close()
                paths.socket.unlink(missing_ok=True)


class _Http(uvicorn.Server):
    @contextlib.contextmanager
    def capture_signals(self) -> Iterator[None]:
        yield  # they are ours, see run()


@asynccontextmanager
async def _listening(api: Api, listener: socket.socket) -> AsyncIterator[None]:
    server = _Http(uvicorn.Config(api.app, log_config=None, access_log=False, lifespan="off", server_header=False,
                                  timeout_graceful_shutdown=3))
    work = asyncio.create_task(server.serve([listener]))
    try:
        while not server.started and not work.done():
            await asyncio.sleep(0.01)
        yield
    finally:
        server.should_exit = True
        await work


async def run(paths: Paths) -> None:
    """Until SIGTERM or SIGINT. Raises ConfigError too."""
    config = load(paths)
    stop = asyncio.Event()
    for number in (signal.SIGTERM, signal.SIGINT):
        asyncio.get_running_loop().add_signal_handler(number, stop.set)
    async with serve(paths, config) as suba:
        logger.info("listening on %s:%s", config.api.host, suba.port)
        await stop.wait()
    logger.info("stopped")


def _ensure_agent(store: Store, engine: Engine) -> Agent:
    if store.default_agent() is None:
        installed = engine.installed
        store.add_agent("assistant", "Assistant", next((name for name in BACKENDS if name in installed), BACKENDS[0]))
    agent = store.default_agent()
    assert agent is not None
    return agent


async def _keep_house(service: Service) -> None:
    while True:
        service.keep_house()
        await asyncio.sleep(_HOUSEKEEPING_S)


class LocalRequests:
    """What comes through the local socket: the tools of the agents, and the `suba` command."""

    def __init__(self, tools: Tools, incognito: Incognito, auth: Auth, updates: Updates) -> None:
        self._tools = tools
        self._incognito = incognito
        self._auth = auth
        self._updates = updates

    async def answer(self, request: dict[str, Any]) -> dict[str, Any]:
        operation = request.get("op")
        if operation == "ping":
            return {"text": "pong"}
        if operation in ("start-update", "update-status") and "agent" not in request:
            if operation == "start-update" and not self._updates.start():
                return {"error": "An update is already in progress."}
            return self._updates.view()
        if operation == "pair":
            return {"code": self._auth.new_code()}
        if operation == "paired":
            return await self._paired(str(request.get("code")))
        try:
            agent, tools = str(request.get("agent")), self._tools
            if agent.startswith(PREFIX):
                room = self._incognito.rooms.get(agent.removeprefix(PREFIX))
                if room is None:
                    raise ValueError("this conversation is over")
                agent, tools = room.agent_id, room.tools
            return {"text": await tools.call(agent, str(request.get("turn") or ""), str(operation),
                                             request.get("arguments") or {})}
        except ValueError as error:
            return {"error": str(error)}

    async def _paired(self, code: str) -> dict[str, Any]:
        """Wait until a device uses the code."""
        try:
            while (device := self._auth.paired(code)) is None:
                await asyncio.sleep(0.2)
        except Refused as error:
            return {"error": str(error)}
        return {"device": device.name}


class Lock:
    """An exclusive lock on a file, released by the system when the process ends."""

    def __init__(self, path: Path) -> None:
        self._path = path

    def __enter__(self) -> None:
        self._file = self._path.open("w")
        try:
            fcntl.flock(self._file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            self._file.close()
            raise AlreadyRunning(f"suba already runs with {self._path.parent}") from None

    def __exit__(self, *_: object) -> None:
        self._file.close()
