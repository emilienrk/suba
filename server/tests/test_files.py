"""Files: those that the app sends in parts, and those that the agents send."""

import hashlib
import json
import random
import time
from collections import namedtuple
from typing import Any

import pytest

from suba import attachments, voice

from .client import Client
from .conftest import Harness
from .test_api import refused


async def put(client: Client, upload: dict[str, Any], content: bytes, part: int = 0, key: str = "") -> int:
    # As the background session of iOS does it: with the key of the file, and no token.
    response = await client.http.put(f"/files/{upload['id']}/parts/{part}", content=content,
                                     headers={"Upload-Key": key or upload["key"], "Authorization": ""})
    return response.status_code


async def test_parts_in_any_order_then_the_turn_begins(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(attachments, "PART_SIZE", 1000)
    monkeypatch.setattr("suba.service.PART_SIZE", 1000)
    await suba.start()
    client = await suba.client()
    content = random.Random(1).randbytes(12_345)
    message = await client.say("what is it?", "main", files=[
        {"id": "video", "name": "../../IMG 1.mov", "size": len(content), "kind": "video", "mime": "video/quicktime",
         "info": {"width": 1920}}])
    await client.say("hurry", "main")
    upload, = message["uploads"]
    assert (message["status"], upload["parts"], upload["part_size"]) == ("waiting", 13, 1000)
    order = [*range(12), 4, 4]
    random.Random(2).shuffle(order)
    order.append(12)  # the only one that is still missing at the restart
    for part in order[:-1]:
        assert await put(client, upload, content[part * 1000:(part + 1) * 1000], part) == 200
    left = (await client.call("GET", "/files/video/parts"))["missing"]
    assert left == [12]
    await suba.restart()  # the app is closed, and the server restarts: nothing is lost
    client.http.base_url = f"http://127.0.0.1:{suba.suba.port}/v1"
    assert not suba.calls()
    await put(client, upload, content[order[-1] * 1000:(order[-1] + 1) * 1000], order[-1])
    await suba.ends()
    path = suba.paths.files / "video" / "IMG 1.mov"
    assert hashlib.sha256(path.read_bytes()).digest() == hashlib.sha256(content).digest()
    prompt = suba.calls()[0]["prompt"]
    assert "what is it?" in prompt and str(path) in prompt and "2. hurry" in prompt
    assert suba.app.messages()[0]["files"][0] == {**suba.app.messages()[0]["files"][0], "name": "IMG 1.mov", "complete": True}
    await client.sign_in()
    whole = await client.http.get("/files/video")
    part = await client.http.get("/files/video", headers={"Range": "bytes=100-199"})
    assert whole.content == content and (part.status_code, part.content) == (206, content[100:200])
    await client.call("POST", "/conversations/delete", {"ids": ["main"]})
    assert not path.parent.exists()


async def test_what_an_upload_refuses(suba: Harness, monkeypatch: pytest.MonkeyPatch) -> None:
    await suba.start()
    client = await suba.client()
    file = {"id": "f", "name": "a.txt", "size": 5}
    upload = (await client.say("", "main", files=[file]))["uploads"][0]
    assert await put(client, upload, b"12345", key="nope") == 401
    assert await put(client, upload, b"12345", part=1) == 400
    for content in (b"1234", b"123456"):
        assert await put(client, upload, content) == 400
    assert suba.app.messages()[0]["status"] == "waiting" and not suba.calls()
    await refused(client.call("GET", "/files/f"), "not_found", 404)
    await refused(client.say("x", "main", files=[file]), "conflict", 409)
    await refused(client.say("x", "main", files=[{**file, "id": "../x"}]), "invalid", 400)
    await refused(client.say("x", "main", files=[{**file, "id": "g", "size": -1}]), "invalid", 400)
    usage = namedtuple("usage", "total used free")
    with monkeypatch.context() as patch:
        patch.setattr("shutil.disk_usage", lambda _: usage(0, 0, 1024**3 + 4))
        await refused(client.say("x", "main", files=[{**file, "id": "g"}]), "no_space", 507)
    assert await put(client, upload, b"12345") == 200
    await suba.ends()
    assert "Look at the attached file(s)." in suba.calls()[0]["prompt"]


async def test_a_message_that_waits_for_its_files_can_be_taken_back(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    message = await client.say("look", "main", files=[{"id": "f", "name": "a", "size": 5}])
    await client.say("next", "main")
    assert not suba.calls()
    await client.call("DELETE", f"/messages/{message['id']}")
    assert (await suba.ends())["text"] == "ECHO next" and not (suba.paths.files / "f").exists()


async def test_files_that_never_come(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    upload = (await client.say("look", "main", files=[{"id": "f", "name": "a", "size": 5}]))["uploads"][0]
    await client.say("next", "main")
    suba.store._db.execute("UPDATE files SET created_at = ?", (time.time() - 8 * 86400,))
    assert await put(client, upload, b"12345") == 401
    suba.service.keep_house()
    assert (await suba.ends())["text"] == "ECHO next" and len(suba.app.messages()) == 2


async def test_previews_and_the_list_of_files(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    for number, name in enumerate(("cat.png", "100%_dog.png", "bill.pdf")):
        kind = "image" if name.endswith("png") else "document"
        upload = (await client.say("", f"c{number}", files=[{"id": f"f{number}", "name": name, "size": 1, "kind": kind}]))["uploads"][0]
        assert await put(client, upload, b"x") == 200

    async def found(**query: Any) -> list[str]:
        return [file["name"] for file in (await client.call("GET", "/files", params=query))["files"]]

    assert await found() == ["bill.pdf", "100%_dog.png", "cat.png"] and await found(kind="image", q="cat") == ["cat.png"]
    assert await found(q="%_") == ["100%_dog.png"] and await found(q="_at") == []
    await refused(client.call("GET", "/files/f0/preview"), "not_found", 404)
    assert (await client.http.put("/files/f0/preview", content=b"\xff\xd8jpeg")).status_code == 200
    assert (await client.http.put("/files/f0/preview", content=b"<html>")).status_code == 400
    assert (await client.http.get("/files/f0/preview")).content == b"\xff\xd8jpeg"
    # The same file again, for another message. Each copy has its own life.
    await client.say("change it", "again", attach=["f0"])
    await suba.ends(conversation="again")
    again = suba.app.messages("again")[0]["files"][0]
    assert again["id"] != "f0" and any(str(suba.paths.files / again["id"] / "cat.png") in call["prompt"] for call in suba.calls())
    await client.call("POST", "/conversations/delete", {"ids": ["c0"]})
    assert (await client.http.get(f"/files/{again['id']}")).content == b"x"
    suba.store.update_conversations(["again"], {"locked": 1})
    assert await found(q="cat") == []


async def test_folders(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    for number in range(3):
        upload = (await client.say("", f"c{number}", files=[{"id": f"f{number}", "name": f"{number}.pdf", "size": 1}]))["uploads"][0]
        assert upload["id"] == f"f{number}" and await put(client, upload, b"x") == 200
    for number in range(3):
        await suba.ends(conversation=f"c{number}")  # a turn at work writes too, and the revisions are counted below

    async def folders() -> dict[str, int]:
        return {one["name"]: one["files"] for one in (await client.call("GET", "/files"))["folders"]}

    async def inside(folder: str) -> list[str]:
        return [file["id"] for file in (await client.call("GET", "/files", params={"folder": folder}))["files"]]

    assert await folders() == {} and await inside("Bills") == []
    revision = suba.store.revision
    await client.call("PATCH", "/files", {"ids": ["f0", "f2"], "folder": "  Bills   2026 "})
    assert suba.store.revision == revision + 1  # a single change, with the messages
    await suba.until(lambda: suba.app.messages("c0")[0]["files"][0]["folder"] == "Bills 2026")
    assert suba.app.messages("c1")[0]["files"][0]["folder"] is None
    assert await folders() == {"Bills 2026": 2} and await inside("Bills 2026") == ["f2", "f0"]
    await client.call("PATCH", "/files", {"ids": ["f0"], "folder": "Été"})
    assert await folders() == {"Bills 2026": 1, "Été": 1}
    for folder in ("", "  ", "x" * 61, ["a"]):
        await refused(client.call("PATCH", "/files", {"ids": ["f0"], "folder": folder}), "invalid", 400)
    await refused(client.call("PATCH", "/files", {"folder": "x"}), "invalid", 400)
    await refused(client.call("PATCH", "/files", {"ids": ["f1", "nope"], "folder": "x"}), "not_found", 404)
    await client.call("PATCH", "/files", {"ids": ["f0"]})  # nothing is asked, so it does not move
    await client.say("again", "copy", attach=["f0"])
    assert await folders() == {"Bills 2026": 1, "Été": 1}
    # A folder goes with its last file.
    await client.call("PATCH", "/files", {"ids": ["f0"], "folder": None})
    assert await folders() == {"Bills 2026": 1}
    suba.store.update_conversations(["c2"], {"locked": 1})
    assert await folders() == {} and await inside("Bills 2026") == []
    suba.store.update_conversations(["c2"], {"locked": 0})
    await client.call("POST", "/conversations/delete", {"ids": ["c2"]})
    assert await folders() == {}


async def test_deleting_files(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    for number, info in enumerate(({}, {}, {"transcript": "buy milk"})):
        kind = "voice" if info else "image"
        upload = (await client.say("", "main", files=[
            {"id": f"f{number}", "name": f"{number}.png", "size": 1, "kind": kind, "info": info}]))["uploads"][0]
        assert await put(client, upload, b"x") == 200
        await suba.ends()
    await client.http.put("/files/f0/preview", content=b"\xff\xd8jpeg")
    await client.call("PATCH", "/files", {"ids": ["f0"], "folder": "Trips"})
    await client.say("again", "other", attach=["f0"])
    await suba.ends(conversation="other")
    given = suba.app.messages("other")[0]["files"][0]["id"]
    before = suba.app.messages()[-1]["id"]
    await client.call("POST", f"/messages/{before}/branch", {"conversation": "early"})
    early = suba.app.messages("early")[0]["files"][0]["id"]

    async def listed() -> set[str]:
        return {file["id"] for file in (await client.call("GET", "/files"))["files"]}

    revision = suba.store.revision
    await client.call("POST", "/files/delete", {"ids": ["f0", "f2", "nope"]})
    await client.call("POST", "/files/delete", {"ids": ["f0"]})  # nothing more
    assert suba.store.revision == revision + 1
    await suba.until(lambda: suba.app.messages()[0]["files"][0]["deleted"])
    file = suba.app.messages()[0]["files"][0]
    assert (file["id"], file["name"], file["complete"], file["folder"]) == ("f0", "0.png", True, None)
    assert not (suba.paths.files / "f0").exists() and not (suba.paths.files / "f2").exists()
    for method, path, body in (("GET", "/files/f0", None), ("GET", "/files/f0/preview", None),
                               ("PATCH", "/files", {"ids": ["f0"], "folder": "x"})):
        await refused(client.call(method, path, body), "not_found", 404)
    assert (await client.http.put("/files/f0/preview", content=b"\xff\xd8late")).status_code == 404
    await refused(client.say("x", "main", attach=["f0"]), "not_found", 404)
    # The other messages that have the same content keep it, and that of the branch is listed in its place.
    for one in (given, early):
        assert (await client.http.get(f"/files/{one}")).content == b"x"
        assert (await client.http.get(f"/files/{one}/preview")).content == b"\xff\xd8jpeg"
    assert {"f1", given, early} <= await listed() and not {"f0", "f2"} & await listed()

    # The conversation goes on, with what is left, and so does a copy of it.
    suba.store.lose_session(suba.store.sessions("main")[0])
    await suba.exchange("and now?")
    prompt = suba.calls()[-1]["prompt"]
    assert "0.png (deleted by the user since)" in prompt and "buy milk" in prompt and str(suba.paths.files / "f1") in prompt
    assert f"\n- {suba.paths.files / 'f0'}" not in prompt  # the answer that the fake agent gave then still has it
    await client.call("POST", f"/messages/{suba.app.answers()[-1]['id']}/branch", {"conversation": "late"})
    copies = [message["files"][0] for message in suba.app.messages("late") if message["files"]]
    assert [copy["deleted"] for copy in copies] == [True, False, True] and copies[0]["id"] != "f0"
    assert await suba.exchange("go on", conversation="late")
    await client.call("POST", "/conversations/delete", {"ids": ["main", "late"]})


async def test_a_file_deleted_before_its_agent_has_it(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    uploads = (await client.say("", "main", files=[{"id": name, "name": f"{name}.pdf", "size": 1} for name in "ab"]))["uploads"]
    assert await put(client, uploads[0], b"x") == 200
    await refused(client.call("POST", "/files/delete", {"ids": ["b"]}), "conflict", 409)
    await client.call("POST", "/files/delete", {"ids": ["a"]})
    assert await put(client, uploads[1], b"x") == 200
    await suba.ends()
    prompt = suba.calls()[0]["prompt"]
    assert "a.pdf (deleted by the user since)" in prompt and str(suba.paths.files / "b" / "b.pdf") in prompt


async def test_files_of_an_agent(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    out = suba.paths.agent("assistant") / "out"
    await suba.exchange("hello")
    (out / "page.html").write_text("<h1>Hi</h1>")
    (out / "a.png").write_bytes(b"png")
    answer = await suba.exchange(f"SAY Here:\\nMEDIA:{out}/page.html\\nMEDIA:{out}/a.png\\nMEDIA:/no/file\\nMEDIA:{suba.paths.env}")
    assert answer.startswith("Here:\n\n✗ /no/file is not a file") and f"✗ {suba.paths.env} cannot be sent" in answer
    files = suba.app.answers()[-1]["files"]
    assert [(file["kind"], file["name"]) for file in files] == [("page", "page.html"), ("image", "a.png")]
    (out / "page.html").unlink()  # the copy does not depend on it
    response = await client.http.get(f"/files/{files[0]['id']}")
    assert response.text == "<h1>Hi</h1>" and response.headers["content-security-policy"] == "sandbox"
    assert "attachment" in response.headers["content-disposition"]


async def test_a_message_and_a_file_during_the_work(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    file = suba.paths.agent("assistant") / "out" / "a.txt"
    file.write_text("x")
    assert await suba.exchange(f"TOOL send {json.dumps({'text': 'Half done', 'file': str(file)})}") == "Sent."
    sent, final = suba.app.messages()[-2:]
    assert (sent["text"], sent["status"], sent["files"][0]["name"]) == ("Half done", "done", "a.txt")
    assert final["text"] == "Sent." and final["position"] > sent["position"]
    assert await suba.exchange('TOOL send {"file": "/no/file"}') == "/no/file is not a file, or its path is not absolute"
    await suba.exchange("next")
    assert "Half done" not in suba.calls()[-1]["prompt"]  # it knows what it sent


@pytest.mark.parametrize(("agent", "transcript", "whisper", "expected"), [
    ("claude", "buy milk", None, "written down automatically) buy milk"),
    ("claude", "", "buy bread", "written down automatically) buy bread"), ("claude", "", None, "not written down"),
    ("agy", "", "buy bread", "listen to the attached audio file"), ("agy", "buy milk", None, "listen to the attached")])
async def test_voice_notes(suba: Harness, monkeypatch: pytest.MonkeyPatch, agent: str, transcript: str,
                           whisper: str | None, expected: str) -> None:
    async def transcribe(path: Any, model: str) -> str:
        assert path.read_bytes() == b"ogg" and model == "small"
        if agent == "agy":  # it does not wait for the words, which are only for the user
            await suba.until(suba.calls)
        return whisper or ""

    monkeypatch.setattr(voice, "can_transcribe", lambda: whisper is not None)
    monkeypatch.setattr(voice, "transcribe", transcribe)
    await suba.start(agent)
    client = await suba.client()
    info = {"seconds": 2, **({"transcript": transcript} if transcript else {})}
    upload = (await client.say("", "main", files=[{"id": "v", "name": "note.ogg", "size": 3, "kind": "voice", "info": info}]))["uploads"][0]
    await put(client, upload, b"ogg")
    await suba.ends()
    prompt, said = suba.calls()[0]["prompt"], transcript or whisper or ""
    assert expected in prompt and "note.ogg" in prompt and prompt.count(said or "note.ogg") == (0 if agent == "agy" else 1)
    await suba.until(lambda: suba.app.messages()[0]["text"] == said)
    assert suba.app.messages()[0]["files"][0]["info"].get("transcript", "") == said
    if said:
        assert (await suba.service.search(said))[-1].message_id == suba.app.messages()[0]["id"]
