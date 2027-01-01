"""What the app may see of an agent's text: no secret, and none of the lines that are meant for the server."""

import re
from collections.abc import Iterable
from typing import Any

HIDDEN = "•••"
_SHORTEST = 8  # characters: masking a shorter secret would spoil ordinary words
LINES = ("MEDIA:", "TITLE:")
_MEDIA = re.compile(r"^[ \t]*(?:[-*][ \t]+)?[`*]*MEDIA:[ \t]*(.+?)[`*]*[ \t]*$", re.M)
_TITLE = re.compile(r"\s*^\W*TITLE:\W*(.+?)[\s`*]*\Z", re.M)


class Mask:
    """Replaces the values of the secrets."""

    def __init__(self, values: Iterable[str] = ()) -> None:
        # The longest first: one value may be the beginning of another.
        self._values = sorted({value for value in values if len(value) >= _SHORTEST}, key=len, reverse=True)
        self._pattern = re.compile("|".join(map(re.escape, self._values))) if self._values else None

    def __call__(self, text: str) -> str:
        return self._pattern.sub(HIDDEN, text) if self._pattern else text

    def inside(self, value: Any) -> Any:
        """The same value, with each text of its lists and its mappings masked."""
        if isinstance(value, str):
            return self(value)
        if isinstance(value, list):
            return [self.inside(item) for item in value]
        return {key: self.inside(item) for key, item in value.items()} if isinstance(value, dict) else value

    def beginning(self, text: str) -> str:
        """Of a text that goes on: without its end, as long as it may be the beginning of a secret."""
        if self._pattern is None:
            return text
        done, at = "", 0
        while True:
            found = self._pattern.search(text, at)
            ends = range(max(at, len(text) - len(self._values[0]) + 1), len(text))
            held = next((start for start in ends if any(
                value.startswith(text[start:]) and value != text[start:] for value in self._values)), None)
            if found is None or (held is not None and held <= found.start()):
                return done + text[at:held]
            done += text[at:found.start()] + HIDDEN
            at = found.end()


class Visible:
    """The part of a text being written that can be shown. It only ever grows."""

    def __init__(self, mask: Mask, hidden: tuple[str, ...] = LINES) -> None:
        self._mask = mask
        self._hidden = hidden
        self._line = ""  # the last one, as written
        self._shown = 0  # how much of it was shown, once masked
        self._gap = ""  # blank lines, shown only when something follows them
        self._started = False
        self.text = ""

    def add(self, written: str) -> str:
        """What can be shown now, after what was shown before."""
        before = len(self.text)
        first, *others = written.split("\n")
        self._line += first
        for line in others:
            self._show(whole=True)
            self._gap += "\n" if self._started or self._gap else ""
            self._line, self._shown = line, 0
        self._show(whole=False)
        return self.text[before:]

    def _show(self, whole: bool) -> None:
        if whole and "TITLE:" in self._hidden and _TITLE.match(self._line) and not in_code(self.text):
            # It ends the text, unless something follows.
            self._gap += self._mask(self._line)
            return
        if not self._line.strip() or ("MEDIA:" in self._hidden and _MEDIA.match(self._line) if whole else
                                      self._may_be_ours(self._line)):
            return
        ready = (self._mask if whole else self._mask.beginning)(self._line)
        if len(ready) > self._shown:
            self.text += self._gap + ready[self._shown:]
            self._gap, self._shown, self._started = "", len(ready), True

    def _may_be_ours(self, line: str) -> bool:
        beginning = re.sub(r"^\W+", "", line)[:len(LINES[0])]
        return any(name.startswith(beginning) for name in self._hidden)


def in_code(text: str) -> bool:
    """This text ends inside a block of code."""
    return text.count("```") % 2 == 1


def split_media(text: str) -> tuple[str, list[str]]:
    """The text without its `MEDIA:` lines, and their paths."""
    paths = [path.strip() for path in _MEDIA.findall(text)]
    return re.sub(r"\n{3,}", "\n\n", _MEDIA.sub("", text)).strip() if paths else text, paths


def split_title(text: str) -> tuple[str, str]:
    """The text without the title that may end it, and this title."""
    title = _TITLE.search(text)
    return (text[:title.start()], title[1]) if title else (text, "")
