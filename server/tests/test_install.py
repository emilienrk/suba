"""Setup, the service, the checks, the removal, and the relay to other services."""

import asyncio
import json
import os
import pty
import select
import subprocess
import sys
import threading
import time
from collections.abc import Iterator
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

import pytest

from suba import choose, cli, doctor, questions, setup, uninstall, updates
from suba.config import PushConfig, load
from suba.daemon import AlreadyRunning, Lock
from suba.paths import Paths
from suba.vault import GOOGLE_KEY, Vault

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


def answer(monkeypatch: pytest.MonkeyPatch, *answers: str) -> list[str]:
    """What the user types, a secret or not. Returns what is left of it."""
    left = list(answers)
    monkeypatch.setattr("sys.stdin.isatty", lambda: True)
    monkeypatch.setattr("builtins.input", lambda _: left.pop(0))
    monkeypatch.setattr("getpass.getpass", lambda _: left.pop(0))
    return left


def test_the_questions_write_the_settings(home: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    paths = Paths(home / "suba")
    paths.home.mkdir()
    key = home / "AuthKey_ABC1234567.p8"
    key.write_text("-----BEGIN PRIVATE KEY-----\n")
    left = answer(monkeypatch, "not an address", "suba.example.com/", "y", "1.access", "s3cret", str(home / "none.p8"), str(key),
                  "", "DEF1234567", "", "com.example.suba", "google")
    questions.ask(paths)
    config = load(paths)
    assert not left and (config.api.url, config.api.host) == ("https://suba.example.com", "0.0.0.0")
    assert config.api.headers == {"CF-Access-Client-Id": "1.access", "CF-Access-Client-Secret": "s3cret"}
    assert config.push == PushConfig(str(paths.home / "apns.p8"), "ABC1234567", "DEF1234567", "com.example.suba")
    assert (paths.home / "apns.p8").stat().st_mode & 0o777 == 0o600 == paths.env.stat().st_mode & 0o777
    assert "s3cret" not in paths.config.read_text() and Vault(paths).value(GOOGLE_KEY) == "google"
    assert not Vault(paths).names  # none of them is for the agents

    # Enter keeps everything, and - removes.
    before = paths.config.read_text(), paths.env.read_text()
    left = answer(monkeypatch, *[""] * 9)
    questions.ask(paths)
    assert not left and (paths.config.read_text(), paths.env.read_text()) == before
    left = answer(monkeypatch, "", "n", "-", "-", "-")
    questions.ask(paths)
    config = load(paths)
    assert not left and (config.api.host, config.api.headers, config.push) == ("127.0.0.1", {}, None)
    assert not paths.env.read_text()


def test_the_questions_keep_the_other_settings(home: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    paths = Paths(home / "suba")
    paths.home.mkdir()
    former = "# mine\nparallel: 2\napi:\n  port: 9000\n  headers: {X-Mine: a, CF-Access-Client-Id: '${CF_ID}', CF-Access-Client-Secret: '${CF_SECRET}'}\n"
    paths.config.write_text(former)
    paths.env.write_text("# mine\nCF_ID=1\nCF_SECRET=2\n")
    left = answer(monkeypatch, "https://suba.example.com", "", "", "", "", "")
    questions.ask(paths)
    config = load(paths)
    assert not left and (config.parallel, config.api.port) == (2, 9000)
    assert config.api.headers == {"X-Mine": "a", "CF-Access-Client-Id": "1", "CF-Access-Client-Secret": "2"}
    assert (paths.home / "config.yaml.old").read_text() == former and "# mine" in paths.env.read_text()


def test_a_list_to_tick() -> None:
    def ticked(*keys: bytes) -> str:
        terminal, entry = pty.openpty()
        code = "from suba.choose import choose; print(choose('Which ones?', ['one', 'two', 'three']))"
        child = subprocess.Popen([sys.executable, "-c", code], stdin=entry, stdout=entry, stderr=entry, env={**os.environ, "TERM": "xterm"})
        os.close(entry)
        shown = b""
        while b"three" not in shown:
            shown += os.read(terminal, 1000)
        for key in keys:
            os.write(terminal, key)
            time.sleep(0.05)
        while select.select([terminal], [], [], 5)[0]:
            try:
                more = os.read(terminal, 1000)
            except OSError:  # Linux, once the child is gone
                break
            shown += more
            if not more:
                break
        child.wait(5)
        os.close(terminal)
        return shown.decode()

    assert "[0]" in ticked(b"\r")
    assert "[]" in ticked(b"q")
    assert "[1]" in ticked(b"\x1b", b"[", b"B\r")
    assert "[0, 2]" in ticked(b"31\r")
    assert "[]" in ticked(b"22\r")
    shown = ticked(b" \x1b[B\x1b[B \r")
    assert "[0, 2]" in shown and "❯ 3  [x] three" in shown
    assert "[1]" in ticked(b"\x1b[A\x1b[A\x1b[A \r")
    assert "KeyboardInterrupt" in ticked(b" \x03")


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

    left = answer(monkeypatch, "")
    monkeypatch.setattr(setup, "choose", lambda _, options, skip_first=False: [] if skip_first else [options.index("Codex")])
    monkeypatch.setattr(subprocess, "run", install)
    assert await setup.setup(Paths(home / "suba")) == 0
    output = capsys.readouterr().out
    assert len(installed) == 1 and "https://chatgpt.com/codex/install.sh" in installed[0]
    assert not left and "✓ Codex: ready" in output and "`suba setup` again" in output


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


def test_plain_menu(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TERM", "dumb")
    left = answer(monkeypatch, "7", "a", "1, 3 1", "")
    assert choose.choose("Agents", ["A", "B", "C"]) == [0, 2]
    assert choose.choose("Agents", ["A", "B"]) == []
    assert not left


async def test_return_to_setup(home: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    paths = Paths(home)
    original = "# leave me alone\napi: {url: https://example.com}\n"
    paths.config.write_text(original)
    paths.env.write_text("OTHER=test\n")
    answer(monkeypatch)
    menus = []

    def select_first(title: str, options: list[str], *, skip_first: bool = False) -> list[int]:
        assert not skip_first
        menus.append(options)
        return [0] if len(menus) == 1 else []

    monkeypatch.setattr(setup, "choose", select_first)
    assert await setup.setup(paths) == 0
    assert menus[0][0] == "Install agents" and "Codex" in menus[1]
    assert paths.config.read_text() == original and paths.env.read_text() == "OTHER=test\n"


async def test_install_by_name(home: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
    paths = Paths(home)
    paths.config.write_text("backends: {agy: {enabled: false}, claude: {path: /missing/claude}}")
    calls = []

    def install(command: list[str], **_: object) -> subprocess.CompletedProcess[bytes]:
        calls.append(command[-1])
        return subprocess.CompletedProcess(command, 1)

    monkeypatch.setattr(subprocess, "run", install)
    assert await setup.install(paths, ["agy", "claude"]) == 1
    assert not calls
    assert await setup.install(paths, ["codex", "codex"]) == 1
    assert len(calls) == 1 and "chatgpt.com/codex" in calls[0]
    binary = home / ".local/bin/codex"
    binary.parent.mkdir(parents=True)
    binary.write_text('#!/bin/sh\n[ "$1" = --version ] || exit 1\necho "codex 1.0"\n')
    binary.chmod(0o700)
    assert await setup.install(paths, ["codex"]) == 0
    assert len(calls) == 1 and "Reconnecter" in capsys.readouterr().out


@pytest.mark.parametrize("fails", [True, False])
async def test_cli_update(suba: Harness, monkeypatch: pytest.MonkeyPatch, fails: bool, capsys: pytest.CaptureFixture[str]) -> None:
    assert cli._run("status", suba.paths) == 1
    assert cli._run("update", suba.paths) == 1
    await suba.start()
    for backend in suba.engine.backends.values():
        monkeypatch.setattr(backend.settings, "enabled", False)

    async def capture(command: list[str], **_: object) -> tuple[int, str]:
        if fails and "pull" in command:
            return 1, "cannot pull"
        return 0, "abcd"

    monkeypatch.setattr(updates, "capture", capture)
    assert await asyncio.to_thread(cli._run, "status", suba.paths) == 0
    assert await asyncio.to_thread(cli._run, "update", suba.paths) == int(fails)
    assert ("cannot pull" if fails else "✓ suba") in capsys.readouterr().out


async def test_setup_only_google(home: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    paths = Paths(home)
    original = "# keep this\napi: {url: https://example.com}\n"
    paths.config.write_text(original)
    monkeypatch.setenv("TERM", "dumb")
    left = answer(monkeypatch, "5", "voice-key")
    assert await setup.setup(paths) == 0
    assert not left and Vault(paths).value(GOOGLE_KEY) == "voice-key" and paths.config.read_text() == original


def test_logs(home: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    calls = []

    def journal(command: list[str], **_: object) -> subprocess.CompletedProcess[bytes]:
        calls.append(command)
        return subprocess.CompletedProcess(command, 0)

    monkeypatch.setattr(subprocess, "run", journal)
    monkeypatch.setattr(sys, "argv", ["suba", "logs", "-f"])
    with pytest.raises(SystemExit) as exit:
        cli.main()
    assert exit.value.code == 0 and calls == [["journalctl", "--user", "-u", "suba.service", "-n", "50", "--no-pager", "--follow"]]
