"""Validate quoted memory changes and undo individual entries."""

import json
from dataclasses import dataclass
from pathlib import Path

from .agents import LIMITS
from .files import write_atomic
from .wire import whole


@dataclass
class Change:
    date: str
    file: str
    before: str
    after: str
    quotes: str
    position: int


def contents(paths: dict[str, Path]) -> dict[str, str]:
    """An agent that was just given a memory has no file yet."""
    return {name: path.read_text(encoding="utf-8") if path.exists() else "" for name, path in paths.items()}


def proposals(answer: str) -> list[object]:
    """The array of changes in an agent's answer, which may be fenced or surrounded by text."""
    found: list[list[object]] = []
    position = 0
    while (start := answer.find("[", position)) >= 0:
        try:
            array, position = json.JSONDecoder().raw_decode(answer, start)
        except ValueError:
            position = start + 1
            continue
        if all(isinstance(item, dict) for item in array):
            found.append(whole(array))
    changes = [array for array in found if array]
    if not found or len(changes) > 1:
        raise ValueError(f"{len(changes)} arrays of changes in the answer: {answer[:200]!r}")
    return changes[0] if changes else []


def _quotes(evidence: object, messages: dict[str, str]) -> str:
    if not isinstance(evidence, list):
        return ""
    quotes = []
    for source in evidence:
        if not isinstance(source, dict) or set(source) != {"id", "quote"}:
            return ""
        quote = source["quote"]
        if not isinstance(quote, str) or not quote.strip() or quote not in messages.get(str(source["id"]), ""):
            return ""
        quotes.append(f"“{quote}”")
    return "\n".join(quotes)


def apply(paths: dict[str, Path], proposed: list[object], messages: dict[str, str], date: str,
          original: dict[str, str]) -> list[Change]:
    files = contents(paths)
    changes = []
    for item in proposed[:2]:
        if not isinstance(item, dict) or set(item) != {"file", "before", "after", "evidence"}:
            continue
        name, before, after = item["file"], item["before"], item["after"]
        if not isinstance(name, str) or name not in files or not isinstance(before, str) or not isinstance(after, str):
            continue
        quotes = _quotes(item["evidence"], messages)
        if not quotes or before == after or (after and (not after.strip() or after.splitlines() != [after])):
            continue
        text = files[name]
        lines = text.splitlines()
        if before and (lines.count(before) != 1 or text.count(before) != 1 or original[name].count(before) != 1):
            continue
        if after and after in lines:
            continue
        position = lines.index(before) if before else len(lines)
        lines[position:position + bool(before)] = [after] if after else []
        updated = "\n".join(lines) + ("\n" if lines else "")
        if len(updated) > LIMITS[name]:
            continue
        write_atomic(paths[name], updated)
        files[name] = updated
        changes.append(Change(date, name, before, after, quotes, position))
    return changes


def undo(paths: dict[str, Path], change: Change) -> bool:
    lines = contents(paths)[change.file].splitlines()
    if change.after and lines.count(change.after) != 1:
        return False
    if change.before and change.before in lines:
        return False
    index = lines.index(change.after) if change.after else min(change.position, len(lines))
    lines[index:index + bool(change.after)] = [change.before] if change.before else []
    updated = "\n".join(lines) + ("\n" if lines else "")
    if len(updated) > LIMITS[change.file]:
        return False
    write_atomic(paths[change.file], updated)
    return True
