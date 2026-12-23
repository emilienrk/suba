"""Optional voice: speech to text with faster-whisper, text to speech with Google or Edge TTS."""

import asyncio
import logging
from collections.abc import Awaitable, Callable
from functools import lru_cache, partial
from importlib.util import find_spec
from pathlib import Path
from typing import Any

from . import spoken
from .config import CHIRP_VOICE
from .google_voice import Budget, Google, GoogleProblem, SentenceTooLong

logger = logging.getLogger(__name__)

MAX_CHARS = 50_000  # an hour
DEFAULT = "en-US-AvaMultilingualNeural"  # it reads every language
_PIECE_BYTES = 4000  # Google takes 5,000 at once, and Edge TTS 4,096
_TOGETHER = 6


def can_transcribe() -> bool:
    return find_spec("faster_whisper") is not None


def can_speak() -> bool:
    return find_spec("edge_tts") is not None


async def transcribe(path: Path, model: str) -> str:
    """The text of a voice note, or "" when it cannot be transcribed here."""
    if not can_transcribe():
        return ""
    try:
        return await asyncio.to_thread(_transcribe, path, model)
    except Exception:
        logger.exception("transcription failed")
        return ""


def _transcribe(path: Path, model: str) -> str:
    segments, _ = _whisper(model).transcribe(str(path))
    return " ".join(segment.text.strip() for segment in segments).strip()


@lru_cache(maxsize=1)
def _whisper(model: str) -> Any:
    from faster_whisper import WhisperModel

    return WhisperModel(model, device="cpu", compute_type="int8")


class Reader:
    """Reads answers aloud: with Google when it has a key, and else, or when that fails, with Edge TTS."""

    def __init__(self, google: Google, budget: Budget) -> None:
        self._google = google
        self._budget = budget
        self._voices: dict[str, list[dict[str, str]]] = {}

    @property
    def available(self) -> bool:
        return self._google.configured or can_speak()

    async def speak(self, text: str, voice: str | None) -> bytes | None:
        """The text as an MP3. None when there is nothing to say, or when nobody could."""
        text = spoken.plain(text)
        if not text:
            return None
        own = voice if voice and not CHIRP_VOICE.fullmatch(voice) else None  # one of Edge TTS
        if own is None and self._google.configured:
            try:
                self._budget.check(len(text))
                return await _read(text, partial(self._ask_google, voice or self._google.voice))
            except GoogleProblem as problem:
                logger.warning("Edge TTS reads instead of Google: %s", problem)
        if not can_speak():
            return None
        try:
            return await _read(text, partial(_ask_edge, own or DEFAULT))
        except Exception:
            logger.exception("text to speech failed")
            return None

    async def _ask_google(self, voice: str, text: str) -> bytes:
        try:
            with self._budget.spend(len(text)):
                return await self._google.say(text, voice)
        except SentenceTooLong:
            text = spoken.short_sentences(text)
            with self._budget.spend(len(text)):
                return await self._google.say(text, voice)

    async def voices(self) -> list[dict[str, str]]:
        """Of the families that can be used, each asked for once. Empty when none of them answers."""
        families: dict[str, Callable[[], Awaitable[list[dict[str, str]]]]] = {}
        if self._google.configured:
            families["google"] = self._google.voices
        if can_speak():
            families["edge"] = _edge_voices
        for name, ask in families.items():
            if name not in self._voices:
                try:
                    self._voices[name] = await ask()
                except Exception as error:
                    logger.warning("the voices of %s cannot be listed: %s", name, error)
        return [voice for name in families for voice in self._voices.get(name, ())]


async def _read(text: str, say: Callable[[str], Awaitable[bytes]]) -> bytes:
    """Piece by piece, several at a time. Raises what `say` does, once every piece is over."""
    places = asyncio.Semaphore(_TOGETHER)

    async def one(piece: str) -> bytes:
        async with places:
            return await say(piece)

    sounds: list[bytes] = []
    for sound in await asyncio.gather(*map(one, spoken.pieces(text, _PIECE_BYTES)), return_exceptions=True):
        if isinstance(sound, BaseException):
            raise sound
        sounds.append(sound)
    return spoken.join(sounds)


async def _ask_edge(voice: str, text: str) -> bytes:
    import edge_tts

    return b"".join([chunk["data"] async for chunk in edge_tts.Communicate(text, voice).stream()
                     if chunk["type"] == "audio"])


async def _edge_voices() -> list[dict[str, str]]:
    import edge_tts

    return [{"id": voice["ShortName"], "name": voice["FriendlyName"], "language": voice["Locale"]}
            for voice in await edge_tts.list_voices()]
