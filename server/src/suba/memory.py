"""Validate the changes of a memory, write them, and undo them one by one. A line is a fact."""

import json
from dataclasses import dataclass, replace
from pathlib import Path

from . import prompts
from .agents import LIMITS, SPARE
from .files import write_atomic
from .store import MemoryChange
from .wire import whole

# What a file holds before its first fact.
_NOTHING = {text.strip() for text in prompts.DEFAULT_MEMORY.values()}


class MemoryFull(Exception):
    """What an undo gives back has no room."""


@dataclass
class Change:
    date: str
    file: str
    before: str  # one line for each fact that it replaces
    after: str
    quotes: str
    position: int


def contents(paths: dict[str, Path]) -> dict[str, str]:
    """An agent that was just given a memory has no file yet."""
    return {name: path.read_text(encoding="utf-8") if path.exists() else "" for name, path in paths.items()}


def without_nothing(text: str) -> str:
    return _joined([line for line in text.splitlines() if line not in _NOTHING])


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


def write(paths: dict[str, Path], change: Change | MemoryChange) -> int | None:
    """The place of the change in its file, None without room for it. What it replaces may be gone since."""
    text = without_nothing(contents(paths)[change.file])
    lines, places = text.splitlines(), set[int]()
    for old in change.before.splitlines():
        places |= {next((n for n, line in enumerate(lines) if line == old and n not in places), -1)} - {-1}
    position = min(places, default=len(lines))
    left = [line for n, line in enumerate(lines) if n not in places]
    if change.after and change.after not in left:
        left.insert(position, change.after)
    updated = _joined(left)
    if len(updated) > max(LIMITS[change.file], len(text)):
        return None
    write_atomic(paths[change.file], updated)
    return position


def _joined(lines: list[str]) -> str:
    return "\n".join(lines) + ("\n" if lines else "")


def _is_line(text: str) -> bool:
    return bool(text.strip()) and text.splitlines() == [text]


def apply(paths: dict[str, Path], proposed: list[object], messages: dict[str, str], date: str,
          original: dict[str, str], most: int = 2) -> tuple[list[Change], list[Change]]:
    """What a review found. Returns the changes that are made, and those that have no room. Raises ValueError when no
    change has the form that was asked for: another model may do better."""
    done, waiting, readable = [], [], not proposed
    for item in proposed[:most]:
        if not isinstance(item, dict) or set(item) != {"file", "before", "after", "evidence"}:
            continue
        name, before, after = item["file"], item["before"], item["after"]
        if not isinstance(name, str) or name not in paths or not isinstance(before, str) or not isinstance(after, str):
            continue
        readable = True
        after = after.removeprefix("- ")  # as the lines that an agent wrote by itself
        quotes = _quotes(item["evidence"], messages)
        if not quotes or before == after or (after and not _is_line(after)):
            continue
        text = contents(paths)[name]
        lines = text.splitlines()
        if before and (lines.count(before) != 1 or text.count(before) != 1 or original[name].count(before) != 1):
            continue
        if after and after in lines:
            continue
        change = Change(date, name, before, after, quotes, len(lines))
        position = write(paths, change)
        if position is None:
            waiting.append(change)
        else:
            done.append(replace(change, position=position))
    if not readable:
        raise ValueError(f"no change could be read: {proposed}")
    return done, waiting


def facts(text: str) -> dict[int, str]:
    """By their number, without the titles that the user or an agent wrote between them."""
    lines = [line for line in without_nothing(text).splitlines() if line.strip() and not line.startswith("#")]
    return dict(enumerate(lines, 1))


def tidy(paths: dict[str, Path], proposed: list[object], known: dict[str, dict[int, str]], quotes: dict[str, str],
         kept: set[str], date: str) -> list[Change]:
    """Facts merged, shortened or removed: nothing is ever added. `known` is what the model was given, `kept` the lines
    that the user took back from an earlier time."""
    done, used = [], set[tuple[str, int]]()
    for item in proposed:
        if not isinstance(item, dict) or set(item) != {"file", "facts", "text"}:
            continue
        name, numbers, text = item["file"], item["facts"], item["text"]
        if not isinstance(name, str) or not isinstance(numbers, list) or not isinstance(text, str) or name not in known:
            continue
        if not numbers or any(type(n) is not int or n not in known[name] or (name, n) in used for n in numbers):
            continue
        text, before = text.strip(), [known[name][n] for n in sorted(set(numbers))]
        lines = contents(paths)[name].splitlines()
        if (before == [text] or (text and not _is_line(text)) or len(text) > sum(map(len, before))
                or kept.intersection(before) or any(lines.count(line) < before.count(line) for line in before)
                or (text in lines and text not in before)):
            continue
        said = dict.fromkeys(quotes[line] for line in before if quotes.get(line))
        change = Change(date, name, "\n".join(before), text, "\n".join(said), 0)
        if (position := write(paths, change)) is not None:
            used |= {(name, n) for n in numbers}
            done.append(replace(change, position=position))
    return done


def undo(paths: dict[str, Path], change: Change | MemoryChange) -> bool:
    """False when the user or an agent changed it since. What it gives back may go a little over the limit, until the
    next night. Raises MemoryFull."""
    text = contents(paths)[change.file]
    lines, before = text.splitlines(), change.before.splitlines()
    if change.after and lines.count(change.after) != 1:
        return False
    index = lines.index(change.after) if change.after else min(change.position, len(lines))
    del lines[index:index + bool(change.after)]
    missing = [line for line in before if line not in lines]
    if before and not missing:
        return False
    lines[index:index] = missing
    updated = _joined(lines)
    if len(updated) > max(LIMITS[change.file] + SPARE, len(text)):
        raise MemoryFull
    write_atomic(paths[change.file], updated)
    return True
