"""The files of the messages: those that the iPhone sends in parts, and copies of those that the agents send."""

import asyncio
import json
import mimetypes
import re
import secrets
import shutil
import time
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Literal

from .db import copy_of
from .paths import Paths

PART_SIZE = 16 * 1024 * 1024
MAX_PREVIEW = 1024 * 1024
KEY_S = 7 * 86400
_KEEP_FREE = 1024**3
_KINDS = ("image", "video", "audio")


@dataclass
class NewFile:
    """A file as the app announces it, before it sends its content."""
    id: str
    name: str
    size: int
    kind: Literal["image", "video", "audio", "voice", "page", "document"] = "document"
    mime: str = "application/octet-stream"
    info: dict[str, Any] = field(default_factory=dict)


class FileProblem(Exception):
    """`code` is for the app: no_space, invalid or conflict."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code


def clean_name(name: str) -> str:
    """Only a name: never a path, a hidden file, or something that a terminal would interpret."""
    name = re.sub(r"[\x00-\x1f\x7f/\\]", "_", Path(name).name).strip(". ")
    stem, dot, end = name.rpartition(".")
    return (f"{stem[:100]}{dot}{end[:12]}" if dot else name[:100]) or "file"


def disk_name(name: str) -> str:
    """The same name for the disk. Its path goes into lists of rights, where some characters have a meaning."""
    return re.sub(r"[^\w .@+=~-]", "_", name)


def parts_of(size: int) -> int:
    return max(1, -(-size // PART_SIZE))


class Attachments:
    def __init__(self, paths: Paths, private: Paths | None = None) -> None:
        """`private` is where the secrets and the database are, when it is somewhere else."""
        self._folder = paths.files
        private = private or paths
        self._private = (*private.unreadable, private.database, copy_of(private.database))

    def path(self, identifier: str, name: str) -> Path:
        return self._folder / identifier / disk_name(name)

    def preview(self, identifier: str) -> Path:
        return self._folder / identifier / ".preview"

    def _partial(self, identifier: str) -> Path:
        return self._folder / identifier / ".partial"

    # ── sent by the app ──

    def announce(self, files: list[NewFile]) -> None:
        """Make room for them. Raises FileProblem."""
        self._folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        if any(file.size < 0 for file in files):
            raise FileProblem("invalid", "a size cannot be negative")
        if sum(file.size for file in files) > shutil.disk_usage(self._folder).free - _KEEP_FREE:
            raise FileProblem("no_space", "there is not enough room left on the server")
        for file in files:
            (self._folder / file.id).mkdir(mode=0o700, exist_ok=True)

    async def write_part(self, identifier: str, size: int, part: int, content: AsyncIterator[bytes]) -> None:
        """Any part, in any order, any number of times. Raises FileProblem when it does not have its size."""
        start = part * PART_SIZE
        expected = min(PART_SIZE, size - start)
        path, written = self._partial(identifier), 0
        path.touch(mode=0o600)
        with path.open("r+b") as file:
            file.seek(start)
            async for chunk in content:
                written += len(chunk)
                if written > expected:
                    break
                await asyncio.to_thread(file.write, chunk)
        if written != expected:
            raise FileProblem("invalid", f"part {part}: expected {expected} bytes")

    def complete(self, identifier: str, name: str) -> None:
        self._partial(identifier).replace(self.path(identifier, name))

    # ── sent by an agent ──

    async def take(self, source: Path) -> NewFile:
        """A copy of a file, that the agent can then change or delete. Raises FileProblem."""
        source = source.expanduser()
        try:
            if not source.is_absolute() or not source.is_file():
                raise FileProblem("invalid", f"{source} is not a file, or its path is not absolute")
            resolved = source.resolve()
            if any(resolved.is_relative_to(path.resolve()) for path in self._private):
                raise FileProblem("invalid", f"{source} cannot be sent")
            size = source.stat().st_size
            name = clean_name(source.name)
            mime = mimetypes.guess_type(name)[0] or "application/octet-stream"
            first = mime.partition("/")[0]
            kind: Any = first if first in _KINDS else "page" if mime == "text/html" else "document"
            file = NewFile(secrets.token_hex(16), name, size, kind, mime)
            self.announce([file])
            await asyncio.to_thread(shutil.copyfile, source, self.path(file.id, name))
        except OSError as error:
            raise FileProblem("invalid", f"{source}: {error.strerror}") from error
        return file

    def again(self, identifier: str, file: NewFile) -> NewFile:
        """The same content for another message, without a second copy. Raises FileProblem."""
        copy = NewFile(secrets.token_hex(16), file.name, file.size, file.kind, file.mime, file.info)
        try:
            (self._folder / copy.id).mkdir(mode=0o700)
            self.path(copy.id, copy.name).hardlink_to(self.path(identifier, file.name))
            if self.preview(identifier).exists():
                self.preview(copy.id).hardlink_to(self.preview(identifier))
        except OSError as error:
            self.remove([copy.id])
            raise FileProblem("conflict", f"{file.name} cannot be copied: {error.strerror}") from error
        return copy

    # ── erasing ──

    def remove(self, identifiers: list[str]) -> None:
        for identifier in identifiers:
            shutil.rmtree(self._folder / identifier, ignore_errors=True)

    def used(self) -> int:
        """Bytes, for the settings screen. A content that several messages share counts once."""
        found = [file.stat() for file in self._folder.glob("*/*") if file.is_file()]
        return sum({status.st_ino: status.st_size for status in found}.values())


def is_late(created_at: float) -> bool:
    return time.time() - created_at > KEY_S


def missing_after(missing: list[int], part: int) -> str | None:
    """The column `missing` once this part has come: None when it was the last one."""
    left = [number for number in missing if number != part]
    return json.dumps(left) if left else None
