"""The update of suba itself, from a real repository: a version that cannot start here never replaces the one that runs."""

import shutil
import sqlite3
import subprocess
import sys
from collections import namedtuple
from contextlib import closing
from pathlib import Path
from typing import Any

import pytest

from suba import rehearsal, updates
from suba.paths import Paths
from suba.process import capture

from .conftest import Harness

SERVER = Path(updates.__file__).parents[2]
# What a new version adds at the end of a file. All of them load, and accept the configuration.
SOUND = ("db.py", 'MIGRATIONS = (*MIGRATIONS, "CREATE TABLE news (id TEXT);")')
BROKEN = {
    "migration": ("db.py", 'MIGRATIONS = (*MIGRATIONS, "CREATE TABLE news (id TEXT); CREATE TABLE messages (id TEXT);")'),
    "start": ("reports.py", 'def recover(store):\n    raise RuntimeError("no way to start")'),
    "hangs": ("reports.py", "def recover(store):\n    __import__('time').sleep(60)"),
}


def git(folder: Path, *arguments: str) -> str:
    return subprocess.run(["git", "-C", str(folder), "-c", "user.name=x", "-c", "user.email=x@example.com", *arguments],
                          check=True, capture_output=True, text=True).stdout.strip()


class Published:
    """The repository of suba, and the copy of it that the server runs from."""

    def __init__(self, folder: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.origin, self.app = folder / "origin", folder / "app"
        self.restarts = 0
        monkeypatch.setenv("GIT_CONFIG_GLOBAL", "/dev/null")
        shutil.copytree(SERVER / "src", self.origin / "server/src", ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copy(SERVER / "pyproject.toml", self.origin / "server")
        git(folder, "init", "-q", "-b", "main", str(self.origin))
        self._commit()
        git(folder, "clone", "-q", str(self.origin), str(self.app))
        monkeypatch.setattr(updates, "_REPOSITORY", self.app)
        monkeypatch.setattr(updates, "_SERVER", self.app / "server")
        monkeypatch.setattr(updates, "capture", self._capture)
        monkeypatch.setenv("PYTHONPATH", str(self.app / "server/src"))  # before the code that the tests run
        monkeypatch.setenv("PYTHONDONTWRITEBYTECODE", "1")
        monkeypatch.setenv("INVOCATION_ID", "x")

    async def _capture(self, command: list[str], *arguments: Any, **options: Any) -> tuple[int, str]:
        if command[0] == "systemctl":
            self.restarts += 1
        if command[0] == "systemctl" or "sync" in command:
            return 0, ""
        return await capture(command, *arguments, **options)

    def _commit(self) -> None:
        git(self.origin, "add", ".")
        git(self.origin, "commit", "-q", "-m", "x")

    def publish(self, file: str, code: str) -> None:
        with (self.origin / "server/src/suba" / file).open("a") as module:
            module.write(f"\n\n{code}\n")
        self._commit()

    @property
    def is_up_to_date(self) -> bool:
        return git(self.app, "rev-parse", "HEAD") == git(self.origin, "rev-parse", "HEAD")


@pytest.fixture
async def published(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> Published:
    folder = suba.home / "repositories"
    folder.mkdir()
    await suba.start()
    for backend in suba.engine.backends.values():
        monkeypatch.setattr(backend.settings, "enabled", False)
    return Published(folder, monkeypatch)


async def update(suba: Harness) -> dict[str, Any]:
    runs = suba.suba.admin._updates
    assert runs.start()
    await suba.until(lambda: not runs.running and runs.view()["step"] in ("", "restarting"), timeout=30)
    result: dict[str, Any] = runs.view()["results"][-1]
    return result


def version_of(database: Path) -> int:
    with closing(sqlite3.connect(database)) as connection:
        return int(connection.execute("PRAGMA user_version").fetchone()[0])


@pytest.mark.parametrize("fault", BROKEN)
async def test_a_version_that_cannot_start_is_refused(suba: Harness, published: Published, fault: str,
                                                      monkeypatch: pytest.MonkeyPatch) -> None:
    before = version_of(suba.paths.database)
    published.publish(*BROKEN[fault])
    if fault == "hangs":
        monkeypatch.setattr(updates, "_REHEARSAL_TIMEOUT_S", 3, raising=False)
    result = await update(suba)
    expected = {"migration": "table messages already exists", "start": "no way to start", "hangs": "no answer in 3 s"}
    assert result["problem"] == "failed" and expected[fault] in result["detail"]
    assert not published.is_up_to_date and published.restarts == 0
    assert version_of(suba.paths.database) == before and not list(suba.paths.home.glob(".trial*"))


async def test_a_version_that_starts_is_accepted(suba: Harness, published: Published) -> None:
    before = version_of(suba.paths.database)
    published.publish(*SOUND)
    result = await update(suba)
    assert result["problem"] == "" and published.is_up_to_date
    await suba.until(lambda: published.restarts == 1)
    assert version_of(suba.paths.database) == before  # only the server that starts again changes it
    assert not list(suba.paths.home.glob(".trial*")) and not suba.calls()


async def test_a_server_that_stops_meanwhile_keeps_its_version(suba: Harness, published: Published) -> None:
    published.publish(*BROKEN["hangs"])
    assert suba.suba.admin._updates.start()
    await suba.until(lambda: (suba.paths.trial / "daemon.lock").exists(), timeout=30)
    assert published.is_up_to_date and suba.paths.trial.stat().st_mode & 0o777 == 0o700
    assert {path.stat().st_mode & 0o077 for path in suba.paths.trial.iterdir()} == {0}
    await suba.stop()
    assert not published.is_up_to_date and not suba.paths.trial.exists()


async def test_a_rehearsal_does_none_of_the_work_that_waits(suba: Harness) -> None:
    suba.configure("TOKEN=secret-value\n", api={"port": 0, "headers": {"X": "${TOKEN}"}})
    await suba.start()
    await suba.exchange("hello")
    suba.store._db.execute("DELETE FROM messages WHERE role = 'agent'")
    suba.store._db.execute("UPDATE messages SET status = 'queued', turn_id = NULL")
    suba.store.expire("claude", "gone", "assistant")
    await suba.stop()
    before = suba.paths.database.read_bytes()
    suba.paths.trial.mkdir(mode=0o700)
    code, output = await capture([sys.executable, "-m", "suba.rehearsal", str(suba.paths.home), str(suba.paths.trial)])
    assert (code, output) == (0, "") and len(suba.calls()) == 1
    assert suba.paths.database.read_bytes() == before
    with closing(sqlite3.connect(suba.paths.trial / "data.db")) as copy:
        assert copy.execute("SELECT status FROM messages").fetchall() == [("queued",)]
        assert copy.execute("SELECT cli_id FROM expired_sessions").fetchall() == [("gone",)]
    await suba.start()  # the real one does it, and removes what an interrupted update left
    await suba.works(2)
    await suba.until(lambda: not suba.store.expired())
    assert not suba.paths.trial.exists()


async def test_a_rehearsal_needs_room(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    suba.paths.trial.mkdir()
    monkeypatch.setattr(rehearsal.shutil, "disk_usage", lambda path: namedtuple("Usage", "free")(1_000_000))
    with pytest.raises(OSError, match=r"not enough room to try it: \d+ MB are needed, 1 are free"):
        await rehearsal.rehearse(suba.paths, Paths(suba.paths.trial))
    assert not (suba.paths.trial / "data.db").exists()
