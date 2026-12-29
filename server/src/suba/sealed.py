"""Authenticated storage for secrets managed through the app."""

import json
import os
from dataclasses import asdict, dataclass

from cryptography.fernet import Fernet, InvalidToken

from .files import write_atomic
from .paths import Paths


@dataclass(frozen=True)
class Secret:
    kind: str
    value: str


def _cipher(paths: Paths) -> Fernet:
    if paths.vault_key.stat().st_mode & 0o077:
        raise PermissionError("vault.key must be private (chmod 600)")
    return Fernet(paths.vault_key.read_bytes())


def read(paths: Paths) -> dict[str, Secret]:
    try:
        token = paths.vault.read_bytes()
    except FileNotFoundError:
        return {}
    try:
        entries = json.loads(_cipher(paths).decrypt(token))
    except (InvalidToken, ValueError, OSError) as error:
        raise OSError("cannot open vault.enc: check vault.key and restore the matching pair if needed") from error
    return {name: Secret(**entry) for name, entry in entries.items()}


def write(paths: Paths, entries: dict[str, Secret]) -> None:
    if not paths.vault.exists() and not paths.vault_key.exists():
        with os.fdopen(os.open(paths.vault_key, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as file:
            file.write(Fernet.generate_key())
    data = json.dumps({name: asdict(entry) for name, entry in entries.items()}).encode()
    write_atomic(paths.vault, _cipher(paths).encrypt(data).decode("ascii"), 0o600)
