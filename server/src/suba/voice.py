"""Optional voice: speech to text with faster-whisper, text to speech with Edge TTS."""

import asyncio
import logging
import re
import time
from functools import lru_cache
from importlib.util import find_spec
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)

_MAX_SPOKEN = 4000
DEFAULT = "en-US-AvaMultilingualNeural"  # it reads every language
_voices: list[dict[str, str]] = []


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


async def speak(text: str, voice: str, directory: Path) -> Path | None:
    """The text as an MP3 file. None when there is nothing to say."""
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text)
    text = re.sub(r"[*_`#>]", "", text).strip()[:_MAX_SPOKEN]
    if not text or not can_speak():
        return None
    import edge_tts

    path = directory / f"voice-{time.time():.0f}.mp3"
    try:
        await edge_tts.Communicate(text, voice).save(str(path))
    except Exception:
        logger.exception("text to speech failed")
        return None
    return path


async def voices() -> list[dict[str, str]]:
    """Those of Edge TTS, asked for once."""
    if not _voices:
        import edge_tts

        _voices.extend({"id": voice["ShortName"], "name": voice["FriendlyName"], "language": voice["Locale"]}
                       for voice in await edge_tts.list_voices())
    return _voices
