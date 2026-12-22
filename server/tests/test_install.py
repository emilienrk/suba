"""Setup, the service, the checks, the removal, and the relay to other services."""

import json
import subprocess
import threading
from collections.abc import Iterator
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

import pytest

from suba import cli, doctor, setup, uninstall
from suba.config import load
from suba.daemon import AlreadyRunning, Lock
from suba.paths import Paths

from .conftest import Harness
from .test_api import refused


@pytest.fixture
def home(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path / "config"))
    monkeypatch.setenv("PATH", "/usr/bin:/bin")
    monkeypatch.setattr("sys.stdin.isatty", lambda: False)
    return tmp_path


@pytest.mark.parametrize("command", ["setup", "run", "pair"])
def test_root_is_refused(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, command: str) -> None:
    monkeypatch.setattr("os.geteuid", lambda: 0)
    with pytest.raises(SystemExit, match="normal user, not root"):
        cli._run(command, Paths(tmp_path))
    assert not list(tmp_path.iterdir())


async def test_setup_alone(home: Path) -> None:
    paths = Paths(home / "suba")
    assert await setup.setup(paths) == 0
    assert (paths.home.stat().st_mode & 0o777, paths.env.stat().st_mode & 0o777) == (0o700, 0o600)
    assert load(paths) == load(Paths(home / "nothing")) and not paths.workspace.exists()


async def test_setup_next_to_subpilot(home: Path) -> None:
    former = home / ".subpilot" / "workspace"
    (former / "skills" / "backup").mkdir(parents=True)
    (former / "skills" / "backup" / "SKILL.md").write_text("Do it.")
    for name in ("USER.md", "MEMORY.md", "SOUL.md"):
        (former / name).write_text(f"{name} of subpilot")
    paths = Paths(home / "suba")
    assert await setup.setup(paths) == 0
    assert (paths.workspace / "USER.md").read_text() == "USER.md of subpilot"
    assert (paths.agent("assistant") / "SOUL.md").read_text() == "SOUL.md of subpilot"
    assert (paths.skills / "backup" / "SKILL.md").is_file() and not load(paths).updates.enabled
    (paths.workspace / "USER.md").write_text("mine")
    await setup.setup(paths)
    assert (paths.workspace / "USER.md").read_text() == "mine"  # once only


async def test_setup_installs_the_missing_agents(home: Path, monkeypatch: pytest.MonkeyPatch,
                                                 capsys: pytest.CaptureFixture[str]) -> None:
    installed: list[str] = []

    def install(command: list[str], **_: object) -> subprocess.CompletedProcess[bytes]:
        installed.append(command[-1])
        file = home / ".local/bin/codex"
        file.parent.mkdir(parents=True)
        file.write_text("#!/bin/sh\necho 'codex 1.0'\n")
        file.chmod(0o700)
        return subprocess.CompletedProcess(command, 0)

    answers = iter(["codex gpt", ""])
    monkeypatch.setattr("builtins.input", lambda _: next(answers))
    monkeypatch.setattr("sys.stdin.isatty", lambda: True)
    monkeypatch.setattr(subprocess, "run", install)
    assert await setup.setup(Paths(home / "suba")) == 0
    output = capsys.readouterr().out
    assert len(installed) == 1 and "https://chatgpt.com/codex/install.sh" in installed[0]
    assert "✓ Codex: ready" in output and "no agent 'gpt'" in output


def test_service(home: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
    commands: list[str] = []

    def succeeds(command: list[str]) -> bool:
        commands.append(" ".join(command))
        return command[0] != "loginctl"

    monkeypatch.setattr(setup, "_succeeds", succeeds)
    monkeypatch.setenv("PATH", "/a/bin:/b%c")
    assert setup.service(Paths(home / "suba")) == 1
    unit = (home / "config/systemd/user/suba.service").read_text()
    assert 'Environment="PATH=/a/bin:/b%%c"' in unit and "-m suba run" in unit
    assert "systemctl --user enable suba.service" in commands
    assert "run it yourself: loginctl enable-linger" in capsys.readouterr().err


@pytest.mark.parametrize(("answers", "left"), [
    (["1"], {".env", "data.db", "agents", "mine.txt"}), (["2", "yes"], {"mine.txt"}),
    (["2", "no"], {".env", "data.db", "agents", "mine.txt", "app"}), ([""], {".env", "data.db", "agents", "mine.txt", "app"})])
def test_uninstall(home: Path, monkeypatch: pytest.MonkeyPatch, answers: list[str], left: set[str]) -> None:
    commands: list[str] = []
    replies = iter(answers)
    monkeypatch.setattr("builtins.input", lambda _: next(replies))
    monkeypatch.setattr(subprocess, "run", lambda command, **_: commands.append(" ".join(command)))
    paths = Paths(home / "suba")
    command, unit = home / ".local/bin/suba", home / "config/systemd/user/suba.service"
    for directory in (paths.agents, paths.home / "app/bin", command.parent, unit.parent):
        directory.mkdir(parents=True)
    for file in (paths.env, paths.database, paths.home / "mine.txt", paths.home / "app/bin/suba"):
        file.touch()
    unit.write_text(f'Environment="SUBA_HOME={paths.home}"')
    command.symlink_to(paths.home / "app/bin/suba")
    removed = "app" not in left
    assert uninstall.uninstall(paths) == (0 if removed else 1)
    assert {path.name for path in paths.home.iterdir()} == left
    assert command.is_symlink() is unit.exists() is not removed
    assert any("disable --now suba.service" in line for line in commands) is removed


def test_uninstall_refuses_while_the_server_runs(home: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    paths = Paths(home / "suba")
    paths.agents.mkdir(parents=True)
    monkeypatch.setattr("builtins.input", lambda _: "1")
    with Lock(paths.lock), pytest.raises(AlreadyRunning):
        uninstall.uninstall(paths)
    assert paths.agents.is_dir()


async def test_doctor(suba: Harness) -> None:
    suba.mode("codex", "logged-out")
    suba.mode("opencode", "old")
    suba.configure(backends={"agy": {"enabled": False}})
    suba.paths.env.chmod(0o644)

    async def levels(url: str | None = None) -> dict[str, str]:
        config = load(suba.paths)
        config.api.url = url
        backends = suba.engine.backends if hasattr(suba, "suba") else {}
        return {check.text: check.level for check in await doctor.report(config, suba.paths, backends)}

    assert (await levels())["the server is not running"] == "problem"
    await suba.start()
    found = await levels()
    assert found["the server is running"] == "ok" and found["Claude 2.1.351, signed in"] == "ok"
    assert found["Codex: not logged in"] == "problem" and found["Antigravity: not installed, or disabled"] == "warning"
    assert any("too old" in text for text in found) and any("chmod 600" in text for text in found)
    suba.paths.env.chmod(0o600)
    url = f"http://127.0.0.1:{suba.suba.port}"
    text = next(text for text, level in (await levels(url)).items() if url in text and level == "ok")
    assert "its stream starts in" in text and suba.store.devices() == []
    assert any(level == "problem" and "127.0.0.1:9" in text for text, level in (await levels("http://127.0.0.1:9")).items())
    client = await suba.client()
    assert "checks" not in await client.call("GET", "/status")
    assert (await client.call("GET", "/status?checks=1"))["checks"][0] == {"level": "ok", "text": "the server is running"}


# ── relay ──


@pytest.fixture
def neighbour() -> Iterator[tuple[int, list[dict[str, object]]]]:
    """Another service of the local network."""
    seen: list[dict[str, object]] = []

    class Handler(BaseHTTPRequestHandler):
        def _answer(self) -> None:
            body = self.rfile.read(int(self.headers.get("content-length", 0)))
            seen.append({"method": self.command, "path": self.path, "headers": dict(self.headers), "body": body.decode()})
            content = json.dumps({"ok": True}).encode()
            self.send_response(404 if "missing" in self.path else 200)
            for name, value in (("Content-Type", "application/json"), ("Content-Length", str(len(content))), ("Set-Cookie", "a=b")):
                self.send_header(name, value)
            self.end_headers()
            self.wfile.write(content)

        do_GET = do_POST = do_DELETE = _answer

        def log_message(self, *_: object) -> None:
            pass

    server = HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    yield server.server_port, seen
    server.shutdown()


async def test_relay(suba: Harness, neighbour: tuple[int, list[dict[str, object]]]) -> None:
    port, seen = neighbour
    suba.configure("PAGES=0123456789\n", api={"port": 0, "relay": {
        "pages": {"url": f"http://127.0.0.1:{port}/base/", "headers": {"Authorization": "Bearer ${PAGES}"}},
        "gone": {"url": "http://127.0.0.1:9"}, "locked": {"url": "http://127.0.0.1:9", "headers": {"A": "${NOPE}"}}}})
    await suba.start()
    client = await suba.client()
    response = await client.http.post("/relay/pages/api/list?q=a%20b", json={"x": 1})
    assert response.json() == {"ok": True} and "set-cookie" not in response.headers
    assert (seen[0]["method"], seen[0]["path"], seen[0]["body"]) == ("POST", "/base/api/list?q=a%20b", '{"x":1}')
    headers = {name.lower(): value for name, value in seen[0]["headers"].items()}  # type: ignore[attr-defined]
    assert headers["authorization"] == "Bearer 0123456789" and client.http.headers["authorization"] not in headers.values()
    assert (await client.http.get("/relay/pages/missing")).status_code == 404
    await refused(client.call("GET", "/relay/nope/x"), "not_found", 404)
    await refused(client.call("GET", "/relay/gone/x"), "unreachable", 502)
    await refused(client.call("GET", "/relay/locked/x"), "unavailable", 501)
    await refused(client.call("GET", "/relay/pages/a/%2e%2e/%2e%2e/secret"), "invalid", 400)
    del client.http.headers["Authorization"]
    await refused(client.call("GET", "/relay/pages/x"), "unauthorized", 401)
    assert len(seen) == 2
