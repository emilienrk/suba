"""Answers read aloud, with a fake Google and a fake Edge TTS."""

import asyncio
import base64
import json
import sys
from collections.abc import AsyncIterator
from datetime import UTC, datetime
from types import SimpleNamespace
from typing import Any

import httpx
import pytest

from suba import google_voice, spoken, voice
from suba.config import load
from suba.doctor import report

from .conftest import Harness
from .test_api import refused

KEY = "AIza-the_key_of_google"
KORE, CHARON = "fr-FR-Chirp3-HD-Kore", "fr-FR-Chirp3-HD-Charon"


class FakeGoogle:
    """It says `[voice|text]`."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self.requests: list[httpx.Request] = []
        self.answers: Any = None  # instead of a sound
        self.longest_sentence = 10_000
        original = google_voice.Google.__init__
        monkeypatch.setattr(google_voice.Google, "__init__", lambda google, settings, vault: original(
            google, settings, vault, httpx.MockTransport(self._answer)))

    @property
    def said(self) -> list[dict[str, Any]]:
        return [json.loads(request.content) for request in self.requests if request.method == "POST"]

    @property
    def texts(self) -> list[str]:
        return [body["input"]["text"] for body in self.said]

    async def _answer(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        if isinstance(self.answers, Exception):
            raise self.answers
        if self.answers is not None:
            return self.answers
        if request.url.path == "/v1/voices":
            return httpx.Response(200, json={"voices": [
                {"name": name, "languageCodes": [name[:5]], "ssmlGender": "FEMALE", "naturalSampleRateHertz": 24000}
                for name in (KORE, "en-US-Chirp3-HD-Kore", "fr-FR-Neural2-A")]})
        body = json.loads(request.content)
        text = body["input"]["text"]
        if any(len(sentence) > self.longest_sentence for sentence in text.split(".")):
            return httpx.Response(400, json={"error": {"code": 400, "status": "INVALID_ARGUMENT", "message":
                f'This request contains sentences that are too long. Sentence starting with: "{text[:20]}"'}})
        await asyncio.sleep(0.02 if text.startswith("First") else 0)  # the first piece comes last
        sound = f"[{body['voice']['name'].rpartition('-')[2]}|{text}]".encode()
        return httpx.Response(200, json={"audioContent": base64.b64encode(sound).decode()})


class FakeEdge:
    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self.said: list[tuple[str, str]] = []
        self.fails = False
        monkeypatch.setattr(voice, "find_spec", lambda name: name == "edge_tts" or None)
        monkeypatch.setitem(sys.modules, "edge_tts", SimpleNamespace(Communicate=self._communicate, list_voices=self._list))

    def _communicate(self, text: str, name: str) -> Any:
        self.said.append((text, name))

        async def stream() -> AsyncIterator[dict[str, Any]]:
            if self.fails:
                raise OSError("no network")
            yield {"type": "audio", "data": b"<edge|"}
            yield {"type": "WordBoundary", "offset": 1}
            yield {"type": "audio", "data": f"{text}>".encode()}
        return SimpleNamespace(stream=stream)

    async def _list(self) -> list[dict[str, str]]:
        if self.fails:
            raise OSError("no network")
        return [{"ShortName": "fr-FR-X", "FriendlyName": "Microsoft X", "Locale": "fr-FR", "Gender": "Female"}]


@pytest.fixture
def google(monkeypatch: pytest.MonkeyPatch) -> FakeGoogle:
    return FakeGoogle(monkeypatch)


@pytest.fixture
def edge(monkeypatch: pytest.MonkeyPatch) -> FakeEdge:
    return FakeEdge(monkeypatch)


def with_key(suba: Harness, **settings: Any) -> None:
    suba.configure(f"GOOGLE_TTS_API_KEY={KEY}\n", google_voice=settings)


async def answered(suba: Harness, text: str, conversation: str = "main") -> str:
    """The id of an answer that says this."""
    suba.app.say("SAY " + text.replace("\n", "\\n"), conversation)
    return str((await suba.ends(conversation=conversation))["id"])


async def heard(client: Any, answer: str) -> str:
    response = await client.http.get(f"/messages/{answer}/speech")
    assert (response.status_code, response.headers["content-type"]) == (200, "audio/mpeg"), response.text
    return str(response.text)


def count(suba: Harness) -> int:
    return int(suba.store.setting(google_voice.COUNT, {}).get("characters", 0))


async def test_without_a_key_nothing_changes(suba: Harness, google: FakeGoogle, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    client = await suba.client()
    answer = await answered(suba, "Hello")
    for path in (f"/messages/{answer}/speech", "/voices"):
        await refused(client.call("GET", path), "unavailable", 501)
    edge = FakeEdge(monkeypatch)
    assert await heard(client, answer) == "<edge|Hello>"
    await client.call("PATCH", "/agents/assistant", {"voice": "fr-FR-X"})
    await heard(client, answer)
    await client.call("PATCH", "/agents/assistant", {"voice": KORE})  # chosen while there was a key
    await heard(client, answer)
    assert edge.said == [("Hello", voice.DEFAULT), ("Hello", "fr-FR-X"), ("Hello", voice.DEFAULT)]
    assert (await client.call("GET", "/voices"))["voices"] == [{"id": "fr-FR-X", "name": "Microsoft X", "language": "fr-FR"}]
    await refused(client.call("GET", f"/messages/{suba.app.messages()[0]['id']}/speech"), "not_found", 404)
    edge.fails = True
    await refused(client.call("GET", f"/messages/{answer}/speech"), "unavailable", 501)
    assert google.requests == []


async def test_google_reads(suba: Harness, google: FakeGoogle, edge: FakeEdge) -> None:
    with_key(suba, speed=1.2)
    await suba.start()
    client = await suba.client()
    answer = await answered(suba, "Le **build** est [vert](https://x), le _rate limit_ non.")
    said = "Le build est vert, le rate limit non."
    assert await heard(client, answer) == f"[Kore|{said}]"
    request = google.requests[0]
    assert str(request.url) == "https://texttospeech.googleapis.com/v1/text:synthesize"
    assert request.headers["x-goog-api-key"] == KEY
    assert google.said[0] == {"input": {"text": said}, "voice": {"languageCode": "fr-FR", "name": KORE},
                              "audioConfig": {"audioEncoding": "MP3", "speakingRate": 1.2}}
    assert count(suba) == len(said) and edge.said == []
    await client.call("PATCH", "/agents/assistant", {"voice": CHARON})
    assert await heard(client, answer) == f"[Charon|{said}]"
    await client.call("PATCH", "/agents/assistant", {"voice": "fr-FR-X"})  # the choice of another family stays
    assert await heard(client, answer) == f"<edge|{said}>" and len(google.requests) == 2


@pytest.mark.parametrize(("failure", "counted"), [
    (httpx.Response(403, json={"error": {"code": 403, "status": "PERMISSION_DENIED", "message": f"{KEY} zanzibar",
                                         "details": [{"reason": "API_KEY_SERVICE_BLOCKED"}]}}), False),
    (httpx.Response(400, text="zanzibar"), False), (httpx.Response(400, json=["zanzibar"]), False),
    (httpx.ConnectError("zanzibar"), False), (httpx.ReadTimeout("zanzibar"), True), (httpx.Response(503), True),
    (httpx.Response(200, text="zanzibar"), True), (httpx.Response(200, json={}), True),
    (httpx.Response(200, json=["zanzibar"]), True), (httpx.Response(200, json={"audioContent": "?"}), True)])
async def test_edge_takes_over(suba: Harness, google: FakeGoogle, edge: FakeEdge, monkeypatch: pytest.MonkeyPatch,
                               caplog: pytest.LogCaptureFixture, failure: Any, counted: bool) -> None:
    """What Google surely did not read is not counted. Neither the key nor the text goes to the logs."""
    with_key(suba)
    await suba.start()
    client = await suba.client()
    answer = await answered(suba, "zanzibar")
    google.answers = failure
    caplog.clear()
    assert await heard(client, answer) == "<edge|zanzibar>"
    assert count(suba) == (8 if counted else 0) and edge.said == [("zanzibar", voice.DEFAULT)]
    logged = "\n".join(record.getMessage() + str(record.exc_info) for record in caplog.records if record.name.startswith("suba"))
    assert "instead of Google" in logged and KEY not in logged and "zanzibar" not in logged
    monkeypatch.setattr(voice, "find_spec", lambda name: None)
    error = await refused(client.call("GET", f"/messages/{answer}/speech"), "unavailable", 501)
    assert KEY not in str(error) and "zanzibar" not in str(error)


async def test_the_count_stops_before_the_bill(suba: Harness, google: FakeGoogle, edge: FakeEdge,
                                               monkeypatch: pytest.MonkeyPatch) -> None:
    now = datetime(2026, 12, 31, 12, tzinfo=UTC)
    monkeypatch.setattr(google_voice, "time", SimpleNamespace(time=lambda: now.timestamp()))
    with_key(suba, monthly_characters=25)
    await suba.start()
    answer = await answered(suba, "ten chars.")
    client = await suba.client()
    assert (await heard(client, answer))[0] == (await heard(client, answer))[0] == "["
    await suba.restart()
    client = await suba.client()
    assert (await heard(client, answer))[0] == "<" and count(suba) == 20 and len(google.requests) == 2
    now = datetime(2027, 1, 1, 7, 59, tzinfo=UTC)  # still December in California, where Google counts
    assert (await heard(client, answer))[0] == "<"
    now = datetime(2027, 1, 1, 8, 0, tzinfo=UTC)
    assert (await heard(client, answer))[0] == "[" and count(suba) == 10


async def test_two_readings_at_once_share_what_is_left(suba: Harness, google: FakeGoogle, edge: FakeEdge) -> None:
    """Each of them had room when it began."""
    with_key(suba, monthly_characters=25)
    await suba.start()
    reader = suba.suba.admin._reader
    sounds = await asyncio.gather(*(reader.speak("First one.", None) for _ in range(4)))
    assert sorted(sound[:1] for sound in sounds) == [b"<", b"<", b"[", b"["]
    assert count(suba) == 20 and len(google.requests) == 2


@pytest.mark.parametrize("key", [KEY, ""])
async def test_a_long_answer_is_read_to_its_end(suba: Harness, google: FakeGoogle, edge: FakeEdge, key: str) -> None:
    suba.configure(f"GOOGLE_TTS_API_KEY={key}\n")
    await suba.start()
    client = await suba.client()
    text = "First. " + " ".join(f"Phrase numéro {number} : l'été, le merge est prêt." for number in range(400)) + "\nLast"
    sound = await heard(client, await answered(suba, text))
    said = google.texts if key else [text for text, _ in edge.said]
    assert len(said) == 5 and max(len(piece.encode()) for piece in said) <= 4000
    assert all(piece.endswith(".") for piece in said if not piece.endswith("Last"))
    opening, closing = ("[Kore|", "]") if key else ("<edge|", ">")
    assert sound.startswith(opening + "First. Phrase") and sound.endswith("Last" + closing)
    assert sound.replace(closing + opening, " ").removeprefix(opening).removesuffix(closing).split() == text.split()
    assert count(suba) == (sum(map(len, said)) if key else 0)
    suba.store._db.execute("UPDATE messages SET text = ? WHERE role = 'agent'", ("x" * 50_001,))
    await refused(client.call("GET", f"/messages/{suba.app.answers()[0]['id']}/speech"), "too_large", 413)


async def test_a_sentence_that_google_finds_too_long(suba: Harness, google: FakeGoogle, edge: FakeEdge) -> None:
    google.longest_sentence = 250
    with_key(suba)
    await suba.start()
    client = await suba.client()
    text = "un deux, " * 40 + "fin"
    sound = await heard(client, await answered(suba, text))
    assert sound.startswith("[Kore|un deux, un deux") and edge.said == []
    assert len(google.texts) == 2 and count(suba) == len(google.texts[1])  # the first one was not read
    assert [word.strip(".,") for word in google.texts[1].split()] == [word.strip(",") for word in text.split()]


async def test_the_voices_of_both(suba: Harness, google: FakeGoogle, edge: FakeEdge) -> None:
    with_key(suba)
    await suba.start()
    client = await suba.client()
    google.answers, edge.fails = httpx.Response(503), True
    await refused(client.call("GET", "/voices"), "unreachable", 502)
    edge.fails = False
    theirs = [{"id": "fr-FR-X", "name": "Microsoft X", "language": "fr-FR"}]
    assert (await client.call("GET", "/voices"))["voices"] == theirs
    google.answers = None
    both = [{"id": KORE, "name": "Google Kore (female)", "language": "fr-FR"},
            {"id": "en-US-Chirp3-HD-Kore", "name": "Google Kore (female)", "language": "en-US"}, *theirs]
    asked = len(google.requests)
    assert (await client.call("GET", "/voices"))["voices"] == (await client.call("GET", "/voices"))["voices"] == both
    assert len(google.requests) == asked + 1 and count(suba) == 0


async def test_nothing_of_an_incognito_conversation_is_read(suba: Harness, google: FakeGoogle, edge: FakeEdge) -> None:
    with_key(suba)
    await suba.start()
    client = await suba.client()
    messages: dict[str, dict[str, Any]] = {}
    suba.app.on_incognito = lambda data: messages.update({row["id"]: row for row in data.get("messages", ())})
    await client.call("POST", "/incognito", {"id": "ghost"})
    await client.say("SAY zanzibar", "ghost")
    done = await suba.until(lambda: next((row for row in messages.values() if row["status"] == "done"
                                          and row["role"] == "agent"), None))
    assert done["text"] == "zanzibar"
    await refused(client.call("GET", f"/messages/{done['id']}/speech"), "not_found", 404)
    assert google.requests == [] and edge.said == []
    await client.call("POST", "/incognito/ghost/keep")  # like the others from now on
    kept = await suba.until(lambda: suba.app.answers("ghost"))
    assert await heard(client, kept[0]["id"]) == "[Kore|zanzibar]"


async def test_the_key_stays_on_the_server(suba: Harness, google: FakeGoogle, edge: FakeEdge) -> None:
    with_key(suba)
    await suba.start()
    client = await suba.client()
    assert await client.call("GET", "/secrets") == {"secrets": []}
    await refused(client.call("PUT", "/secrets/GOOGLE_TTS_API_KEY", {"value": "mine", "agents": ["assistant"]}), "invalid", 400)
    await refused(client.call("PATCH", "/agents/assistant", {"secrets": ["GOOGLE_TTS_API_KEY"]}), "invalid", 400)
    suba.store._db.execute("""UPDATE agents SET secrets = '["GOOGLE_TTS_API_KEY"]'""")  # from before it was reserved
    assert await suba.exchange(f"SAY it is {KEY}") == "it is •••"
    assert KEY not in json.dumps(suba.calls()[-1]["env"])
    google.answers = httpx.Response(400, json={"error": {"status": "INVALID_ARGUMENT", "message": f"no {KEY}"}})
    status = await client.http.get("/status", params={"checks": 1})
    assert "Google's voices: Google refuses: 400 INVALID_ARGUMENT" in status.text and KEY not in status.text


async def test_the_doctor_tries_the_key(suba: Harness, google: FakeGoogle, edge: FakeEdge) -> None:
    async def said() -> list[str]:
        return [str(check) for check in await report(load(suba.paths), suba.paths, {}) if "Google" in check.text]

    suba.configure()
    assert await said() == []
    with_key(suba)
    assert await said() == ["✓ Google accepts the key for its voices: 0 characters this month, of 900,000"]
    await suba.start()
    await heard(await suba.client(), await answered(suba, "zanzibar"))
    assert "8 characters this month" in (await said())[0]
    with_key(suba, voice="fr-FR-Chirp3-HD-Nobody")
    assert await said() == ["✗ Google's voices: there is no voice 'fr-FR-Chirp3-HD-Nobody'"]
    google.answers = httpx.ConnectError("no")
    assert await said() == ["✗ Google's voices: Google cannot be reached"]
    suba.configure("GOOGLE_TTS_API_KEY=not a key\n")
    assert await said() == ["✗ Google's voices: GOOGLE_TTS_API_KEY is not a key"]


# ── the text and the sound ──


@pytest.mark.parametrize(("text", "limit", "expected"), [
    ("One. Two! Three", 9, ["One. Two!", "Three"]), ("One. Two", 100, ["One. Two"]),
    ("Il dit « oui ! » et part. Fin", 28, ["Il dit « oui ! » et part.", "Fin"]),
    ("Version 3.14 is out. Go", 20, ["Version 3.14 is out.", "Go"]), ("- a\n- b\n", 4, ["- a", "- b"]),
    ("un, deux trois", 10, ["un,", "deux trois"]), ("abcdef", 4, ["abcd", "ef"]), ("ééé", 3, ["é", "é", "é"]),
    ("今日。明日。", 9, ["今日。", "明日。"])])
def test_pieces(text: str, limit: int, expected: list[str]) -> None:
    assert spoken.pieces(text, limit) == expected


def test_short_sentences() -> None:
    long = "word " * 39 + "one, " + "word " * 10 + "end!"
    found = spoken.short_sentences(f"Title\n{long}")
    assert found.startswith("Title. word") and "one. word" in found and found.endswith("end!")


def test_the_pieces_of_sound_lose_what_gives_their_length() -> None:
    header, frame = b"\xff\xf3\x44\xc4", b"\xff\xf3\x44\xc4" + b"\x11" * 92
    described = header + b"\0" * 9 + b"Info" + b"\0" * 60
    tag = b"ID3\x04\0\0\0\0\x01\x02" + b"t" * 130
    assert spoken.join([tag + described + frame]) == tag + described + frame  # alone, it is right
    assert spoken.join([tag + described + frame, described + frame * 2, frame]) == frame * 4
