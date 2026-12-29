"""A server to try the app with: fake CLIs, an empty database, and a pairing code.

    uv run python -m tests.trial [port]

What to write to the fake agents: `SAY some text`, `HOLD name` (until the file name.released exists), or anything.
`POST /update` only pretends to update suba. It fails when the file suba.mode holds `update-fails`."""

import asyncio
import os
import signal
import sys
import tempfile
from pathlib import Path

import segno

from suba.config import load
from suba.pairing import link
from suba.updates import Updates

from .conftest import Harness

UPDATE_S = 3.0  # long enough to see the app wait


def pretend_to_update(fakes: Path) -> None:
    """The real update pulls the repository that this very server runs from."""
    async def update(updates: Updates) -> bool:
        await asyncio.sleep(UPDATE_S)
        mode = fakes / "suba.mode"
        failed = mode.exists() and mode.read_text().strip() == "update-fails"
        updates._results.append({"name": "suba", "before": "1a2b3c4d", "after": "1a2b3c4d" if failed else "5e6f7a8b",
                                 "problem": "failed" if failed else "",
                                 "detail": "fatal: Not possible to fast-forward, aborting." if failed else ""})
        updates._step = "waiting"
        await asyncio.sleep(UPDATE_S / 2)
        updates._step = "restarting"
        await asyncio.sleep(UPDATE_S / 2)
        return False  # nothing to start again

    Updates._update_suba = update  # type: ignore[method-assign]


async def main() -> None:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8766
    with tempfile.TemporaryDirectory(prefix="suba-", dir="/tmp") as directory:
        harness = Harness(Path(directory).resolve())
        os.environ |= {"FAKE_DIR": str(harness.fakes), "HOME": str(harness.home)}
        pretend_to_update(harness.fakes)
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
