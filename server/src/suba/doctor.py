"""Checks of the installation, for `suba doctor` and for the app."""

import asyncio
import base64
import json
import time
from contextlib import closing
from dataclasses import dataclass
from typing import Literal

import httpx
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from cryptography.hazmat.primitives.hashes import SHA256
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

from . import voice
from .backends import Backend
from .config import Config
from .db import connect_to_read
from .google_voice import COUNT, Google, this_month
from .ipc import request
from .paths import Paths
from .push import Apple
from .vault import Vault

_MARKS = {"ok": "✓", "warning": "⚠️", "problem": "✗"}


@dataclass(frozen=True)
class Check:
    level: Literal["ok", "warning", "problem"]
    text: str

    def __str__(self) -> str:
        return f"{_MARKS[self.level]} {self.text}"


async def report(config: Config, paths: Paths, backends: dict[str, Backend]) -> list[Check]:
    checks = [await _server(paths), _secrets(paths)]
    clis = await asyncio.gather(*map(_backend, backends.values()))
    if not any(check.level == "ok" for check in clis):
        checks.append(Check("problem", "no agent can work: install one, or sign it in from the app"))
    checks += clis
    names = Vault(paths).names
    checks += [Check("warning", f"{backend.label} never gets the secret {name}: it would work with it instead of its "
                                "subscription. For a script, give it another name")
               for backend in backends.values() if backend.find_binary() for name in names if name in backend.replacing]
    checks.append(Check("ok", "voice notes are written down here") if voice.can_transcribe() else
                  Check("warning", "voice notes that the iPhone does not write down stay audio: no `stt` extra"))
    google = Google(config.google_voice, Vault(paths))
    checks.append(Check("ok", "answers can be read aloud") if voice.can_speak() else
                  Check("warning", "nothing reads the answers aloud when Google does not: no `tts` extra"
                        if google.configured else "answers are not read aloud: no `tts` extra"))
    if google.configured:
        checks.append(await _google(google, config, paths))
    checks.append(await _apple(config))
    if checks[0].level == "ok":
        checks.append(await _address(config, paths))
    return checks


async def _server(paths: Paths) -> Check:
    try:
        await asyncio.to_thread(request, paths.socket, {"op": "ping"}, 5)
    except (OSError, ValueError):
        return Check("problem", "the server is not running")
    return Check("ok", "the server is running")


def _secrets(paths: Paths) -> Check:
    for path in paths.private:
        if path.exists() and path.stat().st_mode & 0o077:
            mode = "700" if path.is_dir() else "600"
            return Check("problem", f"{path} can be read by other users: chmod {mode} it")
    if paths.home.stat().st_mode & 0o077:
        return Check("problem", f"{paths.home} can be read by other users: chmod 700 it")
    return Check("ok", "the secrets and the conversations are private")


async def _backend(backend: Backend) -> Check:
    if backend.find_binary() is None:
        return Check("warning", f"{backend.label}: not installed, or disabled")
    if problem := await backend.version_problem() or await backend.login_problem():
        return Check("problem", f"{backend.label}: {problem}")
    return Check("ok", f"{backend.label} {await backend.version()}, signed in")


async def _google(google: Google, config: Config, paths: Paths) -> Check:
    if problem := await google.problem():
        return Check("problem", f"Google's voices: {problem}")
    used, limit = 0, config.google_voice.monthly_characters
    if paths.database.exists():
        with closing(connect_to_read(paths.database)) as database:
            row = database.execute("SELECT value FROM settings WHERE key = ?", (COUNT,)).fetchone()
        used = this_month(json.loads(row["value"]) if row else {})
    return Check("ok", f"Google accepts the key for its voices: {used:,} characters this month, of {limit:,}")


async def _apple(config: Config) -> Check:
    if config.push is None:
        return Check("warning", "no notifications: `push` is not set in config.yaml")
    try:
        apple = Apple(config.push)
    except (OSError, ValueError) as error:
        return Check("problem", f"notifications: {error}")
    try:
        problem = await apple.problem()
    finally:
        await apple.close()
    return Check("problem", f"notifications: {problem}") if problem else Check("ok", "Apple accepts the notifications")


async def _address(config: Config, paths: Paths) -> Check:
    """The whole way that the app takes: the public address, a pairing, then a stream whose first line comes at once."""
    if config.api.url is None:
        return Check("warning", "`api.url` is not set in config.yaml: the app cannot find this server")
    try:
        async with httpx.AsyncClient(base_url=f"{config.api.url.rstrip('/')}/v1", headers=config.api.headers,
                                     timeout=15) as http:
            answer = await http.get("/bootstrap")
            if answer.status_code != 401 or "unauthorized" not in answer.text:
                return Check("problem", f"{config.api.url} answers {answer.status_code}, and not from suba")
            async with asyncio.timeout(15):
                took = await _first_line(http, paths)
    except TimeoutError:
        return Check("problem", f"{config.api.url}: the stream is held on its way: see `flush_interval` in the README")
    except (httpx.HTTPError, OSError, KeyError, ValueError) as error:
        return Check("problem", f"{config.api.url}: {type(error).__name__} {error}")
    return Check("ok", f"{config.api.url} works, and its stream starts in {took:.1f} s")


async def _first_line(http: httpx.AsyncClient, paths: Paths) -> float:
    """With a device of its own, removed at the end."""
    key = ec.generate_private_key(ec.SECP256R1())

    def sign(text: str) -> str:
        first, second = decode_dss_signature(key.sign(text.encode(), ec.ECDSA(SHA256())))
        return base64.b64encode(first.to_bytes(32, "big") + second.to_bytes(32, "big")).decode()

    code = str((await asyncio.to_thread(request, paths.socket, {"op": "pair"}, 5))["code"])
    public = base64.b64encode(key.public_key().public_bytes(Encoding.X962, PublicFormat.UncompressedPoint)).decode()
    device = (await http.post("/pair", json={"code": code, "name": "suba doctor", "key": public,
                                             "signature": sign(code)})).json()["device"]
    at = int(time.time() * 1000)
    answer = await http.post("/token", json={"device": device, "at": at, "signature": sign(f"token\n{device}\n{at}")})
    http.headers["Authorization"] = f"Bearer {answer.json()['token']}"
    try:
        started = time.monotonic()
        async with http.stream("GET", "/stream", params={"epoch": "doctor", "after": 0}) as stream:
            async for _ in stream.aiter_lines():
                return time.monotonic() - started
        raise ValueError("the stream is empty")
    finally:
        await http.delete(f"/devices/{device}")


