"""The `suba` command."""

import argparse
import asyncio
import logging
import os
import sys

from . import daemon, doctor, pairing, setup, uninstall
from .backends import create
from .config import ConfigError, load
from .db import DatabaseError
from .paths import Paths


def main() -> None:
    parser = argparse.ArgumentParser(prog="suba", description="The server of the Suba app.")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("setup", help="ask for the settings, and install the agents")
    commands.add_parser("service", help="run the server in the background, with systemd")
    commands.add_parser("pair", help="show the QR code that pairs an iPhone")
    commands.add_parser("doctor", help="check the installation")
    commands.add_parser("run", help="run the server in the foreground")
    commands.add_parser("uninstall", help="remove suba, and your data if you want")
    command = parser.parse_args().command
    try:
        sys.exit(_run(command, Paths.default()))
    except (ConfigError, DatabaseError, daemon.AlreadyRunning, OSError) as error:
        sys.exit(f"suba: {error}")
    except (KeyboardInterrupt, EOFError):
        sys.exit(130)


def _run(command: str, paths: Paths) -> int:
    if os.geteuid() == 0:
        sys.exit("Run suba as a normal user, not root.")
    if command == "setup":
        return asyncio.run(setup.setup(paths))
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
