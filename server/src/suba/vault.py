"""The secrets: they stay in .env, an agent only gets those that the user gives it, and nobody reads them back here."""

import re

from .config import VARIABLE, load_env
from .files import read_text, write_atomic
from .paths import Paths
from .visible import Mask

GOOGLE_KEY = "GOOGLE_TTS_API_KEY"
_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,63}")
# The server's own, and the variables that would change how a program starts instead of giving it a secret.
_RESERVED = re.compile(rf"WEBHOOK_SECRET|{GOOGLE_KEY}|SUBA_.*|AGENT_TURN_ID|PATH|HOME|SHELL|USER|TMPDIR|LD_.*|DYLD_.*"
                       r"|PYTHON.*|NODE_OPTIONS|BASH_ENV|ENV|IFS", re.I)


class Vault:
    def __init__(self, paths: Paths) -> None:
        self._path = paths.env
        self._stamp: tuple[int, int] | None = None
        self._values: dict[str, str] = {}
        self._mask = Mask()

    def _read(self) -> dict[str, str]:
        """Read again when the file changes, by our hand or by the user's."""
        try:
            status = self._path.stat()
            stamp = (status.st_mtime_ns, status.st_ino)
        except FileNotFoundError:
            stamp = None
        if stamp != self._stamp or stamp is None:
            self._stamp = stamp
            self._values = load_env(self._path)
            self._mask = Mask(self._values.values())
        return self._values

    @property
    def names(self) -> list[str]:
        return sorted(name for name in self._read() if not _RESERVED.fullmatch(name))

    @property
    def mask(self) -> Mask:
        self._read()
        return self._mask

    def value(self, name: str) -> str | None:
        """For the server itself."""
        return self._read().get(name)

    def expand(self, text: str) -> str:
        """With the value of each ${NAME}. Raises KeyError for a name that has none."""
        values = self._read()
        return VARIABLE.sub(lambda match: values[match[1]], text)

    def environment(self, names: list[str]) -> dict[str, str]:
        values = self._read()
        return {name: values[name] for name in names if name in values and not _RESERVED.fullmatch(name)}

    def accepts(self, name: str) -> bool:
        return bool(_NAME.fullmatch(name)) and not _RESERVED.fullmatch(name)

    def set(self, name: str, value: str) -> None:
        """Raises ValueError."""
        if not self.accepts(name):
            raise ValueError(f"{name!r} cannot be the name of a secret")
        self.keep(name, value)

    def keep(self, name: str, value: str) -> None:
        """Also one of the server's own. Raises ValueError."""
        if not value.strip() or len(value.splitlines()) != 1 or "\0" in value:
            raise ValueError("a secret is a single line, and is not empty")
        quoted = value != value.strip() or (value[0] == value[-1] and value[0] in "'\"")
        self._write([*self._others(name), f"{name}='{value}'" if quoted else f"{name}={value}"])

    def remove(self, name: str) -> None:
        self._write(self._others(name))

    def _others(self, name: str) -> list[str]:
        """The lines of the file, comments included, but those of this secret."""
        lines = (read_text(self._path) or "").splitlines()
        return [line for line in lines if line.strip().removeprefix("export ").partition("=")[0].strip() != name]

    def _write(self, lines: list[str]) -> None:
        write_atomic(self._path, "".join(f"{line}\n" for line in lines), 0o600)
