"""The `/` commands that a message may begin with: the skills, and the CLI's own ones."""

from dataclasses import dataclass
from pathlib import Path

import yaml

from . import prompts
from .backends import Backend
from .files import read_text
from .store import Message


@dataclass(frozen=True)
class Listed:
    name: str
    description: str
    skill: bool


def skills(files: dict[str, Path]) -> list[Listed]:
    found = []
    for name, file in files.items():
        parts = (read_text(file) or "").split("---", 2)
        try:
            header = yaml.safe_load(parts[1]) if len(parts) == 3 and not parts[0].strip() else {}
        except yaml.YAMLError:
            header = {}
        description = header.get("description") if isinstance(header, dict) else None
        found.append(Listed(name, " ".join(str(description or "").split()), True))
    return found


def listed(backend: Backend, files: dict[str, Path]) -> list[Listed]:
    names = backend.forwarded if backend.expands_commands else tuple(prompts.PLAIN_COMMANDS)
    own = [Listed(name, prompts.COMMANDS[name], False) for name in names]
    return own + [skill for skill in skills(files) if skill.name not in names]


class Commands:
    """Those that one agent understands, with one CLI."""

    def __init__(self, backend: Backend, skills: dict[str, Path]) -> None:
        self._backend = backend
        self._skills = skills

    def is_own(self, text: str) -> bool:
        """The CLI runs it itself. It then goes as it is, alone in its turn."""
        return self._backend.expands_commands and text.startswith("/") and _split(text)[0] in self._backend.forwarded

    def is_own_message(self, message: Message) -> bool:
        """Never what an agent wrote: only the user gives commands."""
        return message.sender is None and not message.opening and self.is_own(message.text)

    def words(self, text: str) -> str:
        """The same request in words, for the commands that no CLI runs itself."""
        if not text.startswith("/") or self.is_own(text):
            return text
        name, rest = _split(text)
        if not self._backend.expands_commands and name in prompts.PLAIN_COMMANDS:
            return f"{prompts.PLAIN_COMMANDS[name]} {rest}".strip()
        if name in self._skills:
            return prompts.USE_SKILL.format(name=name, arguments=rest).strip()
        return text  # a path, for example


def _split(text: str) -> tuple[str, str]:
    name, _, rest = text[1:].partition(" ")
    first, _, more = name.partition("\n")
    name, rest = (first, f"{more} {rest}".strip()) if more else (name.strip(), rest.strip())
    return ("" if "/" in name or name.startswith(".") else name), rest
