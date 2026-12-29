"""What the agents ask of the server through the real MCP server, and the files generated for them."""

import asyncio
import json
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest

from suba.config import BACKENDS
from suba.ipc import request

from .conftest import Harness

AGENTS = pytest.mark.parametrize("agent", BACKENDS)


def test_mcp_server_protocol(tmp_path: object) -> None:
    requests = [{"id": 1, "method": "ping"}, {"id": 2, "method": "server/discover"}, {"method": "notifications/cancelled"},
                {"id": 3, "method": "tools/list"}]
    output = subprocess.run([sys.executable, "-I", "-m", "suba.mcp_server", "assistant", str(tmp_path), "send,history"], text=True,
                            input="not json\n" + "".join(json.dumps(request) + "\n" for request in requests),
                            capture_output=True, check=True).stdout
    parse_error, ping, unknown, tools = map(json.loads, output.splitlines())
    assert parse_error["error"]["code"] == -32700 and ping["result"] == {} and unknown["error"]["code"] == -32601
    assert [tool["name"] for tool in tools["result"]["tools"]] == ["send", "history"]


def test_the_mcp_server_ends_well(tmp_path: Path) -> None:
    """The CLI closes its input as soon as it has an answer, while the thread that wrote it is still ending."""
    def call(_: int) -> int:
        with subprocess.Popen([sys.executable, "-I", "-m", "suba.mcp_server", "assistant", str(tmp_path), "history"],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
            assert process.stdin is not None and process.stdout is not None
            process.stdin.write(b'{"id": 1, "method": "tools/call", "params": {"name": "history"}}\n')
            process.stdin.flush()
            assert "cannot be reached" in json.loads(process.stdout.readline())["result"]["content"][0]["text"]
            process.stdin.close()
            return process.wait(10)

    with ThreadPoolExecutor(4) as pool:
        assert set(pool.map(call, range(24))) == {0}


@AGENTS
async def test_history(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    await suba.exchange("SAY Your cat is called Pixel\\nTITLE: The cat", conversation="cats")
    await suba.exchange("the code is 1234", conversation="secret")
    suba.store._db.execute("UPDATE conversations SET locked = 1 WHERE id = 'secret'")

    async def history(**arguments: str) -> str:
        return await suba.exchange(f"TOOL history {json.dumps(arguments)}", conversation="main")

    assert "conversation cats (The cat): Your cat is called Pixel" in await history(query="pix")
    assert await history(query="1234 code") == "Nothing found."
    assert await history(conversation="cats") == (
        f"# The cat\n\nUser: SAY Your cat is called Pixel\\nTITLE: The cat\n\n{agent}: Your cat is called Pixel")
    for hidden in ("secret", "nope"):
        assert await history(conversation=hidden) == f"there is no conversation '{hidden}'"
    assert await history() == "give a query, or a conversation"


async def test_a_call_that_does_not_say_its_turn(suba: Harness) -> None:
    """The defect of subpilot: it went to whichever turn was at work."""
    await suba.start()

    async def call(turn: str = "", agent: str = "assistant") -> str:
        result = await asyncio.to_thread(request, suba.paths.socket, {
            "op": "history", "agent": agent, "turn": turn, "arguments": {"query": "nothing"}}, 5)
        return str(result.get("error") or result["text"])

    assert "no turn at work" in await call()
    suba.app.say("HOLD a", conversation="a")
    await suba.works()
    assert await call() == "Nothing found."  # there is no doubt
    assert "no turn at work" in await call(agent="other")
    suba.app.say("HOLD b", conversation="b")
    await suba.works(2)
    assert "several turns are at work" in await call()
    turn = suba.app.answers("b")[0]["id"]
    assert await call(turn) == "Nothing found." and suba.engine.turn_of("assistant", turn).conversation_id == "b"
    for name in ("a", "b"):
        suba.release(name)
        await suba.ends(conversation=name)
    assert "no turn at work" in await call(turn)


@AGENTS
async def test_a_new_secret_needs_no_restart(suba: Harness, agent: str) -> None:
    """The defect of subpilot: the servers were read once, at the start."""
    suba.configure(mcp_servers={"mail": {"url": "https://mail.example", "headers": {"A": "Bearer ${MAIL}"}},
                                "files": {"command": "npx", "args": ["x"], "env": {"K": "v"}, "backends": [agent]}})
    await suba.start(agent)
    folder = suba.paths.agent("assistant")
    file = folder / {"claude": ".claude/suba-mcp.json", "agy": ".agents/mcp_config.json",
                     "opencode": ".opencode/opencode.json", "codex": ".codex/config.toml"}[agent]
    await suba.exchange("hello")
    assert "npx" in file.read_text() and "mail.example" not in file.read_text()
    suba.paths.env.write_text("MAIL=0123456789\n")
    await suba.exchange("again")
    assert "Bearer 0123456789" in file.read_text() and file.stat().st_mode & 0o777 == 0o600
    await (await suba.client()).call("PUT", "/secrets/MAIL", {"value": "from-the-app"})  # it leaves .env for the vault
    await suba.exchange("once more")
    assert "MAIL" not in suba.paths.env.read_text() and "Bearer from-the-app" in file.read_text()
    others = [path for path in folder.glob(".*/*") if path.is_file() and path != file]
    assert others and not any("npx" in path.read_text() for path in others)


async def test_the_skills_are_shared(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    folder = suba.paths.agent("assistant")
    assert (folder / ".claude/skills").resolve() == (folder / ".agents/skills").resolve() == suba.paths.skills
    assert not (folder / "CLAUDE.md").exists()
