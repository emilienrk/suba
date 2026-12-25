"""What the memories learn after each conversation, and how they are tidied at night. The clock is given to each run."""

import json
import sqlite3
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace
from typing import Any
from zoneinfo import ZoneInfo

import pytest

from suba import db
from suba.agents import LIMITS
from suba.attachments import NewFile
from suba.backends.agy import Agy
from suba.config import load
from suba.review import QUIET_S
from suba.store import Store

from .conftest import Harness

NOW = datetime(2026, 12, 24, 18, 0, tzinfo=ZoneInfo("Europe/Paris")).timestamp()
HOUR = 3600.0
MORNING = NOW + 14 * HOUR


@pytest.fixture(autouse=True)
def before(monkeypatch: pytest.MonkeyPatch) -> None:
    """What the server looks at by itself when it starts is the day of these tests too, not that of today."""
    monkeypatch.setattr("suba.review.time", SimpleNamespace(time=lambda: NOW))


def said(suba: Harness, text: str, conversation: str = "main", *, at: float = NOW, agent: str = "assistant",
         voice: str = "") -> None:
    """A message that was answered, with a voice note or not."""
    if suba.store.conversation(conversation) is None:
        suba.store.add_conversation(conversation, agent, "Title")
    name = f"{conversation}-{suba.store.revision}"
    note = NewFile(f"f-{name}", "note.m4a", 1, "voice", "audio/mp4", {"transcript": voice})
    suba.store.receive(name, conversation, text, complete=[note] if voice else [])
    suba.store._db.execute("UPDATE messages SET status = 'done', finished = 1, created_at = ? WHERE id = ?", (at, name))
    suba.store._db.execute("UPDATE conversations SET active_at = ? WHERE id = ?", (at, conversation))


def answers(suba: Harness, name: str, *changes: dict[str, Any]) -> None:
    (suba.fakes / f"{name}.json").write_text(json.dumps(changes))


def found(after: str, quote: str, file: str = "MEMORY.md", before: str = "", position: int = 1) -> dict[str, Any]:
    return {"file": file, "before": before, "after": after, "evidence": [{"id": str(position), "quote": quote}]}


async def run(suba: Harness, at: float) -> None:
    await suba.suba.admin._review.run(at)


def given(suba: Harness) -> dict[str, Any]:
    """The data of the last call."""
    data: dict[str, Any] = json.loads(suba.calls()[-1]["prompt"].split("\n\n")[-1])
    return data


@pytest.mark.parametrize("voice", [False, True])
async def test_a_fact_of_a_short_conversation(suba: Harness, voice: bool) -> None:
    await suba.start()
    fact = "Je suis devenu végétarien"
    said(suba, fact, voice=fact if voice else "")
    answers(suba, "review", found("Est végétarien", fact, "USER.md"))
    await run(suba, NOW + QUIET_S - 1)
    assert not suba.calls()
    await run(suba, NOW + QUIET_S + 1)
    assert "Est végétarien" in (suba.paths.workspace / "USER.md").read_text()
    assert given(suba)["messages"] == {"1": {"date": "Thursday 24/12/2026", "text": fact}}
    assert "haiku" not in suba.calls()[-1]["args"]  # the fake has none: with the model of the agent
    await run(suba, NOW + 2 * HOUR)
    assert len(suba.calls()) == 1


async def test_a_message_written_with_a_voice_note(suba: Harness) -> None:
    await suba.start()
    suba.store.add_conversation("main", "assistant", "Title")
    suba.store.receive("shared", "main", "", shared="J'ai un chien")
    suba.store._db.execute("UPDATE messages SET status = 'done'")
    said(suba, "Écoute", voice="J'ai adopté un chat")
    answers(suba, "review", found("A un chat", "J'ai adopté un chat", position=2))
    await run(suba, NOW + HOUR)
    assert given(suba)["messages"]["2"]["text"] == "Écoute\nJ'ai adopté un chat" and "chien" not in suba.calls()[-1]["prompt"]
    assert "A un chat" in (suba.paths.workspace / "MEMORY.md").read_text()


async def test_a_specialist_keeps_what_belongs_to_its_subject(suba: Harness) -> None:
    await suba.start(memory_write=0, own_memory=1, description="Sport")
    said(suba, "J'ai mal au genou depuis lundi")
    answers(suba, "review", found("Mal au genou depuis le 21/12/2026", "mal au genou", "OWN_MEMORY.md"),
            found("Mal au genou", "mal au genou"))
    await run(suba, NOW + HOUR)
    prompt = suba.calls()[-1]["prompt"]
    assert "for the private memory of one agent" in prompt and given(suba)["agent"]["description"] == "Sport"
    assert "21/12/2026" in (suba.paths.agent("assistant") / "OWN_MEMORY.md").read_text()
    assert "genou" not in (suba.paths.workspace / "MEMORY.md").read_text()


async def test_without_quota_the_facts_wait(suba: Harness) -> None:
    await suba.start()
    said(suba, "Je suis devenu végétarien")
    answers(suba, "review", found("Est végétarien", "végétarien"))
    suba.mode("claude", "quota")
    for hours in (1, 8, 15, 22):  # more than three times
        await run(suba, NOW + hours * HOUR)
    suba.mode("claude", "")
    await run(suba, NOW + 29 * HOUR)
    assert "Est végétarien" in (suba.paths.workspace / "MEMORY.md").read_text()


def fill(suba: Harness, *lines: str, file: str = "MEMORY.md", room: int = 0) -> Path:
    path = suba.paths.workspace / file
    text = "".join(f"{line}\n" for line in lines)
    missing = LIMITS[file] - room - len(text) - 1
    path.write_text(text + ("x" * missing + "\n" if room >= 0 and missing > 0 else ""))
    return path


async def test_a_fact_waits_for_room(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    memory = fill(suba, "A un chat", "Possède un chat roux", room=5)
    await run(suba, NOW)
    said(suba, "Je suis devenu végétarien")
    answers(suba, "review", found("Est végétarien", "végétarien"))
    await run(suba, NOW + HOUR)
    assert "végétarien" not in memory.read_text() and (await client.call("GET", "/memory"))["changes"] == []
    answers(suba, "tidy", {"file": "MEMORY.md", "facts": [1, 2], "text": "A un chat roux"})
    await run(suba, MORNING)
    assert given(suba)["memory"]["MEMORY.md"]["aim"] < LIMITS["MEMORY.md"] * .8
    assert memory.read_text().startswith("A un chat roux\n") and memory.read_text().endswith("Est végétarien\n")
    fact = (await client.call("GET", "/memory"))["files"][1]["facts"][-1]
    assert fact == {"text": "Est végétarien", "quotes": "“végétarien”"}


async def test_room_that_the_user_makes(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    memory = fill(suba, room=5)
    said(suba, "Je suis devenu végétarien")
    answers(suba, "review", found("Est végétarien", "végétarien"))
    await run(suba, NOW + HOUR)
    await client.call("PATCH", "/memory", {"file": "MEMORY.md", "text": "A un chat"})
    await run(suba, NOW + HOUR + 60)
    assert memory.read_text() == "A un chat\nEst végétarien\n" and len(suba.calls()) == 1


async def two_facts(suba: Harness) -> Path:
    """The same one twice, each with its words, the day before."""
    await suba.start()
    await run(suba, NOW)
    said(suba, "J'ai un chat")
    answers(suba, "review", found("A un chat", "J'ai un chat"))
    await run(suba, NOW + HOUR)
    said(suba, "Mon chat s'appelle Pixel", at=NOW + HOUR)
    answers(suba, "review", found("Son chat s'appelle Pixel", "Mon chat s'appelle Pixel", position=2))
    await run(suba, NOW + 2 * HOUR)
    memory = suba.paths.workspace / "MEMORY.md"
    assert memory.read_text() == "A un chat\nSon chat s'appelle Pixel\n"
    answers(suba, "tidy", {"file": "MEMORY.md", "facts": [1, 2], "text": "A un chat, Pixel"})
    return memory


async def test_a_night_merges_what_is_said_twice(suba: Harness) -> None:
    memory = await two_facts(suba)
    client = await suba.client()
    before = memory.read_text()
    calls = len(suba.calls())
    await run(suba, NOW + 8 * HOUR)  # 2 o'clock
    assert len(suba.calls()) == calls
    await run(suba, MORNING)  # the server may have been off at 3
    assert memory.read_text() == "A un chat, Pixel\n"
    assert [fact["text"] for fact in given(suba)["memory"]["MEMORY.md"]["facts"]] == ["A un chat", "Son chat s'appelle Pixel"]
    view = await client.call("GET", "/memory")
    assert view["files"][1]["facts"][-1]["quotes"] == "“J'ai un chat”\n“Mon chat s'appelle Pixel”"
    assert view["changes"][0]["before"] == "A un chat\nSon chat s'appelle Pixel" and len(view["changes"]) == 3
    await run(suba, MORNING + 24 * HOUR)
    assert len(suba.calls()) == calls + 1  # nothing has changed since
    undone = await client.call("POST", f"/memory/changes/{view['changes'][0]['id']}/undo")
    assert memory.read_text() == before and [fact["quotes"] for fact in undone["files"][1]["facts"]] == [
        "“J'ai un chat”", "“Mon chat s'appelle Pixel”"]
    await run(suba, MORNING + 48 * HOUR)
    assert memory.read_text() == before  # what the user took back stays


async def test_a_fact_that_comes_during_the_night(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    memory = await two_facts(suba)
    ask = suba.engine.ask

    async def meanwhile(*arguments: Any, **options: Any) -> Any:
        turn = await ask(*arguments, **options)
        memory.write_text(memory.read_text() + "Est végétarien\n")
        return turn

    monkeypatch.setattr(suba.engine, "ask", meanwhile)
    await run(suba, MORNING)
    assert memory.read_text() == "A un chat, Pixel\nEst végétarien\n"
    monkeypatch.setattr(suba.engine, "ask", ask)
    calls = len(suba.calls())
    answers(suba, "tidy")
    await run(suba, MORNING + 24 * HOUR)
    assert len(suba.calls()) == calls + 1  # the night did not see it: it is for the next one


async def test_a_night_that_fails_and_its_nonsense(suba: Harness) -> None:
    memory = await two_facts(suba)
    before, calls = memory.read_text(), len(suba.calls())
    (suba.fakes / "tidy.json").write_text("nonsense")
    await run(suba, MORNING)
    await run(suba, MORNING + HOUR)
    assert memory.read_text() == before and len(suba.calls()) == calls + 1
    answers(suba, "tidy", *({"file": "MEMORY.md", "facts": numbers, "text": text} for numbers, text in (
        ([1, 9], "x"), ([], "x"), ([1], "A un chat et un très grand chien"), ([1, 2], "two\nlines"), ([True], ""), ([1], "A un chat"))),
        {"file": "SOUL.md", "facts": [1], "text": ""}, {"file": "MEMORY.md", "facts": [2], "text": ""},
        {"file": "MEMORY.md", "facts": [2, 1], "text": ""})
    await run(suba, MORNING + 7 * HOUR)
    assert memory.read_text() == "A un chat\n"


async def test_an_undo_in_a_full_memory(suba: Harness) -> None:
    memory = await two_facts(suba)
    client = await suba.client()
    await run(suba, MORNING)
    change = (await client.call("GET", "/memory"))["changes"][0]["id"]
    text = memory.read_text()
    memory.write_text(text + "x" * (LIMITS["MEMORY.md"] - len(text) - 1) + "\n")
    await client.call("POST", f"/memory/changes/{change}/undo")
    text = memory.read_text()
    assert "\nSon chat s'appelle Pixel\n" in text and len(text) > LIMITS["MEMORY.md"]
    await suba.exchange("hello", "other")
    assert "[cut here" not in (suba.paths.agent("assistant") / "AGENTS.md").read_text()
    # Even over its limit, it can be made shorter by hand.
    await client.call("PATCH", "/memory", {"file": "MEMORY.md", "text": text.replace("A un chat\n", "")})
    await run(suba, MORNING + 24 * HOUR)
    assert "aim" in given(suba)["memory"]["MEMORY.md"]


async def test_an_isolated_agent_finds_its_own_conversations(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await client.call("POST", "/agents", {"name": "Coach", "memory": False, "own_memory": True})
    said(suba, "Le code du portail est zèbre", "general")
    said(suba, "Mon record est zèbre", "sport", agent="coach")
    suba.store.add_conversation("now", "coach", "Now")
    found_ = await suba.exchange('TOOL history {"query": "zèbre"}', "now")
    assert "conversation sport" in found_ and "general" not in found_
    assert "Mon record" in await suba.exchange('TOOL history {"conversation": "sport"}', "now")
    assert "there is no conversation" in await suba.exchange('TOOL history {"conversation": "general"}', "now")
    assert "Your past conversations" in (suba.paths.agent("coach") / "AGENTS.md").read_text()
    await client.call("PATCH", "/agents/coach", {"own_memory": False})
    assert await suba.exchange('TOOL history {"query": "zèbre"}', "now") == "unknown tool 'history'"
    both = await suba.exchange('TOOL history {"query": "zèbre"}', "other")
    assert "sport" in both and "general" in both


async def test_the_cheap_model_goes_first(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start(models='{"claude": "opus"}')
    backend = suba.engine.backends["claude"]
    monkeypatch.setattr(backend, "last_models", {"opus": "", "haiku": ""})
    monkeypatch.setattr(backend, "_models_at", 2e12)
    said(suba, "Je suis devenu végétarien")
    answers(suba, "review", {**found("Est végétarien", "végétarien"), "file": "memory"})
    await run(suba, NOW + HOUR)
    answers(suba, "review", found("Est végétarien", "végétarien"))
    await run(suba, NOW + 8 * HOUR)
    assert [call["args"][call["args"].index("--model") + 1] for call in suba.calls()] == ["haiku", "opus"]
    assert "Est végétarien" in (suba.paths.workspace / "MEMORY.md").read_text()


async def test_a_cheap_model_of_the_same_provider(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    for name, names, model, expected in (
            ("claude", ["opus", "haiku"], "opus", "haiku"), ("claude", ["opus"], "opus", "opus"),
            ("agy", ["gemini-4-carbon-low", "gemini-4-hydrogen-high", "gemini-4-hydrogen-low"], None, "gemini-4-hydrogen-low"),
            ("opencode", ["paid/x-mini", "mine/minimax", "mine/x-flash"], "mine/x", "mine/x-flash"),
            ("opencode", ["paid/x-mini"], None, None)):
        backend = suba.engine.backends[name]
        monkeypatch.setattr(backend, "last_models", dict.fromkeys(names, ""))
        monkeypatch.setattr(backend, "_models_at", 2e12)
        assert await backend.light_model(model) == expected
    suggested = Agy(load(suba.paths), suba.paths).suggestions
    assert not any(Agy.light.search(name) for name in suggested)


def test_the_former_changes_are_kept(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = tmp_path / "data.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", db.MIGRATIONS[:7])
        database = db.connect(file)
    changes = [{"id": str(n), "date": "2026-12-22 18:05 CET", "file": "USER.md", "before": "", "after": f"Fact {n}",
                "quotes": f"“{n}”", "position": n, **({"agent": None} if n else {})} for n in (2, 1, 0)]
    changes.append({**changes[0], "id": "own", "agent": "coach"})
    database.execute("INSERT INTO settings VALUES ('memory_changes', ?), ('other', '1')", (json.dumps(changes),))
    database.close()
    store = Store(file, print)
    assert [(one.id, one.after, one.quotes, one.position) for one in store.memory_changes(None, "done")] == [
        (str(n), f"Fact {n}", f"“{n}”", n) for n in (2, 1, 0)]
    assert [one.id for one in store.memory_changes("coach", "done")] == ["own"]
    assert store.setting("memory_changes") is None and store.setting("other") == 1
    with pytest.raises(sqlite3.IntegrityError):
        store.add_memory_change(None, "nope", {**changes[0]})
