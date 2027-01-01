"""The API keys and the accounts of opencode, which keeps them itself."""

import asyncio
import json
import os
import sqlite3
import threading
from collections.abc import Iterator
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

import pytest

from suba import providers
from suba.agents import opencode_rules
from suba.backends import create
from suba.config import load
from suba.pilot import Pilot
from suba.run import Access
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
    for method, path in (("GET", ROUTE), ("PUT", f"{ROUTE}/acme/key"), ("DELETE", "/backends/opencode/connections/x"),
                         ("POST", ROUTE), ("PUT", f"{ROUTE}/suba-home"), ("DELETE", f"{ROUTE}/suba-home")):
        with pytest.raises(ApiError) as raised:
            await stranger.call(method, path, {"key": KEY} if method in ("PUT", "POST") else None)
        assert raised.value.code == "unauthorized"
    await stranger.http.aclose()
    # Nor through what Suba gives to an agent, the one that runs the app included.
    assert not any("provider" in name or "connect" in name for kind in (Pilot, Tools) for name in dir(kind))


async def test_an_incognito_agent_does_not_open_them(suba: Harness) -> None:
    await suba.start("opencode")
    client = await suba.client()
    await client.call("POST", "/incognito", {"id": "hidden", "agent": "assistant"})
    await client.say("SAY hello", "hidden")
    call = await suba.until(lambda: next(iter(suba.calls()), None))
    with open(f"{call['cwd']}/.opencode/opencode.json") as file:
        rules = json.load(file)["permissions"]
    assert {"action": "read", "resource": str(suba.home / ".local/share/opencode/auth.json"), "effect": "deny"} in rules


# ── those with an address of their own ──


class Models:
    """A server of models, that only lists them. It remembers the keys that it was shown."""

    def __init__(self) -> None:
        self.ids: list[Any] = ["llama3:8b", "meta/llama-4"]
        self.key = ""
        self.sends_to = ""
        self.keys: list[str | None] = []
        models = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *arguments: object) -> None:
                pass

            def do_GET(self) -> None:
                given = self.headers.get("authorization")
                models.keys.append(given)
                good = self.path == "/v1/models" and given == (f"Bearer {models.key}" if models.key else None)
                body = json.dumps({"data": [{"id": one} for one in models.ids]}).encode() if good else b"{}"
                self.send_response(302 if models.sends_to else 200 if good else 401)
                if models.sends_to:
                    self.send_header("location", models.sends_to)
                self.send_header("content-length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}/v1"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()


@pytest.fixture
def models() -> Iterator[Models]:
    server = Models()
    yield server
    server.server.shutdown()
    server.server.server_close()


async def added(client: Client) -> list[dict[str, Any]]:
    found: list[dict[str, Any]] = (await client.call("GET", ROUTE))["added"]
    return found


async def test_a_provider_without_a_key(suba: Harness, models: Models) -> None:
    client = await ready(suba)
    made = await client.call("POST", ROUTE, {"name": " Chez moi ", "url": f" {models.url}/ "})
    found = await client.call("GET", ROUTE)
    first = made["id"]
    assert first.startswith("suba-chez-moi-") and found["added"] == [
        {"id": first, "name": "Chez moi", "url": models.url, "models": models.ids, "has_key": False}]
    assert [one["provider"] for one in found["connected"]] == ["local"] and "Chez moi" not in str(found["available"])
    engine = next(one for one in (await client.call("GET", "/backends"))["backends"] if one["name"] == "opencode")
    assert f"{first}/meta/llama-4" in [one["id"] for one in engine["models"]]
    # The same one under another name and address: what the agents chose still works. Another one never takes its place.
    await client.call("PUT", f"{ROUTE}/{first}", {"name": "Bureau", "url": "http://127.0.0.1:9/v1", "models": ["one"]})
    assert [(one["id"], one["name"], one["models"]) for one in await added(client)] == [(first, "Bureau", ["one"])]
    await client.call("DELETE", f"{ROUTE}/{first}")
    second = (await client.call("POST", ROUTE, {"name": "Chez Moi", "url": models.url}))["id"]
    assert second.startswith("suba-chez-moi-") and second != first and not still_running(suba)


async def test_a_provider_with_its_key(suba: Harness, models: Models) -> None:
    client = await ready(suba)
    models.key = KEY
    body = {"name": "Home", "url": models.url}
    await refused(client.call("POST", ROUTE, {**body, "key": "sk-wrong"}), "unreachable", 502)
    assert await added(client) == []
    home = f"{ROUTE}/{(await client.call('POST', ROUTE, {**body, 'key': f' {KEY}'}))['id']}"
    assert keys(suba) == [KEY] and (await added(client))[0]["has_key"]
    assert KEY not in json.dumps(suba.store.setting("added_providers"))
    # The key stays when it is not written again, and then the list cannot be read without it.
    await client.call("PUT", home, {**body, "models": ["one"]})
    await refused(client.call("PUT", home, body), "unreachable", 502)
    assert keys(suba) == [KEY] and (await added(client))[0]["models"] == ["one"]
    # It is for this address only, even when another key comes with the new one.
    for more in ({}, {"key": "sk-other"}):
        await refused(client.call("PUT", home, {**body, "url": "http://127.0.0.1:9/v1", "models": ["one"], **more}), "conflict", 409)
    assert keys(suba) == [KEY] and (await added(client))[0]["url"] == models.url
    models.key = "sk-other"
    assert await client.call("PUT", home, {**body, "key": "sk-other"}) == {"replaced": True}
    assert keys(suba) == ["sk-other"] and (await added(client))[0]["models"] == models.ids
    await client.call("DELETE", home)
    assert keys(suba) == [] and await added(client) == []


async def test_all_of_a_provider_or_nothing(suba: Harness, models: Models) -> None:
    client = await ready(suba)
    body = {"name": "Home", "url": models.url, "models": ["one"]}
    await client.call("GET", ROUTE)
    for mode in ("add-fails", "silent", "old"):
        suba.mode("opencode", mode)
        with pytest.MonkeyPatch.context() as patch:
            patch.setattr(providers, "_LIMIT_S", 1.0)
            await refused(client.call("POST", ROUTE, {**body, "key": KEY}), "unavailable", 501)
        assert suba.store.setting("added_providers", {}) == {}
    suba.mode("opencode", "ok")
    home = f"{ROUTE}/{(await client.call('POST', ROUTE, {**body, 'key': KEY}))['id']}"
    suba.mode("opencode", "add-fails")
    await refused(client.call("PUT", home, {**body, "name": "New", "key": "sk-other"}), "unavailable", 501)
    suba.mode("opencode", "delete-fails")
    await refused(client.call("DELETE", home), "unavailable", 501)
    assert [(one["name"], one["has_key"]) for one in await added(client)] == [("Home", True)] and keys(suba) == [KEY]
    assert await client.call("PUT", home, {**body, "key": "sk-other"}) == {"replaced": False}


async def test_the_list_of_its_models(suba: Harness, models: Models) -> None:
    client = await ready(suba)
    other = Models()
    try:
        models.sends_to = f"{other.url}/models"
        body = {"name": "Home", "url": models.url}
        await refused(client.call("POST", ROUTE, {**body, "key": KEY}), "unreachable", 502)
        assert other.keys == [] and models.keys == [f"Bearer {KEY}"]  # nobody else was shown the key
    finally:
        other.server.shutdown()
        other.server.server_close()
    models.sends_to = ""
    for odd in ([], [1, None], ["{file:~/.suba/vault.key}", "{env:HOME}", "a b", "a#high"]):
        models.ids = odd
        await refused(client.call("POST", ROUTE, body), "unreachable", 502)
    models.ids, models.sends_to = [f"Bearer-{KEY}"], ""  # a service that repeats it
    await refused(client.call("POST", ROUTE, {**body, "key": KEY}), "unreachable", 502)
    models.ids = ["x" * 190 + str(number) for number in range(500)]
    await refused(client.call("POST", ROUTE, body), "too_large", 413)
    await client.call("POST", ROUTE, {**body, "models": ["by-hand", "by-hand"]})
    assert (await added(client))[0]["models"] == ["by-hand"]


async def test_a_provider_that_is_refused(suba: Harness) -> None:
    client = await ready(suba)
    good = {"name": "Home", "url": "https://models.example/v1", "models": ["one"]}
    for wrong in ({"url": "ftp://models.example"}, {"url": "models.example/v1"}, {"url": "https://me:secret@models.example"},
                  {"url": "https://models.example/v1?key=x"}, {"url": "https://{env:HOME}/v1"}, {"url": "https://a:b/v1"},
                  {"url": "https://"}, {"name": " "}, {"name": "{file:/etc/hosts}"}, {"models": ["{file:/etc/hosts}"]},
                  {"models": ["a b"]}, {"key": "two\nlines"}, {"models": KEY}, {"key": [KEY]}):
        error = await refused(client.call("POST", ROUTE, {**good, **wrong}), "invalid", 400)
        assert KEY not in str(error)
    await refused(client.call("PUT", f"{ROUTE}/acme", good), "not_found", 404)
    await refused(client.call("DELETE", f"{ROUTE}/acme"), "not_found", 404)
    await refused(client.call("POST", "/backends/claude/providers", good), "not_found", 404)
    assert not (suba.fakes / "serves.jsonl").exists()


def test_what_opencode_is_told(suba: Harness) -> None:
    """The rules of an agent and the providers of the user go through the same variable."""
    backend = create(load(suba.paths), suba.paths)["opencode"]
    name, file = "OPENCODE_CONFIG_CONTENT", str(Path("/files/a.txt"))
    limited, home = Access(terminal=False, readable=(file,)), {"name": "Home", "url": "http://home/v1", "models": ["a"]}
    rules = [*opencode_rules(limited), {"action": "external_directory", "resource": "/files/*", "effect": "allow"}, {"action": "read", "resource": file, "effect": "allow"}]
    declared = {"suba-home": {"name": "Home", "package": "@opencode/ai/providers/openai-compatible",
                              "settings": {"baseURL": "http://home/v1"}, "models": {"a": {}}}}
    given = '{"model": "x/y", "providers": {"mine": {}}}'
    assert name not in backend.environment({})
    assert backend.environment({name: given})[name] == given
    assert json.loads(backend.environment({name: given}, limited)[name]) == {"permissions": rules}
    backend.added_providers = lambda: {"suba-home": home}
    for access in (Access(), Access(terminal=False), Access(read_only=True, readable=(file,))):
        assert json.loads(backend.environment({}, access)[name]) == {"providers": declared}
    assert json.loads(backend.environment({name: given}, limited)[name]) == {"permissions": rules, "providers": declared}
    assert json.loads(backend.environment({name: given})[name]) == {"model": "x/y", "providers": {"mine": {}, **declared}}
    assert backend.environment({name: "{} // mine"})[name] == "{} // mine"


async def test_every_agent_has_it(suba: Harness, models: Models) -> None:
    await suba.start("opencode")
    client = await suba.client()
    home = (await client.call("POST", ROUTE, {"name": "Home", "url": models.url, "key": ""}))["id"]
    await client.call("POST", "/agents", {"name": "Plain", "backend": "opencode", "neutral": True, "instructions": "SAY ready"})
    await client.call("POST", "/conversations/new/messages", {"id": "opening", "agent": "plain", "opening": True})
    await suba.ends(conversation="new")
    await client.call("POST", "/incognito", {"id": "hidden", "agent": "assistant"})
    await client.say("SAY hello", "hidden")
    await suba.until(lambda: len(suba.calls()) == 2)
    for call in suba.calls():
        assert list(json.loads(call["env"]["OPENCODE_CONFIG_CONTENT"])["providers"]) == [home]


# ── where each model comes from ──


async def listed(client: Client) -> dict[str, dict[str, str]]:
    engine = next(one for one in (await client.call("GET", "/backends"))["backends"] if one["name"] == "opencode")
    return {one.pop("id"): one for one in engine["models"]}


async def test_how_each_model_is_paid(suba: Harness) -> None:
    suba.mode("opencode", "catalog")
    client = await ready(suba)
    found = await listed(client)
    assert found["opencode/big-pickle"] == {"label": "opencode/big-pickle", "name": "Big Pickle", "provider": "OpenCode", "payment": "free"}
    assert {one["payment"] for one in found.values()} == {"free"}
    for provider in ("opencode", "opencode-go", "deepseek", "zai-coding-plan"):
        await add(client, provider)
    for provider in ("openai", "github-copilot"):
        with closing(sqlite3.connect(suba.home / ".local/share/opencode/opencode.db")) as database, database:
            database.execute("INSERT INTO credential (id, provider, label, method, active) VALUES (?, ?, 'me', 'oauth', 1)", (provider, provider))
    home = (await client.call("POST", ROUTE, {"name": "Maison", "url": "http://127.0.0.1:9/v1", "models": ["llama3:8b"]}))["id"]
    found = await listed(client)
    assert {name: one.get("payment") for name, one in found.items()} == {
        "opencode/big-pickle": "free", "opencode/deepseek-v4.1-flash-free": "free", "opencode/hy4-flash-free": "free",
        "opencode/nemotron-3.5-super-vl-free": "free",
        "opencode/deepseek-v4.1-flash": "key", "opencode/claude-sonnet-5-6": "key",
        "opencode-go/glm-5.4": "subscription", "opencode-go/iceman-contributor-free": "subscription",
        "deepseek/deepseek-flash": "key", "deepseek/deepseek-v4-pro": "key",
        "zai-coding-plan/glm-5.4": "key",  # its tokens have no price, but its plan does
        "openai/gpt-6.3-astra": "subscription", "github-copilot/claude-sonnet-5-6": "account", f"{home}/llama3:8b": None}
    assert found[f"{home}/llama3:8b"] == {"label": f"{home}/llama3:8b", "provider": "Maison"}
    assert list(found) == sorted(found, key=lambda one: one.split("/", 1)) and not still_running(suba)


async def test_an_older_opencode_still_gives_its_models(suba: Harness) -> None:
    suba.mode("opencode", "no-details")
    assert await listed(await ready(suba)) == {"test/one": {"label": "test/one"}, "test/two": {"label": "test/two"}}
