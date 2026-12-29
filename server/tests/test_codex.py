"""Codex command lines and local history, including retries after the CLI has deleted a session."""

import sqlite3
from contextlib import closing
from pathlib import Path
from unittest.mock import AsyncMock

import pytest

from .conftest import Harness


async def test_resume_and_fork_without_the_terminal(suba: Harness) -> None:
    await suba.start("codex", terminal=0)
    await suba.exchange("one")
    original = suba.store.session("main", "assistant", "codex")
    assert original
    await suba.exchange("two")
    await suba.service.branch(suba.app.answers()[-1]["id"], "copy")
    await suba.exchange("three", conversation="copy")
    for call, command in zip(suba.calls()[1:], ("resume", "fork"), strict=True):
        assert call["args"][:5] == ["exec", "--sandbox", "read-only", command, original.cli_id]
        assert "features.shell_tool=false" in call["args"]
        assert "--dangerously-bypass-approvals-and-sandbox" not in call["args"]


async def test_codex_erases_a_fork_before_its_parent(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start("codex")
    deleted = []

    async def forget(session: str, folder: Path) -> bool:
        deleted.append(session)
        return True

    monkeypatch.setattr(suba.engine.backends["codex"], "forget", forget)
    for session in ("01a2c18d-95bd-7931-aa4c-448e22979def", "01a2c18d-a959-7b71-845e-311f73c1d71f"):
        suba.store.expire("codex", session, "assistant")
    await suba.suba.eraser.run()
    assert len(deleted) == 2 and deleted[0] > deleted[1]


def deleted_text(path: Path) -> None:
    with closing(sqlite3.connect(path, isolation_level=None)) as db:
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA secure_delete=OFF")
        db.execute("CREATE TABLE history (message TEXT)")
        db.execute("INSERT INTO history VALUES ('keep'), ('zanzibar')")
        db.execute("DELETE FROM history WHERE message='zanzibar'")
    assert b"zanzibar" in path.read_bytes()


async def test_codex_cleans_deleted_pages_after_a_retry(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start("codex")
    backend = suba.engine.backends["codex"]
    index = suba.home / "custom index"
    index.mkdir()
    monkeypatch.setenv("CODEX_SQLITE_HOME", str(index))
    history = [index / name for name in ("state_5.sqlite", "thread_history_1.sqlite")]
    for path in history:
        deleted_text(path)
    query = AsyncMock(side_effect=[
        (1, "Error: failed to delete session"), (1, "Error: cannot confirm session deletion without an interactive terminal"),
        (1, "Error: failed to delete session"), (1, "Error: No active or archived session found matching 'id'.")])
    monkeypatch.setattr(backend, "query", query)
    assert not await backend.forget("id", suba.home)
    assert await backend.forget("id", suba.home)
    for path in history:
        assert b"zanzibar" not in path.read_bytes()
        with closing(sqlite3.connect(path)) as db:
            assert db.execute("SELECT message FROM history").fetchall() == [("keep",)]
