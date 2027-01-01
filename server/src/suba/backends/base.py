"""What suba needs to know about a CLI. One subclass for each."""

import asyncio
import os
import re
import shutil
import sqlite3
import time
from abc import ABC, abstractmethod
from collections.abc import Callable
from contextlib import closing
from pathlib import Path
from typing import Any, ClassVar

from ..config import Config
from ..paths import Paths
from ..process import agent_environment, capture
from ..run import Access, Action, Failure, Run
from ..usage import Context, Tokens, Window

_PARAMETERS = ("command", "CommandLine", "file_path", "filePath", "AbsolutePath", "TargetFile", "url", "Url", "query",
               "Query", "pattern", "Pattern", "path", "SearchPath", "DirectoryPath", "name", "skill", "description",
               "prompt", "question", "text", "code")
# What a tool does, from its name: the first match wins. The CLIs rename their tools too often for a list of names.
_KINDS = tuple((kind, re.compile(pattern, re.I)) for kind, pattern in (
    ("tool", r"^mcp__|\.|todo"), ("agent", r"^(?:task|agent|\w*subagent)$"), ("skill", r"^skill$"),
    ("shell", r"bash|shell|command|terminal"), ("web", r"web|url|browser"), ("edit", r"edit|write|replace|patch"),
    ("read", r"read|view|glob|grep|find|search|list")))
_MODELS_TTL_S = 3600
SIGNED_IN_BY_KEY = "signed in with an API key, which is billed apart from any subscription"


class Backend(ABC):
    name: ClassVar[str]
    label: ClassVar[str]
    live_input: ClassVar[bool] = False  # takes messages on stdin while it works; the others are paused and resumed
    withholds: ClassVar[tuple[str, ...]] = ("terminal", "web")  # the rights that it can be deprived of
    # The variables that make it work without its subscription, or send its requests elsewhere: it never gets them. Only
    # those that its documentation tells of: a key for something else is for the scripts of the agent.
    replacing: ClassVar[tuple[str, ...]] = ()
    can_fork: ClassVar[bool] = False  # a new session can start from a copy of another
    last_event: ClassVar[str] = ""  # the type of its result, for a CLI that then waits for more instead of exiting
    hears_audio: ClassVar[bool] = False
    expands_commands: ClassVar[bool] = False  # runs /commands and /skills itself in unattended mode
    reads_blank_line: ClassVar[bool] = False  # after one, it takes a text that begins with / as it is
    forwarded: ClassVar[tuple[str, ...]] = ()  # the CLI's own commands that are work, not settings
    logins: ClassVar[dict[str, tuple[str, ...]]]  # account -> the CLI's login command, which prints a link
    has_providers: ClassVar[bool] = False  # it also works with the API keys of several providers: see providers.py
    login_takes_code: ClassVar[bool] = False  # the page gives a code to write on the command's stdin
    installer: ClassVar[str]  # the official install script
    suggestions: ClassVar[dict[str, str]] = {}
    light: ClassVar[re.Pattern[str]] = re.compile(r"\b(?:mini|nano|haiku|flash)\b")  # its cheap models, by their name
    oldest_version: ClassVar[int] = 0  # the first major version that suba can drive
    update_command: ClassVar[tuple[str, ...]] = ("update",)
    failures: ClassVar[tuple[tuple[Failure, re.Pattern[str]], ...]]  # the first match wins

    def __init__(self, config: Config, paths: Paths) -> None:
        self.config = config
        self.settings = config.backends[self.name]
        self.paths = paths
        self.added_providers: Callable[[], dict[str, Any]] = dict  # those of the user: see providers.py
        self.last_models: dict[str, str] = {}
        self.details: dict[str, dict[str, str]] = {}  # by model, when it has several providers: see docs/api.md
        self._models_at = 0.0

    # ── running it ──

    def find_binary(self) -> str | None:
        """None when it is not installed, or disabled."""
        if not self.settings.enabled:
            return None
        name = str(Path(self.settings.path).expanduser()) if self.settings.path else self.name
        # First where the official installers put them: an older copy may remain elsewhere.
        official = [str(Path.home() / directory) for directory in (".opencode/bin", ".local/bin")]
        return shutil.which(name, path=os.pathsep.join([*official, os.environ.get("PATH", "")]))

    @abstractmethod
    async def command(self, run: Run, prompt: str) -> tuple[list[str], str | None]:
        """(arguments, what to write on stdin) for this run."""

    def environment(self, env: dict[str, str], access: Access = Access()) -> dict[str, str]:  # noqa: B008
        """From that of the turn, which holds the secrets of the agent."""
        return {name: value for name, value in env.items() if name not in self.replacing}

    @abstractmethod
    def on_event(self, run: Run, event: dict[str, Any]) -> None:
        """Record one JSON event of the CLI in the run."""

    def input_line(self, prompt: str, message: str = "") -> str:
        """A message for a CLI with live_input. With an id, a UUID, the CLI says when it is read: see Run.on_read."""
        raise NotImplementedError

    async def spent(self, run: Run) -> dict[str, Tokens]:
        """What a run that is over consumed, by model. "" is the CLI's own choice of a model."""
        if run.result is None:  # it was cut in the middle of a request, which is never told
            run.spent.partial = True
        return run.spent.by_model()

    # ── understanding its failures ──

    def classify(self, error: str) -> Failure:
        return next((failure for failure, pattern in self.failures if pattern.search(error)), Failure.OTHER)

    def leaked_reasoning(self, run: Run) -> bool:
        """The answer holds the model's reasoning, and has to be asked for again."""
        return False

    # ── asking it things outside a turn ──

    async def query(self, *arguments: str, timeout: float = 60, stdin: str = "",
                    cwd: Path | None = None) -> tuple[int, str]:
        binary = self.find_binary()
        if binary is None:
            return 127, "not installed"
        cwd = cwd or (self.paths.workspace if self.paths.workspace.is_dir() else None)
        env = self.environment(agent_environment())
        return await capture([binary, *arguments], env=env, cwd=cwd, timeout=timeout, stdin=stdin)

    async def start(self, *arguments: str, **more: str) -> asyncio.subprocess.Process:
        """A command of the CLI to talk with, through pipes, and with `more` in its environment."""
        return await asyncio.create_subprocess_exec(
            self.find_binary() or self.name, *arguments, cwd=self.paths.workspace, start_new_session=True,
            env={**self.environment(agent_environment()), **more}, stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)

    async def version(self) -> str:
        """The version number, or "" when the CLI is missing or broken."""
        code, output = await self.query("--version")
        match = re.search(r"\d+\.\d+[\w.+-]*", output)
        return match[0] if code == 0 and match else ""

    @abstractmethod
    async def login_problem(self) -> str:
        """Why no turn can work, or "" when the CLI is logged in."""

    async def version_problem(self) -> str:
        """Why this version cannot work, or ""."""
        if self.find_binary() is None:
            return "not installed"
        version = await self.version()
        if not version:
            return f"`{self.name} --version` failed"
        if int(version.partition(".")[0]) < self.oldest_version:
            return (f"version {version} is too old, suba needs version {self.oldest_version}: "
                    f"`curl -fsSL {self.installer} | bash`")
        return ""

    async def models(self, fresh: bool = False) -> dict[str, str]:
        """The models that the CLI lists now, as name -> label. Asked again every hour, or when `fresh`."""
        if fresh or not self.last_models or time.time() - self._models_at > _MODELS_TTL_S:
            models = await self.list_models()
            if not models:
                self._models_at = 0
                return {}
            self.last_models = models
            self._models_at = time.time()
        return self.last_models

    async def light_model(self, model: str | None) -> str | None:
        """A cheap one for the memory, from the same provider as the agent's `model`, which it is without any other."""
        names = await self.models() or self.last_models or self.suggestions
        provider = (model or "").rpartition("/")[0]
        return next((name for name in names if name.rpartition("/")[0] == provider and self.light.search(name)), model)

    @abstractmethod
    async def list_models(self) -> dict[str, str]:
        """Ask the CLI. Empty when it gives no list."""

    def model_name(self, name: str) -> str:
        """The model without any separate settings encoded in its CLI id."""
        return name

    def model_choices(self, models: dict[str, str]) -> dict[str, str]:
        return models

    async def knows_model(self, name: str) -> bool:
        """False only when the CLI lists its models and this one is not there."""
        known = await self.models()
        return not known or name.partition("#")[0] in known or name in self.model_choices(known)

    # ── its sessions ──

    @abstractmethod
    async def forget(self, session: str, folder: Path) -> bool:
        """Erase a session from its own files. `folder` is where it was started. False to try again later."""

    async def cut(self, session: str, anchor: str, folder: Path) -> str | None:
        """A copy of a session that ends at this anchor. None for a CLI that cannot."""
        return None

    @abstractmethod
    async def usage(self, reported: Any) -> list[Window]:
        """Subscription limits from the CLI, or from its last turns when it only gives them there. Raises an exception
        when they cannot be read: an empty list says that there is none."""

    def add_limits(self, known: Any, told: dict[str, Any]) -> dict[str, Any]:
        """What `usage` is given, for a CLI that tells its limits during its turns, once it has `told` more of them."""
        return told

    def family(self, model: str) -> str:
        """The models that share their limits with this one, or "" when it is not sure."""
        return ""

    def limits(self, window: Window, model: str) -> bool:
        """False only when this limit is surely that of other models."""
        family = self.family(model)
        return not family or window.scope in ("", family)

    async def context(self, session: str) -> Context | None:
        """Session measurement, when available independently of turn events."""
        return None


def text_of(values: dict[str, Any], key: str) -> str:
    """A text of the answer. Raises LookupError or TypeError when it is not there any more, which must not go unseen."""
    if not isinstance(text := values[key], str):
        raise TypeError(key)
    return text


def describe(tool: object, parameters: object, kind: str = "") -> Action:
    """A tool call, with its most telling argument. Without `kind`, it is guessed from the tool's name."""
    name = str(tool or "?")
    kind = kind or next((kind for kind, pattern in _KINDS if pattern.search(name)), "tool")
    values = parameters if isinstance(parameters, dict) else {}
    argument = next((values[key] for key in _PARAMETERS if isinstance(values.get(key), str)), "").strip()
    line = " ".join(argument.replace(str(Path.home()), "~").split())
    if kind == "tool" or not line:
        line = f"{name} {line}".rstrip()
    return Action(kind, line, "" if argument == line else argument)


def rewrite_database(path: Path) -> bool:
    """Remove deleted text from free pages and the WAL. A busy database needs another try."""
    if not path.exists():
        return True
    try:
        uri = f"{path.absolute().as_uri()}?mode=rw"
        with closing(sqlite3.connect(uri, uri=True, isolation_level=None)) as database:
            database.execute("VACUUM")
            busy, _, _ = database.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
            return not busy
    except sqlite3.Error:
        return False
