"""The accounts and the API keys of opencode. It keeps them itself: suba passes them on, and never has a copy. This goes
through the local server that opencode runs for its own apps, as its commands only take a key from a terminal.

A provider with an address of its own is declared by suba, in the configuration that it gives to each opencode that it
starts: the files of the user stay as they are. Only its key is with the others."""

import asyncio
import json
import re
import secrets
import unicodedata
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from itertools import count
from typing import Any
from urllib.parse import quote, urlsplit

import httpx

from .backends import Backend
from .process import stop_group
from .service import Refused
from .store import Store

_LIMIT_S = 20.0  # for all that is asked at once, its start included: it takes less than a second
_ADDRESS = re.compile(rb'"url":\s*"(http://127\.0\.0\.1:\d+)"')
_FREE = "opencode"  # always there, for the models that need no account
_ADDED = "added_providers"  # the setting that has them
_PREFIX = "suba-"  # no provider of opencode, nor one that the user declared there, is called so
_LONGEST_LIST = 1024 * 1024  # bytes
_ROOM = 48 * 1024  # bytes for them all, twice that for opencode: beyond 128 KiB in a variable, Linux does not start it


class Providers:
    def __init__(self, backend: Backend, store: Store) -> None:
        self._backend = backend
        self._store = store
        self._lock = asyncio.Lock()  # two devices may change the same key
        backend.added_providers = self._added

    def _added(self) -> dict[str, Any]:
        found: dict[str, Any] = self._store.setting(_ADDED, {})
        return found

    async def view(self) -> dict[str, Any]:
        """What is connected, never with its key, and what a key can be given to."""
        async with self._lock, self._opened() as http:
            integrations = [one for one in await _get(http, "/api/integration")
                            if (one.get("metadata") or {}).get("source") != "mcp"]
            running = await _get(http, "/api/provider")
        added = self._added()
        keyed = {one["id"] for one in integrations if one["connections"]}
        integrations = [one for one in integrations if one["id"] not in added]
        connected = _connected(integrations)
        known = {one["provider"] for one in connected} | {_FREE} | added.keys()
        names = {one["id"]: one["name"] for one in integrations}
        connected += [_entry(one["id"], names.get(one["id"], one.get("name") or one["id"]), "server", active=True)
                      for one in running if one["id"] not in known]
        available = [{"id": one["id"], "name": one["name"], "fields": fields} for one in integrations
                     if (fields := _fields(one)) is not None]
        return {"connected": _by_name(connected), "available": _by_name(available),
                "added": _by_name([{"id": one, **what, "has_key": one in keyed} for one, what in added.items()])}

    async def set_key(self, provider: str, key: str, answers: dict[str, str], replaces: str) -> bool:
        """The new key serves at once. False when the one that it replaces is still there."""
        async with self._lock, self._opened() as http:
            connections = await _connections(http, provider)
            old = next((one for one in connections if replaces and one.get("id") == replaces), None)
            if old and old["method"] != "key":
                raise Refused("invalid", "replaces: this is an account, not a key")
            await _connect(http, provider, key, answers)
            # Last: a failure must not leave the provider without a key.
            return old is None or await _removed(http, replaces)

    async def disconnect(self, connection: str) -> None:
        async with self._lock, self._opened() as http:
            _check(await http.delete(_credential(connection)))

    # ── those with an address of their own ──

    async def add(self, name: str, url: str, models: list[str], key: str) -> str:
        async with self._lock:
            what = await _described(name, url, models, key)
            async with self._opened() as http:
                taken = {one["id"] for one in await _get(http, "/api/integration")} | self._added().keys()
            words = re.sub(r"[^a-z0-9]+", "-", unicodedata.normalize("NFKD", name.lower()).encode("ascii", "ignore")
                           .decode()).strip("-") or "provider"
            identifier = next(one for number in count(1) if (
                one := _PREFIX + words + (f"-{number}" if number > 1 else "")) not in taken)
            await self._declare(identifier, what, key, new=True)
            return identifier

    async def change(self, identifier: str, name: str, url: str, models: list[str], key: str) -> bool:
        """Without `key`, the one that it has stays. False when the former key is still there, beside the new one."""
        async with self._lock:
            if identifier not in self._added():
                raise Refused("not_found", "there is no such provider")
            return await self._declare(identifier, await _described(name, url, models, key), key)

    async def remove(self, identifier: str) -> None:
        """And its key, first: once the provider is gone, opencode would not say that it still has it."""
        async with self._lock:
            added = self._added()
            if identifier not in added:
                raise Refused("not_found", "there is no such provider")
            async with self._opened() as http:
                for one in await _connections(http, identifier):
                    _check(await http.delete(_credential(one["id"])))
            self._store.set_setting(_ADDED, {one: what for one, what in added.items() if one != identifier})

    async def _declare(self, identifier: str, what: dict[str, Any], key: str, new: bool = False) -> bool:
        """All of it or nothing. opencode only takes the key of a provider that it knows."""
        before = self._added()
        after = {**before, identifier: what}
        if len(json.dumps(after)) > _ROOM:
            raise Refused("too_large", "these are too many models")
        self._store.set_setting(_ADDED, after)
        try:
            async with self._opened() as http:
                # A new one has none, but for what a failure left of a former one, whose address was another.
                former = await _connections(http, identifier) if key or new else []
                if new:
                    for one in former:
                        _check(await http.delete(_credential(one["id"])))
                if not key:
                    return True
                await _connect(http, identifier, key, {})
                return new or all([await _removed(http, one["id"]) for one in former])
        except BaseException:
            self._store.set_setting(_ADDED, before)
            raise

    @asynccontextmanager
    async def _opened(self) -> AsyncIterator[httpx.AsyncClient]:
        """Once the lock is taken: what is asked may be in several parts."""
        if problem := await self._backend.version_problem():
            raise Refused("unavailable", problem)
        password = secrets.token_urlsafe(24)
        try:
            process = await self._backend.start("serve", "--stdio", "--port", "0", OPENCODE_PASSWORD=password)
            try:
                async with asyncio.timeout(_LIMIT_S), httpx.AsyncClient(
                        base_url=await _address(process), auth=("opencode", password), timeout=_LIMIT_S,
                        trust_env=False) as http:
                    while not await _get(http, "/api/plugin"):  # until then, it knows no provider
                        await asyncio.sleep(0.05)
                    yield http
            finally:
                if process.stdin is not None:
                    process.stdin.close()  # what ends it, even if suba is killed here
                await stop_group(process)
        except (TimeoutError, OSError, httpx.HTTPError, ValueError, LookupError) as error:
            # Without its words: an answer of opencode may repeat the key.
            raise Refused("unavailable", f"opencode did not answer ({type(error).__name__})") from None


async def _address(process: asyncio.subprocess.Process) -> str:
    assert process.stdout is not None
    while line := await process.stdout.readline():
        if found := _ADDRESS.search(line):
            return found[1].decode()
    raise OSError("it ended")


def _check(answer: httpx.Response) -> None:
    if answer.status_code == 404:
        raise Refused("not_found", "opencode does not know this provider")
    if answer.status_code == 400:
        raise Refused("invalid", "opencode refused this: something that the provider needs is missing or wrong")
    answer.raise_for_status()


async def _get(http: httpx.AsyncClient, path: str) -> Any:
    answer = await http.get(path)
    _check(answer)
    return answer.json()["data"]


async def _connections(http: httpx.AsyncClient, provider: str) -> list[dict[str, Any]]:
    found: list[dict[str, Any]] = (await _get(http, f"/api/integration/{quote(provider, safe='')}"))["connections"]
    return found


async def _connect(http: httpx.AsyncClient, provider: str, key: str, answers: dict[str, str]) -> None:
    _check(await http.post(f"/api/integration/{quote(provider, safe='')}/connect/key",
                           json={"key": key, "answer": answers or None}))


async def _removed(http: httpx.AsyncClient, connection: str) -> bool:
    try:
        return (await http.delete(_credential(connection))).is_success
    except httpx.HTTPError:
        return False


async def _described(name: str, url: str, models: list[str], key: str) -> dict[str, Any]:
    """What is kept of it. Raises Refused. Nothing with braces: opencode puts a file in the place of {file:…}."""
    if not 0 < len(name) <= 60 or not name.isprintable() or set(name) & set("{}"):
        raise Refused("invalid", "name: expected at most 60 characters, without braces")
    try:
        parts = urlsplit(url)
        wrong = parts.scheme not in ("http", "https") or not parts.hostname or parts.port == 0
    except ValueError:
        wrong = True
    if wrong or not re.fullmatch(r"[!-z|~]{1,500}", url) or parts.username is not None or parts.query or parts.fragment:
        raise Refused("invalid", "url: expected an address such as https://models.example/v1, without a password in it")
    url = url.rstrip("/")
    models = list(dict.fromkeys(models)) or await _listed(url, key)
    if not all(map(_is_model, models)):
        raise Refused("invalid", "models: expected names without spaces, `#` nor braces")
    return {"name": name, "url": url, "models": models}


def _is_model(name: object) -> bool:
    return isinstance(name, str) and name.isprintable() and re.fullmatch(r"[^\s#{}]{1,200}", name) is not None


async def _listed(url: str, key: str) -> list[str]:
    """Asked here and not by opencode, which only does it in its latest versions, and too late for `opencode run`. No
    redirection is followed: the key is for this address."""
    content = b""
    try:
        async with asyncio.timeout(_LIMIT_S), httpx.AsyncClient(trust_env=False, follow_redirects=False) as http:
            headers = {"Authorization": f"Bearer {key}"} if key else {}
            async with http.stream("GET", f"{url}/models", headers=headers) as answer:
                if answer.status_code == 200:
                    async for chunk in answer.aiter_bytes():
                        content += chunk
                        if len(content) > _LONGEST_LIST:
                            raise ValueError("too long")
        found = [one["id"] for one in json.loads(content)["data"]]
    except (TimeoutError, OSError, httpx.HTTPError, httpx.InvalidURL, ValueError, LookupError, TypeError):
        found = []
    if not (models := [one for one in dict.fromkeys(found) if _is_model(one)]):
        raise Refused("unreachable", "this address does not give the list of its models")
    return models


def _by_name(found: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return sorted(found, key=lambda one: str(one["name"]).casefold())


def _credential(connection: str) -> str:
    return f"/api/credential/{quote(connection, safe='')}"


def _entry(provider: str, name: str, kind: str, connection: str = "", label: str = "", *,
           active: bool) -> dict[str, Any]:
    return {"id": connection, "provider": provider, "name": name, "kind": kind, "label": label, "active": active}


def _connected(integrations: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The first connection of a provider is the one that serves. When it goes, the next one takes its place."""
    found, seen = [], set()
    for one in integrations:
        for position, connection in enumerate(one["connections"]):
            identifier = connection.get("id", "")
            if identifier in seen:  # an account that several providers share
                continue
            seen |= {identifier} - {""}
            kind = "server" if connection["type"] == "env" else "key" if connection["method"] == "key" else "account"
            found.append(_entry(one["id"], one["name"], kind, identifier,
                                connection.get("label") or connection.get("name", ""), active=position == 0))
    return found


def _fields(integration: dict[str, Any]) -> list[dict[str, str]] | None:
    """What its key has to come with, such as an address. None without a key, or when the app could not ask for it."""
    method = next((one for one in integration["methods"] if one["type"] == "key"), None)
    if method is None:
        return None
    form = method.get("form") or []
    if any(field["type"] != "string" or field.get("options") or field.get("when") for field in form):
        return None
    return [{"key": field["key"], "title": field.get("title") or field["key"],
             "placeholder": field.get("placeholder") or ""} for field in form if not field.get("hidden")]
