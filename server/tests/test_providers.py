"""The API keys and the accounts of opencode, which keeps them itself."""

import asyncio
import json
import os
import sqlite3
from contextlib import closing
from typing import Any

import pytest

from suba import providers
from suba.pilot import Pilot
from suba.tools import Tools

from .client import ApiError, Client
from .conftest import Harness
from .test_api import refused

KEY = "sk-very-secret-123"
ROUTE = "/backends/opencode/providers"


async def ready(suba: Harness) -> Client:
    await suba.start()
    return await suba.client()


async def connected(client: Client, provider: str) -> list[dict[str, Any]]:
    return [one for one in (await client.call("GET", ROUTE))["connected"] if one["provider"] == provider]


async def add(client: Client, provider: str, key: str = KEY, **more: Any) -> dict[str, Any]:
    answer: dict[str, Any] = await client.call("PUT", f"{ROUTE}/{provider}/key", {"key": key, **more})
    return answer


def sign_in(suba: Harness, provider: str) -> None:
    """An account, as `opencode auth login` leaves it."""
    file = suba.home / ".local/share/opencode/opencode.db"
    with closing(sqlite3.connect(file)) as database, database:
        database.execute("UPDATE credential SET active = 0 WHERE provider = ?", (provider,))
        database.execute("INSERT INTO credential (id, provider, label, method, active) VALUES ('cred_me', ?, 'me@mail.example', 'oauth', 1)", (provider,))


def keys(suba: Harness) -> list[str]:
    with closing(sqlite3.connect(suba.home / ".local/share/opencode/opencode.db")) as database:
        return [row[0] for row in database.execute("SELECT secret FROM credential WHERE secret IS NOT NULL ORDER BY at")]


def still_running(suba: Harness) -> list[int]:
    running = []
    for line in (suba.fakes / "serves.jsonl").read_text().splitlines():
        pid = json.loads(line)["pid"]
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            continue
        running.append(pid)
    return running


async def test_what_is_connected_and_what_can_be(suba: Harness) -> None:
    client = await ready(suba)
    found = await client.call("GET", ROUTE)
    assert found["connected"] == [  # not the free models of opencode, nor its MCP servers
        {"id": "", "provider": "local", "name": "Local", "kind": "server", "label": "", "active": True}]
    assert [one["name"] for one in found["available"]] == ["Acme", "LiteLLM", "Local", "OpenAI"]
    assert found["available"][1]["fields"] == [
        {"key": "baseURL", "title": "LiteLLM proxy URL", "placeholder": "http://localhost:4000"}]
    flags = {one["name"]: one["providers"] for one in (await client.call("GET", "/backends"))["backends"]}
    assert flags == {"claude": False, "agy": False, "opencode": True, "codex": False}


async def test_a_key_is_added_replaced_and_removed(suba: Harness) -> None:
    client = await ready(suba)
    suba.store.set_setting("quotas", {"opencode": {"at": 1, "windows": []}, "claude": {"at": 1, "windows": []}})
    assert await add(client, "acme", f"  {KEY}\n") == {"replaced": True}
    assert keys(suba) == [KEY] and "acme/large" in suba.engine.backends["opencode"].last_models
    assert list(suba.store.setting("quotas", {})) == ["claude"]
    engine = next(one for one in (await client.call("GET", "/backends"))["backends"] if one["name"] == "opencode")
    assert "acme/large" in [one["id"] for one in engine["models"]]  # to choose for an agent
    first, = await connected(client, "acme")
    assert (first["kind"], first["active"]) == ("key", True)
    assert await add(client, "acme", "sk-other", replaces=first["id"]) == {"replaced": True}
    second, = await connected(client, "acme")
    assert keys(suba) == ["sk-other"] and second["id"] != first["id"]
    await client.call("DELETE", f"/backends/opencode/connections/{second['id']}")
    assert keys(suba) == [] and await connected(client, "acme") == []
    assert "acme/large" not in suba.engine.backends["opencode"].last_models
    await add(client, "litellm", answers={"baseURL": " http://proxy.example "})
    assert len(await connected(client, "litellm")) == 1 and not still_running(suba)


async def test_an_account_stays_beside_the_key(suba: Harness) -> None:
    client = await ready(suba)
    await client.call("GET", ROUTE)
    sign_in(suba, "openai")
    await add(client, "openai")
    key, account = await connected(client, "openai")
    assert (key["kind"], key["active"], account["kind"], account["active"]) == ("key", True, "account", False)
    assert account["label"] == "me@mail.example"
    # An account is never what a key replaces.
    await refused(add(client, "openai", "sk-other", replaces=account["id"]), "invalid", 400)
    assert keys(suba) == [KEY]
    await add(client, "openai", "sk-other", replaces=key["id"])
    key, account = await connected(client, "openai")
    assert keys(suba) == ["sk-other"] and account["id"] == "cred_me"
    await client.call("DELETE", f"/backends/opencode/connections/{key['id']}")
    account, = await connected(client, "openai")
    assert account["id"] == "cred_me"


async def test_the_former_key_cannot_be_removed(suba: Harness) -> None:
    client = await ready(suba)
    await add(client, "acme")
    first, = await connected(client, "acme")
    suba.mode("opencode", "delete-fails")
    assert await add(client, "acme", "sk-other", replaces=first["id"]) == {"replaced": False}
    new, old = await connected(client, "acme")
    assert new["active"] and old["id"] == first["id"] and keys(suba) == [KEY, "sk-other"]
    await refused(client.call("DELETE", f"/backends/opencode/connections/{old['id']}"), "unavailable", 501)


async def test_two_devices_at_once(suba: Harness) -> None:
    client = await ready(suba)
    await add(client, "acme")
    first, = await connected(client, "acme")
    await asyncio.gather(*(add(client, "acme", key, replaces=first["id"]) for key in ("sk-phone", "sk-mac")))
    assert sorted(keys(suba)) == ["sk-mac", "sk-phone"]


@pytest.mark.parametrize("mode", ["silent", "no-plugins", "old", "add-fails"])
async def test_opencode_does_not_answer(suba: Harness, monkeypatch: pytest.MonkeyPatch, mode: str) -> None:
    client = await ready(suba)
    await client.call("GET", ROUTE)
    monkeypatch.setattr(providers, "_LIMIT_S", 1.0)
    suba.mode("opencode", mode)
    error = await refused(add(client, "acme"), "unavailable", 501)
    assert KEY not in str(error) and not still_running(suba) and keys(suba) == []


async def test_a_request_that_is_given_up(suba: Harness) -> None:
    await ready(suba)
    suba.mode("opencode", "silent")
    asking = asyncio.create_task(suba.suba.admin.providers("opencode"))
    await suba.until(lambda: (suba.fakes / "serves.jsonl").exists() and still_running(suba))
    asking.cancel()
    with pytest.raises(asyncio.CancelledError):
        await asking
    assert not still_running(suba)
    suba.mode("opencode", "ok")
    assert (await suba.suba.admin.providers("opencode"))["available"]  # the lock is free again


async def test_what_is_refused(suba: Harness) -> None:
    client = await ready(suba)
    for key in ("", "  \n\t ", "two\nlines"):
        await refused(add(client, "acme", key), "invalid", 400)
    assert not (suba.fakes / "serves.jsonl").exists()
    await refused(add(client, "nobody"), "not_found", 404)
    await refused(add(client, "litellm"), "invalid", 400)
    await refused(client.call("GET", "/backends/claude/providers"), "not_found", 404)


async def test_the_key_is_nowhere(suba: Harness, caplog: pytest.LogCaptureFixture) -> None:
    client = await ready(suba)
    caplog.set_level("DEBUG")
    said = [await add(client, "acme"), await client.call("GET", ROUTE), await client.call("GET", "/backends")]
    for body in ({"key": [KEY]}, {"key": {KEY: 1}}, {"key": "x", "answers": KEY}, {"key": "x", KEY: 1}, [KEY]):
        said.append(await refused(client.call("PUT", f"{ROUTE}/acme/key", body), "invalid", 400))
    said.append(await refused(add(client, "litellm"), "invalid", 400))
    suba.mode("opencode", "add-fails")
    said.append(await refused(add(client, "acme"), "unavailable", 501))
    assert KEY not in json.dumps(said) + caplog.text
    assert KEY not in (suba.fakes / "serves.jsonl").read_text()  # neither its arguments nor its environment
    await suba.stop()
    assert not [file for file in suba.paths.home.rglob("*") if file.is_file() and KEY.encode() in file.read_bytes()]


async def test_a_neutral_agent_works_with_it(suba: Harness) -> None:
    client = await ready(suba)
    await add(client, "acme")
    await client.call("POST", "/agents", {"name": "Plain", "backend": "opencode", "neutral": True, "instructions": "SAY ready"})
    await client.call("POST", "/conversations/new/messages", {"id": "opening", "agent": "plain", "opening": True})
    await suba.ends(conversation="new")
    call, serve = suba.calls()[-1], json.loads((suba.fakes / "serves.jsonl").read_text().splitlines()[0])
    assert call["connected"] == ["acme"] and KEY not in json.dumps(call)
    assert all(call["env"].get(name) == serve["env"].get(name) for name in ("HOME", "XDG_DATA_HOME", "OPENCODE_DB"))


async def test_no_agent_can_touch_them(suba: Harness) -> None:
    client = await ready(suba)
    stranger = Client(str(client.http.base_url).removesuffix("/v1/"))
    for method, path in (("GET", ROUTE), ("PUT", f"{ROUTE}/acme/key"), ("DELETE", "/backends/opencode/connections/x")):
        with pytest.raises(ApiError) as raised:
            await stranger.call(method, path, {"key": KEY} if method == "PUT" else None)
        assert raised.value.code == "unauthorized"
    await stranger.http.aclose()
    # Nor through what Suba gives to an agent, the one that runs the app included.
    assert not any("provider" in name or "connect" in name for kind in (Pilot, Tools) for name in dir(kind))


async def test_an_incognito_agent_cannot_search_in_them(suba: Harness) -> None:
    await suba.start("opencode")
    client = await suba.client()
    await client.call("POST", "/incognito", {"id": "hidden", "agent": "assistant"})
    await client.say("SAY hello", "hidden")
    call = await suba.until(lambda: next(iter(suba.calls()), None))
    with open(f"{call['cwd']}/.opencode/opencode.json") as file:
        rules = json.load(file)["permissions"]
    assert {"action": "grep", "resource": "*", "effect": "deny"} in rules
    assert {"action": "read", "resource": str(suba.home / ".local/share/opencode/auth.json"), "effect": "deny"} in rules
