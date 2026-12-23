"""An answer to be read aloud: without its Markdown, cut into pieces, and their sounds joined into one."""

import re
from collections.abc import Iterator

_SENTENCE = re.compile(r"(?<=[.!?…])(?=\s+[^\s»”)])|(?<=[。！？\n])")
_CLAUSE = re.compile(r"[,;:]\s")
_SPACE = re.compile(r"\s")
_SHORT_BYTES = 200


def plain(text: str) -> str:
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text)
    return re.sub(r"[*_`#>]", "", text).strip()


def pieces(text: str, limit: int) -> list[str]:
    """Of at most `limit` bytes. They end with a sentence: nobody hears where a pause was cut."""
    found = [""]
    for sentence in _SENTENCE.split(text):
        for part in _parts(sentence, limit):
            if len((found[-1] + part).encode()) > limit:
                found.append("")
            found[-1] += part
    return [piece.strip() for piece in found if piece.strip()]


def short_sentences(text: str) -> str:
    """The same words, with a full stop where a sentence is too long, or has none."""
    parts = [part.strip() for sentence in _SENTENCE.split(text) for part in _parts(sentence, _SHORT_BYTES)]
    return " ".join(part if part[-1] in ".!?…。！？" else part.rstrip(",;:") + "." for part in parts if part)


def _parts(sentence: str, limit: int) -> Iterator[str]:
    """A sentence longer than the limit is cut after a comma, else after a word."""
    while len(sentence.encode()) > limit:
        start = sentence.encode()[:limit].decode(errors="ignore")
        ends = [[found.end() for found in kind.finditer(start)] for kind in (_CLAUSE, _SPACE)]
        at = (ends[0] or ends[1] or [len(start)])[-1]
        yield sentence[:at]
        sentence = sentence[at:]
    yield sentence


def join(sounds: list[bytes]) -> bytes:
    return sounds[0] if len(sounds) == 1 else b"".join(map(_frames, sounds))


def _frames(mp3: bytes) -> bytes:
    """Without the tag and the frame that say how long it lasts: a player would stop at the end of the first piece."""
    if mp3.startswith(b"ID3"):
        size = 0
        for byte in mp3[6:10]:
            size = size << 7 | byte
        mp3 = mp3[10 + size:]
    if any(mp3[at:at + 4] in (b"Xing", b"Info", b"VBRI") for at in (13, 21, 36)):
        mp3 = mp3[max(mp3.find(mp3[:2], 40), 0):]
    return mp3
