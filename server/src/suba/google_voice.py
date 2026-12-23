"""The Chirp 3 HD voices of Google (Cloud Text-to-Speech), and the count that keeps them free."""

import base64
import re
import time
from collections.abc import Iterator
from contextlib import contextmanager, suppress
from datetime import datetime
from typing import Any
from zoneinfo import ZoneInfo

import httpx

from .config import CHIRP_VOICE, GoogleVoiceConfig
from .store import Store
from .vault import GOOGLE_KEY, Vault

URL = "https://texttospeech.googleapis.com/v1"
COUNT = "google_voice"  # the setting that has it
_BILLING_ZONE = ZoneInfo("America/Los_Angeles")  # where Google's months begin


class GoogleProblem(Exception):
    """Google did not do it. This only has its codes: its words may quote the text to read."""


class NotRead(GoogleProblem):
    """And it read nothing, so it counts nothing."""


class SentenceTooLong(NotRead):
    """Google has a limit for a sentence too, but does not say which one."""


def this_month(known: dict[str, Any]) -> int:
    """The characters already sent, from the setting."""
    return int(known["characters"]) if known.get("month") == _month() else 0


def _month() -> str:
    return datetime.fromtimestamp(time.time(), _BILLING_ZONE).strftime("%Y-%m")


class Budget:
    """The characters sent this month. Past the free ones, Google does not stop: it bills."""

    def __init__(self, store: Store, limit: int) -> None:
        self._store = store
        self._limit = limit

    def check(self, characters: int) -> None:
        if self._used() + characters > self._limit:
            raise GoogleProblem("no characters are left for this month")

    @contextmanager
    def spend(self, characters: int) -> Iterator[None]:
        """Counted before they are sent, and for good unless Google surely read nothing."""
        self.check(characters)
        self._add(characters)
        try:
            yield
        except NotRead:
            self._add(-characters)
            raise

    def _used(self) -> int:
        return this_month(self._store.setting(COUNT, {}))

    def _add(self, characters: int) -> None:
        self._store.set_setting(COUNT, {"month": _month(), "characters": max(self._used() + characters, 0)})


class Google:
    def __init__(self, settings: GoogleVoiceConfig, vault: Vault,
                 transport: httpx.AsyncBaseTransport | None = None) -> None:
        self.voice = settings.voice
        self._speed = settings.speed
        self._vault = vault
        self._transport = transport

    @property
    def configured(self) -> bool:
        return bool(self._vault.value(GOOGLE_KEY))

    async def say(self, text: str, voice: str) -> bytes:
        """The text as an MP3. Raises GoogleProblem."""
        named = CHIRP_VOICE.fullmatch(voice)
        if named is None:
            raise NotRead(f"{voice!r} is not a Chirp 3 HD voice")
        answer = await self._ask("POST", "/text:synthesize", json={
            "input": {"text": text}, "voice": {"languageCode": named["language"], "name": voice},
            "audioConfig": {"audioEncoding": "MP3", "speakingRate": self._speed}})
        try:
            return base64.b64decode(answer["audioContent"], validate=True)
        except (KeyError, TypeError, ValueError):
            raise GoogleProblem("an answer without sound") from None

    async def voices(self, language: str = "") -> list[dict[str, str]]:
        """Free of charge. Raises GoogleProblem."""
        answer = await self._ask("GET", "/voices", params={"languageCode": language} if language else {})
        try:
            return [{"id": voice["name"], "language": voice["languageCodes"][0],
                     "name": f"Google {voice['name'].rpartition('-')[2]} ({voice['ssmlGender'].lower()})"}
                    for voice in answer["voices"] if CHIRP_VOICE.fullmatch(voice["name"])]
        except (KeyError, TypeError, IndexError, AttributeError):
            raise GoogleProblem("the voices cannot be read") from None

    async def problem(self) -> str:
        """Why Google would not read with the voice of the configuration, or ""."""
        named = CHIRP_VOICE.fullmatch(self.voice)
        assert named is not None  # checked with the configuration
        try:
            known = await self.voices(named["language"])
        except GoogleProblem as problem:
            return str(problem)
        return "" if any(voice["id"] == self.voice for voice in known) else f"there is no voice {self.voice!r}"

    async def _ask(self, method: str, path: str, **options: Any) -> Any:
        key = self._vault.value(GOOGLE_KEY) or ""
        if not re.fullmatch(r"[!-~]+", key):  # an error of httpx would quote it
            raise NotRead(f"{GOOGLE_KEY} is not a key")
        try:
            async with httpx.AsyncClient(timeout=httpx.Timeout(45, connect=5), transport=self._transport) as http:
                answer = await http.request(method, URL + path, headers={"x-goog-api-key": key}, **options)
        except (httpx.ConnectError, httpx.ConnectTimeout):
            raise NotRead("Google cannot be reached") from None
        except httpx.HTTPError as error:
            raise GoogleProblem(f"Google did not answer: {type(error).__name__}") from None
        if not answer.is_success:
            raise _refusal(answer)
        try:
            return answer.json()
        except ValueError:
            raise GoogleProblem("an answer that is not JSON") from None


def _refusal(answer: httpx.Response) -> GoogleProblem:
    message, codes = "", []
    with suppress(ValueError, KeyError, TypeError, AttributeError):  # something on the way may answer in its place
        error = answer.json()["error"]
        message, codes = str(error.get("message")), [error.get("status")]
        codes = [detail["reason"] for detail in error.get("details", ()) if "reason" in detail] or codes
    if answer.status_code == 400 and "too long" in message:
        return SentenceTooLong("a sentence is too long")
    kind = NotRead if answer.is_client_error else GoogleProblem
    return kind(" ".join(["Google refuses:", str(answer.status_code), *map(str, codes[:1])]))
