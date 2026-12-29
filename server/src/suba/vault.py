"""Secrets from the app's encrypted vault and the server's hand-written .env."""

import base64
import os
import re
import tempfile
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from threading import RLock

from . import sealed
from .config import VARIABLE, load_env
from .files import write_atomic
from .paths import Paths
from .sealed import Secret
from .visible import Mask

GOOGLE_KEY = "GOOGLE_TTS_API_KEY"
_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,63}")
# The server's own, and the variables that would change how a program starts instead of giving it a secret.
_RESERVED = re.compile(rf"WEBHOOK_SECRET|{GOOGLE_KEY}|SUBA_.*|AGENT_TURN_ID|PATH|HOME|SHELL|USER|TMPDIR|LD_.*|DYLD_.*"
                       r"|PYTHON.*|NODE_OPTIONS|BASH_ENV|ENV|IFS", re.I)
_LONGEST_TEXT = 32 * 1024  # bytes


def _stamp(path: Path) -> tuple[int, int, int] | None:
    try:
        status = path.stat()
        return status.st_mtime_ns, status.st_ino, status.st_mode
    except FileNotFoundError:
        return None


def _check(kind: str, value: str) -> None:
    if kind == "file":
        try:
            content = base64.b64decode(value, validate=True)
        except ValueError as error:
            raise ValueError("expected a base64 file") from error
        if not 0 < len(content) <= 512 * 1024:
            raise ValueError("expected a non-empty file of at most 512 KiB")
    elif kind in ("variable", "text"):
        if not value.strip() or "\0" in value or len(value.encode()) > _LONGEST_TEXT:
            raise ValueError("expected non-empty text of at most 32 KiB without NUL")
        if kind == "variable" and value.splitlines() != [value]:
            raise ValueError("a variable is a single line")
    else:
        raise ValueError("unknown secret kind")


def _masked(entries: dict[str, Secret]) -> Iterator[str]:
    for entry in entries.values():
        if entry.kind == "variable":
            yield entry.value
            continue
        text = entry.value
        if entry.kind == "file":
            content = base64.b64decode(text)
            if len(content) > _LONGEST_TEXT:  # each line slows down every piece of every answer
                continue
            try:
                text = content.decode()
            except UnicodeDecodeError:
                continue
        # The stream is masked line by line.
        for line in text.splitlines():
            if len(line) <= 4096:
                yield line.strip()
                if "=" in line:
                    yield line.partition("=")[2].strip().strip("\"'")


class Vault:
    def __init__(self, paths: Paths) -> None:
        self._paths = paths
        self._lock = RLock()  # the CLI settings are prepared in a worker thread
        self._stamp: tuple[tuple[int, int, int] | None, ...] = ()
        self._entries: dict[str, Secret] = {}
        self._mask = Mask()

    def _read(self) -> dict[str, Secret]:
        with self._lock:
            stamp = tuple(_stamp(path) for path in (self._paths.env, self._paths.vault, self._paths.vault_key))
            if stamp != self._stamp:
                entries = {name: Secret("variable", value) for name, value in load_env(self._paths.env).items()}
                entries.update(sealed.read(self._paths))
                self._mask = Mask(_masked(entries))
                self._entries, self._stamp = entries, stamp
            return self._entries

    @property
    def names(self) -> list[str]:
        return sorted(name for name in self._read() if self.accepts(name))

    @property
    def mask(self) -> Mask:
        self._read()
        return self._mask

    @property
    def variables(self) -> dict[str, str]:
        """What a ${NAME} of the configuration can stand for."""
        return {name: entry.value for name, entry in self._read().items() if entry.kind == "variable"}

    def kind(self, name: str) -> str:
        return self._read()[name].kind

    def value(self, name: str) -> str | None:
        """For the server itself."""
        entry = self._read().get(name)
        return entry.value if entry and entry.kind == "variable" else None

    def expand(self, text: str) -> str:
        """With the value of each ${NAME}. Raises KeyError for a name that has none."""
        values = self.variables
        return VARIABLE.sub(lambda match: values[match[1]], text)

    @contextmanager
    def environment(self, names: list[str]) -> Iterator[dict[str, str]]:
        entries = self._read()
        selected = {name: entries[name] for name in names if name in entries and self.accepts(name)}
        env = {name: entry.value for name, entry in selected.items() if entry.kind != "file"}
        files = {name: entry for name, entry in selected.items() if entry.kind == "file"}
        if not files:
            yield env
            return
        root = self._paths.secret_files
        root.mkdir(mode=0o700, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=root, prefix="run-") as directory:
            for name, entry in files.items():
                path = Path(directory) / name
                with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as file:
                    file.write(base64.b64decode(entry.value))
                env[name] = str(path)
            yield env

    def accepts(self, name: str) -> bool:
        return bool(_NAME.fullmatch(name)) and not _RESERVED.fullmatch(name)

    def set(self, name: str, value: str, kind: str = "variable") -> None:
        if not self.accepts(name):
            raise ValueError(f"{name!r} cannot be the name of a secret")
        _check(kind, value)
        with self._lock:
            entries = sealed.read(self._paths)
            if name in self.names and self.kind(name) != kind:
                raise ValueError("cannot change the type of an existing secret")
            entries[name] = Secret(kind, value)
            sealed.write(self._paths, entries)
            self._remove_env(name)

    def keep(self, name: str, value: str) -> None:
        """The server's own configuration stays in .env."""
        _check("variable", value)
        quoted = value != value.strip() or (value[0] == value[-1] and value[0] in "'\"")
        self._write([*self._others(name), f"{name}='{value}'" if quoted else f"{name}={value}"])

    def remove(self, name: str) -> None:
        with self._lock:
            entries = sealed.read(self._paths)
            self._remove_env(name)
            if entries.pop(name, None) is not None:
                sealed.write(self._paths, entries)

    def _remove_env(self, name: str) -> None:
        if name in load_env(self._paths.env):
            self._write(self._others(name))

    def _others(self, name: str) -> list[str]:
        try:
            lines = self._paths.env.read_text().splitlines()
        except FileNotFoundError:
            return []
        return [line for line in lines if line.strip().removeprefix("export ").partition("=")[0].strip() != name]

    def _write(self, lines: list[str]) -> None:
        write_atomic(self._paths.env, "".join(f"{line}\n" for line in lines), 0o600)
