"""Pure parts: configuration, cron, files, and how the work of an agent is described."""

import asyncio
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import pytest

from suba import cron, voice
from suba.backends.base import describe
from suba.config import ConfigError, load, load_env
from suba.conversation import Recorder
from suba.daemon import AlreadyRunning, Lock
from suba.events import Events
from suba.files import write_atomic
from suba.paths import Paths
from suba.run import Action
from suba.store import Store
from suba.visible import Mask

PARIS = ZoneInfo("Europe/Paris")


def write(tmp_path: Path, config: str) -> Paths:
    paths = Paths(tmp_path)
    paths.config.write_text(config)
    return paths


def test_the_example_lists_the_default_settings(tmp_path: Path) -> None:
    example = (Path(__file__).parent.parent / "config.example.yaml").read_text()
    assert load(write(tmp_path, example)) == load(write(tmp_path, ""))


def test_the_headers_of_the_address_come_from_the_secrets(tmp_path: Path) -> None:
    paths = write(tmp_path, "api: {headers: {CF-Access-Client-Id: '${ID}', X-Plain: a}}")
    with pytest.raises(ConfigError, match=r"no ID in \.env"):
        load(paths)
    paths.env.write_text("ID=1.access\n")
    assert load(paths).api.headers == {"CF-Access-Client-Id": "1.access", "X-Plain": "a"}


def test_an_empty_config_works(tmp_path: Path) -> None:
    assert load(write(tmp_path, "# nothing\n")).enabled_backends == ["claude", "agy", "opencode", "codex"]


@pytest.mark.parametrize(("text", "message"), [
    ("nonsense: 1", "unknown key nonsense"), ("fallback: {loud: yes}", "unknown key fallback.loud"),
    ("backends: {gpt: {}}", "unknown backend 'gpt'"), ("parallel: 0", "parallel"), ("parallel: many", "expected int"),
    ("backends: {claude: {enabled: maybe}}", "backends.claude.enabled: expected bool"),
    ("backends: {claude: {enabled: false}, agy: {enabled: false}, opencode: {enabled: false}, codex: {enabled: false}}",
     "every one is disabled"),
    ("timezone: Mars/Base", "unknown time zone"), ("a: [", "not valid YAML"), ("- a", "expected a mapping"),
    ("turn_timeout_minutes: 0", "turn_timeout_minutes"), ("mcp_servers: {x: {}}", "set either command or url"),
    ("mcp_servers: {suba: {url: x}}", "reserved"), ("mcp_servers: {x: {url: x, backends: [gpt]}}", "mcp_servers.x.backends"),
    ("fallback: {backend: codex}", "fallback"), ("fallback: {backend: bogus, model: x}", "fallback.backend"),
    ("fallback: {backend: agy, model: ''}", "fallback"), ("google_voice: {voice: fr-FR-X}", "google_voice.voice"),
    ("google_voice: {speed: 3}", "google_voice.speed"), ("google_voice: {monthly_characters: lots}", "expected int")])
def test_config_errors(tmp_path: Path, text: str, message: str) -> None:
    with pytest.raises(ConfigError) as raised:
        load(write(tmp_path, text))
    assert message in str(raised.value)


def test_values_of_secrets(tmp_path: Path) -> None:
    server = load(write(tmp_path, "mcp_servers: {x: {url: 'https://x', headers: {A: 'Bearer ${K}'}}}")).mcp_servers["x"]
    (tmp_path / ".env").write_text("K='secret'\n# comment\nexport B=2\n")
    assert load_env(tmp_path / ".env") == {"K": "secret", "B": "2"}
    assert server.expanded({"K": "secret"}).headers == {"A": "Bearer secret"} and server.headers == {"A": "Bearer ${K}"}
    with pytest.raises(KeyError):
        server.expanded({})


def local(text: str) -> datetime:
    return datetime.fromisoformat(text).replace(tzinfo=PARIS)


@pytest.mark.parametrize(("expression", "after", "expected"), [
    ("0 8 * * *", "2026-06-01 07:00", "2026-06-01 08:00"), ("0 8 * * *", "2026-06-01 08:00", "2026-06-02 08:00"),
    ("*/15 9-10 * * mon-fri", "2026-06-05 10:45", "2026-06-08 09:00"), ("0 0 29 2 *", "2026-03-01 00:00", "2028-02-29 00:00"),
    ("0 9 13 * 5", "2026-06-06 00:00", "2026-06-12 09:00"), ("0 20 * * 0", "2026-12-17 12:00", "2026-12-20 20:00"),
    ("0 9 * * fri-sun", "2026-06-06 10:00", "2026-06-07 09:00"), ("@daily", "2026-06-01 07:00", "2026-06-02 00:00"),
    # 29 March 2026: 02:00 to 03:00 does not exist. 25 October: 02:00 to 03:00 happens twice.
    ("30 2 * * *", "2026-03-28 12:00", "2026-03-29 03:30"), ("0 8 * * *", "2026-03-28 08:00", "2026-03-29 08:00"),
    ("30 2 * * *", "2026-10-24 12:00", "2026-10-25 02:30")])
def test_cron(expression: str, after: str, expected: str) -> None:
    assert cron.parse(expression).next_after(local(after), PARIS) == local(expected).astimezone(UTC)


def test_cron_runs_once_or_every_hour_when_the_clock_goes_back() -> None:
    first = datetime(2026, 10, 25, 0, 30, tzinfo=UTC)  # 02:30 summer time
    daily = cron.parse("30 2 * * *").next_after(first, PARIS)
    assert daily.astimezone(PARIS).day == 26
    assert cron.parse("30 * * * *").next_after(first, PARIS) == datetime(2026, 10, 25, 1, 30, tzinfo=UTC)


@pytest.mark.parametrize("expression", ["", "* * * *", "60 * * * *", "a * * * *", "*/0 * * * *", "5-1 * * * *"])
def test_cron_errors(expression: str) -> None:
    with pytest.raises(ValueError, match=r"cron expression|range|cannot read"):
        cron.parse(expression)


def test_cron_that_never_comes() -> None:
    with pytest.raises(ValueError, match="never runs"):
        cron.parse("0 0 31 2 *").next_after(local("2026-01-01 00:00"), PARIS)


@pytest.mark.parametrize(("tool", "parameters", "kind", "label"), [
    ("Bash", {"command": "ls  -l\n/tmp"}, "shell", "ls -l /tmp"), ("run_command", {"CommandLine": "df"}, "shell", "df"),
    ("Read", {"file_path": str(Path.home() / "a.txt")}, "read", "~/a.txt"), ("Grep", {"pattern": "x"}, "read", "x"),
    ("Edit", {"file_path": "/a"}, "edit", "/a"), ("WebSearch", {"query": "cats"}, "web", "cats"),
    ("read_url_content", {"Url": "https://x"}, "web", "https://x"), ("Task", {"description": "Look"}, "agent", "Look"),
    ("Skill", {"skill": "backup"}, "skill", "backup"), ("TodoWrite", {"todos": []}, "tool", "TodoWrite"),
    ("mcp__mail__search", {"query": "bill"}, "tool", "mcp__mail__search bill"), (None, None, "tool", "?")])
def test_actions(tool: str | None, parameters: object, kind: str, label: str) -> None:
    action = describe(tool, parameters)
    assert (action.kind, action.label) == (kind, label)


def test_a_long_action_keeps_its_whole_text(tmp_path: Path) -> None:
    command = "echo " + "x" * 5000
    with closing(Store(tmp_path / "data.db", print)) as store:
        store.add_agent("a", "A", "claude")
        store.add_conversation("c", "a", "Title")
        recorder = Recorder(store, Events(), store.begin("answer", "c", "chat", "claude", None).id, Mask(["12345678x"]))
        recorder.action_started("1", describe("Bash", {"command": command}))
        recorder.action_started("2", describe("Bash", {"command": "ls"}))
        # Masked before it is cut: the label would otherwise end with half a secret.
        recorder.action_started("3", describe("Bash", {"command": "echo " + "y" * 68 + " 12345678x"}))
        first, second, third = store.steps("answer")
    assert len(first.label) == 80 and first.label.endswith("…") and first.detail == command[:4000]
    assert (second.label, second.detail) == ("ls", "")
    assert "1234" not in third.label + third.detail and third.label.endswith("•••")


async def test_what_an_attempt_wrote_is_withdrawn_live_when_another_begins(tmp_path: Path) -> None:
    events = Events()
    with closing(Store(tmp_path / "data.db", events.publish)) as store:
        store.add_agent("a", "A", "claude")
        store.add_conversation("c", "a", "Title")
        answer = store.begin("answer", "c", "chat", "claude", None)
        app = events.subscribe()
        recorder = Recorder(store, events, answer.id)
        recorder.text(1, "Let me look")
        recorder.action_started("t", Action("shell", "ls"))
        recorder.action_ended("t", Action("shell", "ls"), ok=True)
        recorder.text(2, "It is ")
        recorder.text(2, "up")
        recorder.answered("It is up")
        recorder.text(3, "And more")
        assert recorder.answer == "It is up\n\nAnd more"
        recorder.restarted()
        assert recorder.answer == ""
        recorder.text(1, "It is down")
        shown: dict[int, str] = {}
        for data in [event.data for event in await app.next()]:
            text = data.get("text", shown.get(data["step"], "") + data.get("add", ""))
            shown[data["step"]] = data["action"]["label"] if "action" in data else text
        assert {step: text for step, text in shown.items() if text} == {1: "Let me look", 2: "ls", 4: "It is down"}
        assert [(step.n, step.kind) for step in store.steps(answer.id)] == [(1, "text"), (2, "shell")]


def test_writes_at_the_same_time(tmp_path: Path) -> None:
    """The defect of subpilot: all of them used the same temporary file."""
    file = tmp_path / "AGENTS.md"
    with ThreadPoolExecutor(8) as pool:
        list(pool.map(lambda number: write_atomic(file, f"{number}" * 1000), range(400)))
    assert len(set(file.read_text())) <= 3 and list(tmp_path.iterdir()) == [file]


def test_only_one_server_for_a_home(tmp_path: Path) -> None:
    lock = tmp_path / "daemon.lock"
    with Lock(lock), pytest.raises(AlreadyRunning), Lock(lock):
        pass
    with Lock(lock):
        pass


def test_voice_without_its_extras(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(voice, "find_spec", lambda name: None)
    assert asyncio.run(voice.transcribe(tmp_path / "note.ogg", "small")) == ""
