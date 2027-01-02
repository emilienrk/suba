"""A trial server with an Apple of its own: what `push.py` sends goes to a simulator, by `simctl push`.

    cd server && PYTHONPATH=. uv run python ../apple/UITests/apple.py PORT SIMULATOR

It says where its folder is, for SUBA_TRIAL_FOLDER. There, `apple.jsonl` keeps all that Apple received, the Live Activities and the
widgets too: simctl has no way to give those to a simulator. While a file `apple.off` is there, nothing is shown."""

import asyncio
import json
import os
import signal
import sys
import tempfile
from pathlib import Path

import httpx
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import Encoding, NoEncryption, PrivateFormat
from tests.conftest import Harness

from suba import push

APP = "com.example.suba"


class Apple(httpx.AsyncBaseTransport):
    def __init__(self, folder: Path, simulator: str) -> None:
        self._folder = folder
        self._simulator = simulator
        self._environment = dict(os.environ)  # simctl needs the home of the user, not that of the trial

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        kind = request.headers["apns-push-type"]
        with (self._folder / "apple.jsonl").open("a") as file:
            file.write(json.dumps({"type": kind, "size": len(request.content), "payload": json.loads(request.content)},
                                  ensure_ascii=False) + "\n")
        if len(request.content) > 4096:
            return httpx.Response(413, json={"reason": "PayloadTooLarge"})
        if kind not in ("liveactivity", "widgets") and not (self._folder / "apple.off").exists():
            process = await asyncio.create_subprocess_exec("xcrun", "simctl", "push", self._simulator, APP, "-", env=self._environment,
                                                           stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.DEVNULL)
            await process.communicate(request.content)
        return httpx.Response(200)


async def main() -> None:
    port, simulator = int(sys.argv[1]), sys.argv[2]
    with tempfile.TemporaryDirectory(prefix="suba-", dir="/tmp") as directory:
        folder = Path(directory).resolve()
        harness, transport, original = Harness(folder), Apple(folder, simulator), push.Apple.__init__
        os.environ |= {"FAKE_DIR": str(harness.fakes), "HOME": str(harness.home)}
        key = harness.paths.home / "apns.p8"
        key.write_bytes(ec.generate_private_key(ec.SECP256R1()).private_bytes(Encoding.PEM, PrivateFormat.PKCS8, NoEncryption()))
        harness.configure(api={"port": port}, updates={"enabled": False},
                          push={"key": str(key), "key_id": "KEY", "team_id": "TEAM", "topic": APP})
        push.Apple.__init__ = lambda apple, config: original(apple, config, transport)  # type: ignore[method-assign]
        await harness.start()
        (folder / "apple.jsonl").touch()
        print(f"folder {folder}", flush=True)
        stop = asyncio.Event()
        for number in (signal.SIGTERM, signal.SIGINT):
            asyncio.get_running_loop().add_signal_handler(number, stop.set)
        await stop.wait()
        await harness.stop()


asyncio.run(main())
