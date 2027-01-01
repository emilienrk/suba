"""The accounts and the API keys of opencode. It keeps them itself: suba passes them on, and never has a copy. This goes
through the local server that opencode runs for its own apps, as its commands only take a key from a terminal."""

import asyncio
import re
import secrets
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Any
from urllib.parse import quote

import httpx

from .backends import Backend
from .process import stop_group
from .service import Refused

_LIMIT_S = 20.0  # for all that is asked at once, its start included: it takes less than a second
_ADDRESS = re.compile(rb'"url":\s*"(http://127\.0\.0\.1:\d+)"')
_FREE = "opencode"  # always there, for the models that need no account


class Providers:
    def __init__(self, backend: Backend) -> None:
        self._backend = backend
        self._lock = asyncio.Lock()  # two devices may change the same key

    async def view(self) -> dict[str, Any]:
        """What is connected, never with its key, and what a key can be given to."""
        async with self._opened() as http:
            integrations = [one for one in await _get(http, "/api/integration")
                            if (one.get("metadata") or {}).get("source") != "mcp"]
            running = await _get(http, "/api/provider")
        connected = _connected(integrations)
        known = {one["provider"] for one in connected} | {_FREE}
        names = {one["id"]: one["name"] for one in integrations}
        connected += [_entry(one["id"], names.get(one["id"], one.get("name") or one["id"]), "server", active=True)
                      for one in running if one["id"] not in known]
        available = [{"id": one["id"], "name": one["name"], "fields": fields} for one in integrations
                     if (fields := _fields(one)) is not None]
        return {"connected": sorted(connected, key=lambda one: str(one["name"]).casefold()),
                "available": sorted(available, key=lambda one: str(one["name"]).casefold())}

    async def set_key(self, provider: str, key: str, answers: dict[str, str], replaces: str) -> bool:
        """The new key serves at once. False when the one that it replaces is still there."""
        path = f"/api/integration/{quote(provider, safe='')}"
        async with self._opened() as http:
            connections = (await _get(http, path))["connections"]
            old = next((one for one in connections if replaces and one.get("id") == replaces), None)
            if old and old["method"] != "key":
                raise Refused("invalid", "replaces: this is an account, not a key")
            _check(await http.post(f"{path}/connect/key", json={"key": key, "answer": answers or None}))
            if old is None:
                return True
            # Last: a failure must not leave the provider without a key.
            try:
                return (await http.delete(_credential(replaces))).is_success
            except httpx.HTTPError:
                return False

    async def disconnect(self, connection: str) -> None:
        async with self._opened() as http:
            _check(await http.delete(_credential(connection)))

    @asynccontextmanager
    async def _opened(self) -> AsyncIterator[httpx.AsyncClient]:
        async with self._lock:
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
