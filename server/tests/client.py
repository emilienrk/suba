"""A small client of the API, in place of the iPhone: for the tests, and to try a server from a terminal.

    uv run python -m tests.client 'suba://pair#…'    pairs, then shows what happens; each line typed is a message
    uv run python -m tests.client                    the same, with the last server paired"""

import asyncio
import base64
import json
import os
import sys
import time
import uuid
from collections.abc import AsyncIterator
from pathlib import Path
from typing import Any

import httpx
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from cryptography.hazmat.primitives.hashes import SHA256
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

SAVED = Path(os.environ.get("SUBA_CLIENT", "~/.suba-client.json")).expanduser()


class ApiError(Exception):
    def __init__(self, status: int, error: dict[str, Any]) -> None:
        super().__init__(f"{status} {error}")
        self.status, self.code, self.error = status, error.get("code"), error


class Client:
    def __init__(self, url: str, headers: dict[str, str] | None = None) -> None:
        self.http = httpx.AsyncClient(base_url=f"{url}/v1", headers=headers, timeout=20, trust_env=False)
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.device = ""

    def sign(self, text: str) -> str:
        first, second = decode_dss_signature(self.key.sign(text.encode(), ec.ECDSA(SHA256())))
        return base64.b64encode(first.to_bytes(32, "big") + second.to_bytes(32, "big")).decode()

    async def call(self, method: str, path: str, body: Any = None, **options: Any) -> Any:
        response = await self.http.request(method, path, json=body, **options)
        if response.is_error:
            raise ApiError(response.status_code, response.json()["error"])
        return response.json()

    async def pair(self, code: str, name: str = "Test iPhone") -> None:
        key = self.key.public_key().public_bytes(Encoding.X962, PublicFormat.UncompressedPoint)
        self.device = (await self.call("POST", "/pair", {
            "code": code, "name": name, "key": base64.b64encode(key).decode(), "signature": self.sign(code)}))["device"]
        await self.sign_in()

    async def sign_in(self, at: int | None = None) -> None:
        at = at or int(time.time() * 1000)
        token = (await self.call("POST", "/token", {
            "device": self.device, "at": at, "signature": self.sign(f"token\n{self.device}\n{at}")}))["token"]
        self.http.headers["Authorization"] = f"Bearer {token}"

    async def say(self, text: str, conversation: str, **more: Any) -> dict[str, Any]:
        body = {"id": str(uuid.uuid4()), "text": text, **more}
        message: dict[str, Any] = await self.call("POST", f"/conversations/{conversation}/messages", body)
        return message

    async def events(self, epoch: str, after: int) -> AsyncIterator[tuple[str, dict[str, Any], int | None]]:
        """(name, data, id). A comment, such as a ping, comes with the name ""."""
        async with self.http.stream("GET", "/stream", params={"epoch": epoch, "after": after}, timeout=None) as response:
            if response.is_error:
                raise ApiError(response.status_code, json.loads(await response.aread())["error"])
            lines: dict[str, str] = {}
            async for line in response.aiter_lines():
                if line:
                    name, _, value = line.partition(": ")
                    lines[name] = value
                elif lines:
                    number = int(lines["id"]) if "id" in lines else None
                    yield lines.get("event", ""), json.loads(lines.get("data", "{}")), number
                    lines = {}


async def _main() -> None:
    from cryptography.hazmat.primitives.serialization import NoEncryption, PrivateFormat, load_pem_private_key

    if len(sys.argv) > 1:
        text = sys.argv[1].partition("#")[2]
        link = json.loads(base64.urlsafe_b64decode(text + "=" * (-len(text) % 4)))
        client = Client(link["url"], link["headers"])
        await client.pair(link["code"], "Terminal")
        key = client.key.private_bytes(Encoding.PEM, PrivateFormat.PKCS8, NoEncryption()).decode()
        SAVED.touch(mode=0o600)
        SAVED.write_text(json.dumps({"url": link["url"], "headers": link["headers"], "device": client.device, "key": key}))
    else:
        saved = json.loads(SAVED.read_text())
        client = Client(saved["url"], saved["headers"])
        client.key = load_pem_private_key(saved["key"].encode(), None)  # type: ignore[assignment]
        client.device = saved["device"]
        await client.sign_in()
    conversation = str(uuid.uuid4())
    asyncio.get_running_loop().add_reader(sys.stdin, lambda: tasks.append(
        asyncio.ensure_future(client.say(sys.stdin.readline(), conversation))))
    tasks: list[asyncio.Future[Any]] = []
    start = await client.call("GET", "/bootstrap")
    epoch, after = start["epoch"], start["rev"]
    print(f"{len(start['conversations'])} conversations, revision {after}")
    while True:
        try:
            async for name, data, number in client.events(epoch, after):
                after = number or after
                print(f"{time.strftime('%H:%M:%S')} {name or 'ping'} {number or ''} {json.dumps(data, ensure_ascii=False)[:300]}")
            print("the server closed the stream")
        except httpx.HTTPError as error:
            print(f"cut: {error!r}")
        await asyncio.sleep(1)


if __name__ == "__main__":
    asyncio.run(_main())
