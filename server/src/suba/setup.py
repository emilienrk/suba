"""`suba setup`: creates the files and installs the agents; `suba service`: the systemd service."""

import os
import subprocess
import sys
from pathlib import Path

from . import questions
from .backends import Backend, create
from .choose import choose
from .config import load
from .files import write_atomic
from .paths import Paths
from .updates import SERVICE

_CONFIG = """\
# suba's settings. Every key is optional: config.example.yaml, next to the code, lists them all.
# `suba setup` asks for the first ones.
"""

_UNIT = """\
[Unit]
Description=suba
After=network-online.target

[Service]
ExecStart="{python}" -m suba run
Environment="PATH={path}"
Environment="SUBA_HOME={home}"
Restart=always
RestartSec=5
# An agent's command that takes too much memory must not stop everything.
OOMPolicy=continue
# Let a stopping turn end its agent.
TimeoutStopSec=20

[Install]
WantedBy=default.target
"""


async def setup(paths: Paths) -> int:
    """Returns the exit code."""
    print(f"suba keeps its files in {paths.home}\n")
    paths.home.mkdir(parents=True, exist_ok=True)
    paths.home.chmod(0o700)
    if not paths.env.exists():
        write_atomic(paths.env, "", 0o600)
    if not paths.config.exists():
        write_atomic(paths.config, _CONFIG)
    if sys.stdin.isatty():
        questions.ask(paths)
    await _install_agents(list(create(load(paths), paths).values()))
    if load(paths).api.url is None:
        print("\nNext: `suba setup` again, to give the address of this server.")
    elif sys.stdin.isatty() and _yes("\nStart suba now, and at every boot?"):
        return service(paths)
    else:
        print("\nNext: `suba service`, then `suba pair` to add your iPhone.")
    return 0


def _yes(question: str) -> bool:
    return input(f"{question} [Y/n] ").strip().lower() in ("", "y", "yes")


async def _install_agents(agents: list[Backend]) -> None:
    """Show the CLIs, and offer to install the missing ones."""
    missing = await _show_agents(agents)
    if not missing or not sys.stdin.isatty():
        return
    chosen = [missing[place] for place in choose("\nInstall which ones?", [agent.label for agent in missing])]
    for agent in chosen:
        print(f"\n→ Installing {agent.label}")
        script = f"set -o pipefail; curl -fsSL {agent.installer} | CODEX_NON_INTERACTIVE=1 bash"
        if subprocess.run(["bash", "-c", script], stdin=subprocess.DEVNULL, check=False).returncode:
            print(f"✗ {agent.label} was not installed")
    if chosen:
        await _show_agents(agents)


async def _show_agents(agents: list[Backend]) -> list[Backend]:
    """Returns the missing ones."""
    print("\nAgents:")
    missing = []
    for agent in agents:
        if problem := await agent.version_problem():
            missing.append(agent)
        else:
            problem = await agent.login_problem()
        print(f"  {'·' if problem else '✓'} {agent.label}: {problem or 'ready'}")
    return missing


def unit_path() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "systemd" / "user" / SERVICE


def service(paths: Paths) -> int:
    """Write the user unit and start it, now and at every boot. Returns the exit code."""
    unit = _UNIT.format(python=unit_value(sys.executable), home=unit_value(str(paths.home)),
                        path=unit_value(os.environ.get("PATH", "")))
    write_atomic(unit_path(), unit)
    print(f"✓ Wrote {unit_path()}. It holds your current PATH, so that the agents are found.")
    for command in (["systemctl", "--user", "daemon-reload"], ["systemctl", "--user", "enable", SERVICE],
                    ["systemctl", "--user", "restart", SERVICE], ["loginctl", "enable-linger"]):
        if not _succeeds(command):
            print(f"✗ This failed, run it yourself: {' '.join(command)}", file=sys.stderr)
            return 1
    print(f"✓ suba runs, and starts with the machine.\n  Logs: journalctl --user -u {SERVICE} -f\n"
          "  Next: `suba doctor` to check everything, then `suba pair` to add your iPhone.")
    return 0


def _succeeds(command: list[str]) -> bool:
    try:
        return subprocess.run(command, check=False).returncode == 0
    except OSError:
        return False


def unit_value(text: str) -> str:
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("%", "%%")
