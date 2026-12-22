"""A server to try the app with: fake CLIs, an empty database, and a pairing code.

    uv run python -m tests.trial [port]

What to write to the fake agents: `SAY some text`, `HOLD name` (until the file name.released exists), or anything."""

import asyncio
import os
import signal
import sys
import tempfile
from pathlib import Path

import segno

from suba.config import load
from suba.pairing import link

from .conftest import Harness


async def main() -> None:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8766
    with tempfile.TemporaryDirectory(prefix="suba-", dir="/tmp") as directory:
        harness = Harness(Path(directory).resolve())
        os.environ |= {"FAKE_DIR": str(harness.fakes), "HOME": str(harness.home)}
        harness.configure(api={"port": port})
        await harness.start()
        text = link(load(harness.paths), harness.suba.auth.new_code())
        segno.make(text, error="l").terminal(compact=True)
        print(f"{text}\n\nhttp://127.0.0.1:{port}, with its files in {harness.paths.home}", flush=True)
        stop = asyncio.Event()
        for number in (signal.SIGTERM, signal.SIGINT):  # so that nothing is left in /tmp
            asyncio.get_running_loop().add_signal_handler(number, stop.set)
        await stop.wait()
        await harness.stop()


if __name__ == "__main__":
    asyncio.run(main())
