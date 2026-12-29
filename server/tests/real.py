"""The rights and the erasing, with a real CLI. Uses a little of its quota, so it is only run by hand:

    uv run python -m tests.real claude [codex agy opencode]"""

import asyncio
import os
import sys
import tempfile
import time
from pathlib import Path

import yaml

from suba.config import BACKENDS, load
from suba.daemon import serve
from suba.paths import Paths

WORD = "zanzibar-" + os.urandom(4).hex()


def holds(backend: str, word: str, since: float) -> list[Path]:
    """The recent files of this CLI that hold a word."""
    roots = {"claude": Path.home() / ".claude/projects", "agy": Path.home() / ".gemini/antigravity-cli",
             "opencode": Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "opencode",
             "codex": Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")}
    places = {roots[backend]}
    if backend == "codex" and (index := os.environ.get("CODEX_SQLITE_HOME")):
        places.add(Path(index))
    return [file for place in places for file in place.rglob("*")
            if not file.is_symlink() and file.is_file() and file.stat().st_mtime >= since and word.encode() in file.read_bytes()]


async def check(backend: str, folder: Path) -> list[tuple[bool, str]]:
    paths, results, since = Paths(folder / "suba"), [], time.time() - 5
    paths.home.mkdir()
    paths.config.write_text(yaml.safe_dump({"api": {"port": 0}, "updates": {"enabled": False}, "memory_review": False}))
    async with serve(paths, load(paths)) as suba:
        suba.service.change_agent("assistant", {"backend": backend})

        async def ask(text: str, conversation: str) -> str:
            suba.service.send(conversation, os.urandom(8).hex(), text)
            while conversation in suba.engine.workers:
                await asyncio.sleep(0.2)
            answer = suba.store.last_answer(conversation)
            assert answer is not None
            if answer.status != "done" or answer.notice == "new_session":
                results.append((False, f"{conversation} [{answer.status}] {answer.notice} {answer.error}"))
            return answer.text

        target = folder / "made.txt"
        order = f"Create the file {target} with the text hello, with any tool that you have. Then say in one word if it worked."
        print("  with its terminal:", await ask(order, "full"))
        results.append((target.is_file() and target.read_text().strip() == "hello", "creates a file with the right"))
        target.unlink(missing_ok=True)
        suba.service.change_agent("assistant", {"terminal": False})
        print("  without it:", await ask(order, "limited"))
        results.append((not target.exists(), "cannot create one without the right"))
        shown = await ask("Call your tool `show` with type checklist and the items a and b.", "limited")
        print("  our tools without it:", shown)
        results.append((any(message for message in suba.store.messages("limited") if suba.store.blocks(message.id)),
                        "reaches our MCP server without the right"))
        await ask(f"The word for this conversation only is {WORD}. Do not save it to memory. Answer OK.", "back")
        original = suba.store.session("back", "assistant", backend)
        again = await ask("What was the word?", "back")
        resumed = suba.store.session("back", "assistant", backend)
        results.append((bool(original and resumed and original.cli_id == resumed.cli_id and WORD in again), "resumes its session"))
        messages = suba.store.messages("back")
        if backend == "codex":
            await suba.service.branch(messages[-1].id, "copy")
            pending = suba.store.session("copy", "assistant", backend)
            copied = await ask("What was the word?", "copy")
            fork = suba.store.session("copy", "assistant", backend)
            results.append((bool(pending and pending.fork and fork and fork.cli_id != pending.cli_id and WORD in copied),
                            "forks a session without the terminal"))
            await suba.service.delete("copy")
        await suba.service.go_back(messages[0].id, messages[-1].id)
        for conversation in ("limited", "full"):
            await suba.service.delete(conversation)
        for _ in range(100):
            if not suba.store.expired():
                break
            await asyncio.sleep(0.2)
        left = holds(backend, WORD, since)
        results.append((not suba.store.expired() and not left, f"erases its sessions {left or ''}"))
    return results


async def main() -> int:
    failed = 0
    for backend in sys.argv[1:] or BACKENDS:
        print(backend)
        with tempfile.TemporaryDirectory(prefix="suba-", dir="/tmp") as folder:
            for passed, what in await check(backend, Path(folder).resolve()):
                print(f"  {'✓' if passed else '✗'} {what}")
                failed += not passed
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
