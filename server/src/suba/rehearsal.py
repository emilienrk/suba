"""Starts this version on a copy of the data, for the one that it would replace: see Updates._rehearse.

    python -m suba.rehearsal <home of the server that runs> <empty folder for the copy>

What calls it is always an older suba: its name, its arguments and its exit code must never change. It writes only in
the folder that it is given, and leaves it to its caller, who still can delete it after having to kill this."""

import asyncio
import os
import shutil
import sqlite3
import sys
import traceback
from contextlib import closing
from dataclasses import replace
from pathlib import Path

import httpx

from . import db, ipc
from .config import load
from .daemon import serve
from .paths import Paths

_SPARE = 64 * 1024 * 1024  # bytes that are left to the server that runs


async def rehearse(real: Paths, copy: Paths) -> None:
    """Raises whatever stops this version from starting."""
    for path in (real.config, real.mcp, real.env, real.vault, real.vault_key):
        if path.exists():
            shutil.copyfile(path, copy.home / path.name)
    if real.database.exists():
        _copy_database(real.database, copy.database)
        db.connect(copy.database, keep_copy=False).close()
    config = load(copy)
    config = replace(config, api=replace(config.api, host="127.0.0.1", port=0))
    async with serve(copy, config, rehearsal=True) as suba:
        suba.service.bootstrap()
        if (await asyncio.to_thread(ipc.request, copy.socket, {"op": "ping"}, 10)).get("text") != "pong":
            raise RuntimeError("the local socket does not answer")
        async with httpx.AsyncClient(trust_env=False, timeout=10) as http:
            answer = await http.get(f"http://127.0.0.1:{suba.port}/v1/status")
        if answer.status_code != 401:  # it has no key
            raise RuntimeError(f"the API answers {answer.status_code}")


def _copy_database(source: Path, target: Path) -> None:
    with closing(db.connect_to_read(source)) as database:
        version, pages, page = (int(database.execute(f"PRAGMA {name}").fetchone()[0])
                                for name in ("user_version", "page_count", "page_size"))
        # A migration may write everything again in its journal. The real one needs as much, once this copy is gone.
        needed = pages * page * (2 if version < len(db.MIGRATIONS) else 1) + _SPARE
        if (free := shutil.disk_usage(target.parent).free) < needed:
            raise OSError(f"not enough room to try it: {needed // 1_000_000} MB are needed, "
                          f"{free // 1_000_000} are free")
        with closing(sqlite3.connect(target)) as copy:
            database.backup(copy)


def main() -> None:
    os.umask(0o077)  # it all holds conversations and secrets
    try:
        asyncio.run(rehearse(Paths(Path(sys.argv[1])), Paths(Path(sys.argv[2]))))
    except Exception as error:
        traceback.print_exc()
        sys.exit(f"{type(error).__name__}: {error}")


if __name__ == "__main__":
    main()
