"""`suba setup`: creates the files and installs the agents; `suba service`: the systemd service."""

import os
import shutil
import subprocess
import sys
from pathlib import Path

from .agents import MEMORY_LIMITS
from .backends import Backend, create
from .config import load
from .files import read_text, write_atomic
from .paths import Paths
from .updates import SERVICE

_CONFIG = """\
# suba's settings. Every key is optional: config.example.yaml, next to the code, lists them all.
# The app needs the first one. The others are for a tunnel such as Cloudflare's.
# api:
#   url: https://suba.example.com
#   host: 0.0.0.0        # when the proxy is on another machine
#   headers: {}          # what the app sends with each request, for example to pass Cloudflare Access
"""
_NO_UPDATES = """\
# subpilot runs here too, and already updates the agents every night.
updates: {enabled: false}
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
    former = Path.home() / ".subpilot" / "workspace"
    if not paths.config.exists():
        write_atomic(paths.config, _CONFIG + (_NO_UPDATES if former.is_dir() else ""))
    if former.is_dir() and not paths.workspace.exists():
        _take_over(former, paths)
    await _install_agents(list(create(load(paths), paths).values()))
    print("\nNext: set `api.url` in config.yaml, then `suba service`, then `suba pair` to add your iPhone.")
    return 0


def _take_over(former: Path, paths: Paths) -> None:
    """What subpilot knows of the user is copied once. After that, each one has its own."""
    if not _yes("Copy the memory and the skills of subpilot?"):
        return
    paths.workspace.mkdir(parents=True)
    for name in MEMORY_LIMITS:
        if text := read_text(former / name):
            write_atomic(paths.workspace / name, text)
    if (former / "skills").is_dir():
        shutil.copytree(former / "skills", paths.skills, symlinks=True)
    if text := read_text(former / "SOUL.md"):
        write_atomic(paths.agent("assistant") / "SOUL.md", text)
    print("✓ Copied. subpilot is unchanged.")


def _yes(question: str) -> bool:
    return not sys.stdin.isatty() or input(f"{question} [Y/n] ").strip().lower() in ("", "y", "yes")


async def _install_agents(agents: list[Backend]) -> None:
    """Show the CLIs, and offer to install the missing ones."""
    while True:
        print("\nAgents:")
        missing = {}
        for agent in agents:
            if problem := await agent.version_problem():
                missing[agent.name] = agent
            else:
                problem = await agent.login_problem()
            print(f"  {'·' if problem else '✓'} {agent.label}: {problem or 'ready'}")
        if not missing or not sys.stdin.isatty():
            return
        chosen = input(f"\nInstall which ones? {', '.join(missing)} (space-separated, Enter to skip): ").split()
        if not chosen:
            return
        for name in chosen:
            if name not in missing:
                print(f"✗ There is no agent {name!r} to install")
                continue
            print(f"\n→ Installing {missing[name].label}")
            script = f"set -o pipefail; curl -fsSL {missing[name].installer} | CODEX_NON_INTERACTIVE=1 bash"
            if subprocess.run(["bash", "-c", script], stdin=subprocess.DEVNULL, check=False).returncode:
                print(f"✗ {missing[name].label} was not installed")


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
    print(f"✓ suba runs, and starts with the machine.\n  Logs: journalctl --user -u {SERVICE} -f\n  Next: suba pair")
    return 0


def _succeeds(command: list[str]) -> bool:
    try:
        return subprocess.run(command, check=False).returncode == 0
    except OSError:
        return False


def unit_value(text: str) -> str:
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("%", "%%")
