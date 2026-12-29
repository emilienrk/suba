"""Settings: config.yaml and .env, validated against the dataclasses below. Unknown keys are errors."""

import json
import os
import re
from dataclasses import dataclass, field, replace
from pathlib import Path
from zoneinfo import ZoneInfo

import yaml

from . import cron, sealed
from .files import read_text
from .paths import Paths
from .shapes import ShapeError, build

BACKENDS = ("claude", "agy", "opencode", "codex")
EFFORTS = ("none", "low", "medium", "high", "xhigh", "max")
MCP_NAME = re.compile(r"[A-Za-z0-9_-]+")
VARIABLE = re.compile(r"\$\{(\w+)\}")
CHIRP_VOICE = re.compile(r"(?P<language>[A-Za-z0-9-]+)-Chirp3-HD-\w+")  # Google's


class ConfigError(Exception):
    """A setting is missing or wrong; the message says which one."""


@dataclass
class BackendConfig:
    enabled: bool = True
    path: str | None = None
    extra_args: list[str] = field(default_factory=list)


@dataclass
class Fallback:
    backend: str
    model: str


@dataclass
class McpServer:
    command: str | None = None
    args: list[str] = field(default_factory=list)
    env: dict[str, str] = field(default_factory=dict)
    url: str | None = None
    headers: dict[str, str] = field(default_factory=dict)
    backends: list[str] | None = None

    def expanded(self, secrets: dict[str, str]) -> McpServer:
        """With the value of each ${NAME}. Raises KeyError for a name that has none."""
        def expand(text: str) -> str:
            return VARIABLE.sub(lambda match: secrets[match[1]], text)

        return replace(self, command=expand(self.command) if self.command else None,
                       url=expand(self.url) if self.url else None, args=[expand(arg) for arg in self.args],
                       env={key: expand(value) for key, value in self.env.items()},
                       headers={key: expand(value) for key, value in self.headers.items()})


@dataclass
class Relay:
    url: str
    headers: dict[str, str] = field(default_factory=dict)


@dataclass
class ApiConfig:
    host: str = "127.0.0.1"
    port: int = 8766
    url: str | None = None
    headers: dict[str, str] = field(default_factory=dict)
    relay: dict[str, Relay] = field(default_factory=dict)


@dataclass
class Webhook:
    prompt: str = ""
    agent: str | None = None


@dataclass
class UpdatesConfig:
    enabled: bool = True
    schedule: str = "0 4 * * *"


@dataclass
class PushConfig:
    key: str
    key_id: str
    team_id: str
    topic: str


@dataclass
class GoogleVoiceConfig:
    voice: str = "fr-FR-Chirp3-HD-Kore"
    speed: float = 1.0
    monthly_characters: int = 900_000


@dataclass
class Config:
    parallel: int = 4
    api: ApiConfig = field(default_factory=ApiConfig)
    push: PushConfig | None = None
    backends: dict[str, BackendConfig] = field(default_factory=dict)
    fallback: Fallback | None = None
    mcp_servers: dict[str, McpServer] = field(default_factory=dict)
    projects_dir: str = "~/projects"
    timezone: str | None = None
    turn_timeout_minutes: int = 60
    stt_model: str = "small"
    google_voice: GoogleVoiceConfig = field(default_factory=GoogleVoiceConfig)
    webhooks: dict[str, Webhook] = field(default_factory=dict)
    memory_review: bool = True
    updates: UpdatesConfig = field(default_factory=UpdatesConfig)

    @property
    def tz(self) -> ZoneInfo:
        return ZoneInfo(self.timezone or "UTC")

    @property
    def projects(self) -> Path:
        return Path(self.projects_dir).expanduser()

    @property
    def enabled_backends(self) -> list[str]:
        return [name for name in BACKENDS if self.backends[name].enabled]


def load(paths: Paths) -> Config:
    """The validated settings. Raises ConfigError."""
    try:
        raw = yaml.safe_load(read_text(paths.config) or "") or {}
    except yaml.YAMLError as error:
        raise ConfigError(f"config.yaml is not valid YAML: {error}") from error
    try:
        config: Config = build(Config, raw)
    except ShapeError as error:
        raise ConfigError(str(error)) from error
    config.mcp_servers = added_mcp_servers(paths) | config.mcp_servers
    config.timezone = config.timezone or _system_timezone()
    for name in BACKENDS:
        config.backends.setdefault(name, BackendConfig())
    secrets = load_env(paths.env)
    if config.api.headers:
        secrets.update({name: entry.value for name, entry in sealed.read(paths).items() if entry.kind == "variable"})
    try:
        config.api.headers = {key: VARIABLE.sub(lambda match: secrets[match[1]], value)
                              for key, value in config.api.headers.items()}
    except KeyError as error:
        raise ConfigError(f"api.headers: there is no {error.args[0]} in .env") from error
    _validate(config)
    return config


def added_mcp_servers(paths: Paths) -> dict[str, McpServer]:
    """Those that the user let an agent add. Raises ConfigError."""
    try:
        added: dict[str, McpServer] = build(dict[str, McpServer], json.loads(read_text(paths.mcp) or "{}"))
    except ValueError as error:
        raise ConfigError(f"mcp.json: {error}") from error
    return added


def load_env(path: Path) -> dict[str, str]:
    values = {}
    for line in (read_text(path) or "").splitlines():
        key, separator, value = line.strip().removeprefix("export ").partition("=")
        if separator and not key.startswith("#"):
            value = value.strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
                value = value[1:-1]
            values[key.strip()] = value
    return values


def _validate(config: Config) -> None:
    for name in config.backends:
        _check_backend(name, "backends")
    if not config.enabled_backends:
        raise ConfigError("backends: every one is disabled")
    if config.parallel < 1:
        raise ConfigError("parallel: must be at least 1")
    if config.api.url is not None and not re.match(r"https?://[^/]", config.api.url):
        raise ConfigError("api.url: expected an address such as https://suba.example.com")
    if config.fallback:
        _check_backend(config.fallback.backend, "fallback.backend")
        if config.fallback.backend not in config.enabled_backends or not config.fallback.model.strip():
            raise ConfigError("fallback: choose an enabled backend and a non-empty model")
    try:
        ZoneInfo(config.timezone or "")
    except (KeyError, OSError, ValueError) as error:
        raise ConfigError(f"timezone: unknown time zone {config.timezone!r}") from error
    if config.turn_timeout_minutes < 1:
        raise ConfigError("turn_timeout_minutes: must be at least 1")
    if not CHIRP_VOICE.fullmatch(config.google_voice.voice):
        raise ConfigError("google_voice.voice: expected a Chirp 3 HD voice, such as fr-FR-Chirp3-HD-Kore")
    if not 0.25 <= config.google_voice.speed <= 2:
        raise ConfigError("google_voice.speed: from 0.25 to 2")
    for name, server in config.mcp_servers.items():
        check_mcp_server(name, server)
    try:
        cron.parse(config.updates.schedule)
    except ValueError as error:
        raise ConfigError(f"updates.schedule: {error}") from error


def _check_backend(name: str, where: str) -> None:
    if name not in BACKENDS:
        raise ConfigError(f"{where}: unknown backend {name!r} (known: {', '.join(BACKENDS)})")


def check_mcp_server(name: str, server: McpServer) -> None:
    """Raises ConfigError."""
    where = f"mcp_servers.{name}"
    if name == "suba" or not MCP_NAME.fullmatch(name):
        raise ConfigError(f"{where}: this name is reserved or has characters other than letters, digits, _ and -")
    if (server.command is None) == (server.url is None):
        raise ConfigError(f"{where}: set either command or url")
    for backend in server.backends or ():
        _check_backend(backend, f"{where}.backends")


def _system_timezone() -> str:
    for candidate in (os.environ.get("TZ", ""), _localtime_link()):
        try:
            ZoneInfo(candidate)
        except (KeyError, OSError, ValueError):
            continue
        return candidate
    return "UTC"


def _localtime_link() -> str:
    return str(Path("/etc/localtime").resolve()).rpartition("zoneinfo/")[2]
