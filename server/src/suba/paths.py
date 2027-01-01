"""Where suba keeps its files, all under SUBA_HOME (default ~/.suba)."""

import os
from dataclasses import dataclass
from pathlib import Path

from .db import copy_of


def opencode_data() -> Path:
    return Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local" / "share") / "opencode"


@dataclass(frozen=True)
class Paths:
    home: Path

    @classmethod
    def default(cls) -> Paths:
        return cls(Path(os.environ.get("SUBA_HOME") or Path.home() / ".suba").expanduser().resolve())

    @property
    def config(self) -> Path:
        return self.home / "config.yaml"

    @property
    def mcp(self) -> Path:
        """The MCP servers that an agent added, for config.yaml is only written by the user."""
        return self.home / "mcp.json"

    @property
    def env(self) -> Path:
        return self.home / ".env"

    @property
    def vault(self) -> Path:
        return self.home / "vault.enc"

    @property
    def vault_key(self) -> Path:
        return self.home / "vault.key"

    @property
    def secret_files(self) -> Path:
        return self.home / ".secret-files"

    @property
    def trial(self) -> Path:
        """Where a new version is tried on a copy of the data. On the same disk, whose room is what matters."""
        return self.home / ".trial"

    @property
    def private(self) -> tuple[Path, ...]:
        return self.env, self.vault, self.vault_key, self.secret_files, self.trial

    @property
    def unreadable(self) -> tuple[Path, ...]:
        """What no agent reads with the tools of its CLI. opencode keeps the keys of its providers in its database, and
        had them in auth.json before."""
        names = ("opencode.db", "opencode.db-wal", "opencode.db-shm", "auth.json")
        return *self.private, *(opencode_data() / name for name in names)

    @property
    def database(self) -> Path:
        return self.home / "data.db"

    @property
    def socket(self) -> Path:
        return self.home / "daemon.sock"

    @property
    def lock(self) -> Path:
        return self.home / "daemon.lock"

    @property
    def data(self) -> tuple[Path, ...]:
        """Everything that suba writes in its home, its code excepted."""
        journal = (self.database.with_name("data.db-wal"), self.database.with_name("data.db-shm"))
        return (self.config, self.mcp, *self.private, self.database, *journal, copy_of(self.database), self.socket,
                self.lock, self.workspace, self.agents, self.files, self.incognito)

    @property
    def files(self) -> Path:
        """What the user and the agents send: files/<id>/<name>."""
        return self.home / "files"

    @property
    def incognito(self) -> Path:
        return self.home / "incognito"

    @property
    def workspace(self) -> Path:
        """What all the agents share: USER.md, MEMORY.md and the skills."""
        return self.home / "workspace"

    @property
    def skills(self) -> Path:
        return self.workspace / "skills"

    @property
    def agents(self) -> Path:
        return self.home / "agents"

    def agent(self, identifier: str) -> Path:
        """The folder that an agent works from."""
        return self.agents / identifier
