"""The `suba` command."""

import argparse
import asyncio
import logging
import os
import subprocess
import sys
import time
from importlib.metadata import version

from . import daemon, doctor, ipc, pairing, setup, uninstall
from .backends import create
from .config import BACKENDS, ConfigError, load
from .db import DatabaseError
from .paths import Paths
from .updates import SERVICE


def main() -> None:
    parser = argparse.ArgumentParser(prog="suba", description="The server of the Suba app.")
    parser.add_argument("--version", action="version", version=f"suba {version('suba')}")
    commands = parser.add_subparsers(dest="command", metavar="command", required=True)
    commands.add_parser("setup", help="ask for the settings, and install the agents")
    install = commands.add_parser("install", help="choose agents or install by name, e.g. suba install codex")
    install.add_argument("names", nargs="*", choices=BACKENDS, type=str.lower, help="omit for the menu")
    commands.add_parser("agents", help="list agents and their login status")
    commands.add_parser("update", help="update installed agents and Suba through the running server")
    commands.add_parser("status", help="check whether the server is responding")
    logs = commands.add_parser("logs", help="show the last 50 service log entries")
    logs.add_argument("-f", "--follow", action="store_true", help="keep watching new log entries")
    commands.add_parser("service", help="run the server in the background, with systemd")
    commands.add_parser("pair", help="show the QR code that pairs an iPhone")
    commands.add_parser("doctor", help="check the installation")
    commands.add_parser("run", help="run the server in the foreground")
    commands.add_parser("uninstall", help="remove suba, and your data if you want")
    parser.set_defaults(names=None, follow=False)
    args = parser.parse_args(sys.argv[1:] or ["--help"])
    try:
        sys.exit(_run(args.command, Paths.default(), args.names, args.follow))
    except (ConfigError, DatabaseError, daemon.AlreadyRunning, OSError) as error:
        sys.exit(f"suba: {error}")
    except (KeyboardInterrupt, EOFError):
        sys.exit(130)


def _run(command: str, paths: Paths, names: list[str] | None = None, follow: bool = False) -> int:
    if os.geteuid() == 0:
        sys.exit("Run suba as a normal user, not root.")
    if command == "setup":
        return asyncio.run(setup.setup(paths))
    if command == "install":
        return asyncio.run(setup.install(paths, names))
    if command == "agents":
        return asyncio.run(setup.agents(paths))
    if command == "status":
        try:
            if ipc.request(paths.socket, {"op": "ping"}, 5).get("text") == "pong":
                print(f"✓ Suba is running · {paths.home}")
                return 0
        except (OSError, ValueError):
            pass
        print(f"✗ No response from {paths.home}. Check `suba logs` or start with `suba service`.", file=sys.stderr)
        return 1
    if command == "logs":
        args = ["journalctl", "--user", "-u", SERVICE, "-n", "50", "--no-pager"]
        return subprocess.run([*args, "--follow"] if follow else args, check=False).returncode
    if command == "update":
        return _update(paths)
    if command == "service":
        return setup.service(paths)
    if command == "uninstall":
        return uninstall.uninstall(paths)
    if command == "pair":
        return pairing.pair(paths, load(paths))
    if command == "doctor":
        return asyncio.run(_doctor(paths))
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    asyncio.run(daemon.run(paths))
    return 0


async def _doctor(paths: Paths) -> int:
    config = load(paths)
    checks = await doctor.report(config, paths, create(config, paths))
    print("\n".join(map(str, checks)))
    return 1 if any(check.level == "problem" for check in checks) else 0


def _update(paths: Paths) -> int:
    """The daemon owns the update so it can wait for active agents, even if this terminal closes."""
    try:
        state = ipc.request(paths.socket, {"op": "start-update"}, 5)
    except (OSError, ValueError):
        print("Suba did not respond. Check `suba status` and start it with `suba service`.", file=sys.stderr)
        return 1
    if "running" not in state:
        print(state.get("error", "Update unavailable."), "Check `suba status` and `suba logs`.", file=sys.stderr)
        return 1
    before, last = state["at"], ""
    print("Updating agents and Suba · Ctrl+C stops watching only", flush=True)
    retries = 0
    while True:
        try:
            state = ipc.request(paths.socket, {"op": "update-status"}, 5)
        except (OSError, ValueError):
            retries += 1  # systemd may be restarting Suba
            if retries >= 10:
                print("Lost contact with Suba. Check `suba logs`.", file=sys.stderr)
                return 1
        else:
            retries = 0
            if not state.get("running"):
                break
            if last != state["step"]:
                last = state["step"]
                print(f"→ {last}", flush=True)
        time.sleep(1)
    if state.get("at") == before or not any(r["name"] == "suba" for r in state.get("results", [])):
        print("Update did not finish. Check `suba logs`.", file=sys.stderr)
        return 1
    for result in state["results"]:
        problem = result["problem"]
        print(f"{'✗' if problem else '✓'} {result['name']}  {result['before']} → {result['after']}"
              f"  {problem} {result['detail']}".rstrip())
    if state["step"] in ("waiting", "restarting"):
        print("Suba will restart when agents are idle.")
    return int(any(r["problem"] for r in state["results"]))
