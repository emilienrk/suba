"""What the fake CLIs share: the mode set by the test, the log of calls, and real use of the generated files.

The last lines of the prompt drive the fake, and the last one is its answer: `SAY x` answers x, `TOOL name {json}` calls the suba MCP server,
`WRITE file text` writes a file, `HOLD name` works until the test releases that name, `HALF` answers with half an emoji.
Anything else is echoed. In `script.json`, a test says what to do for some last lines, for them to read like a user's."""

import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

DIRECTORY = Path(os.environ["FAKE_DIR"])


def mode(agent: str) -> str:
    file = DIRECTORY / f"{agent}.mode"
    return file.read_text() if file.exists() else "ok"


def once(name: str) -> bool:
    """True the first time only."""
    marker = DIRECTORY / f"{name}.once"
    if marker.exists():
        return False
    marker.touch()
    return True


def log(agent: str, prompt: str, session: str | None, **more: object) -> str:
    """Returns the mode of this call, read before the test can see the call: it may then set the mode of the next one."""
    current = mode(agent)
    entry = {"agent": agent, "args": sys.argv[1:], "prompt": prompt, "session": session, "env": dict(os.environ),
             "cwd": os.getcwd(), **more}
    with (DIRECTORY / "calls.jsonl").open("a") as file:
        file.write(json.dumps(entry) + "\n")
    if current == "crash":
        print("panic: something broke", flush=True)
        sys.exit(2)
    return current


def emit(event: dict) -> None:
    print(json.dumps(event), flush=True)


def login(agent: str, intro: str, with_code: bool) -> None:
    """A login command: the link, then the user's code or the approval of the page."""
    print(intro, flush=True)
    if with_code:
        if sys.stdin.readline().strip() != "good#code":
            print("That code wasn't accepted.")
            sys.exit(1)
    else:
        while not (DIRECTORY / "approved").exists():
            time.sleep(0.05)
    (DIRECTORY / f"{agent}.mode").write_text("ok")


HOME = Path.home()


def remember(file: Path, session: str, **what: object) -> None:
    """Keep what was said in the CLI's own files."""
    file.parent.mkdir(parents=True, exist_ok=True)
    with file.open("a") as stream:
        stream.write(json.dumps({"session": session, **what}) + "\n")


def leave_child() -> None:
    """A background child that keeps our stdout open."""
    subprocess.Popen(["sleep", "30"])


def answer(prompt: str, server: dict) -> str:
    """Do what the last lines of the prompt say, and return the answer to the last one."""
    if prompt.startswith("You are reviewing one conversation"):
        return (DIRECTORY / "review.json").read_text()
    if prompt.startswith("You are tidying the memory"):
        return (DIRECTORY / "tidy.json").read_text()
    script = DIRECTORY / "script.json"
    last = prompt.strip().rpartition("\n")[2]
    prompt = (json.loads(script.read_text()) if script.exists() else {}).get(last, prompt)
    *before, line = prompt.strip().splitlines() or [""]
    if before and before[-1].partition(" ")[0] in ("SAY", "TOOL", "WRITE", "HOLD"):
        answer("\n".join(before), server)
    verb, _, rest = line.partition(" ")
    if verb == "SAY":
        return rest.replace("\\n", "\n")
    if verb == "TOOL":
        name, _, arguments = rest.partition(" ")
        return call_tool(server, name, json.loads(arguments))
    if verb == "WRITE":
        name, _, text = rest.partition(" ")
        Path(name).parent.mkdir(parents=True, exist_ok=True)
        Path(name).write_text(text)
        return f"WROTE {name}"
    if verb == "HALF":
        return "half \ud83d emoji"
    if verb == "HOLD":
        wait_release(rest)
        return f"HELD {rest}"
    return f"ECHO {line}"


def call_tool(server: dict, name: str, arguments: dict) -> str:
    """Speak MCP to the server described by {command, args}."""
    requests = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
                {"jsonrpc": "2.0", "method": "notifications/initialized"},
                {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": name, "arguments": arguments}}]
    process = subprocess.Popen([server["command"], *server["args"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               text=True)
    process.stdin.write("".join(json.dumps(request) + "\n" for request in requests))
    process.stdin.flush()
    for line in process.stdout:
        reply = json.loads(line)
        if reply["id"] == 3:
            process.stdin.close()
            process.wait()
            return reply["result"]["content"][0]["text"]
    return "no answer from the MCP server"


def pause_for(seconds: float) -> None:
    time.sleep(seconds)


def wait_release(name: str) -> None:
    while not (DIRECTORY / f"{name}.released").exists():
        time.sleep(0.02)


def work(current: str) -> None:
    """The time that an action takes. In the mode `steer`, until the test has sent another message."""
    if current == "steer":
        wait_release("steer")
    else:
        pause_for(60 if current == "slow" else 0.05)


def option(name: str) -> str | None:
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else None


def toml_server(text: str) -> dict:
    if "[mcp_servers.suba]" not in text:  # a neutral agent
        return {}
    section = text.split("[mcp_servers.suba]")[1]
    return {"command": json.loads(re.search(r"^command = (.*)$", section, re.M)[1]),
            "args": json.loads(re.search(r"^args = (.*)$", section, re.M)[1])}
