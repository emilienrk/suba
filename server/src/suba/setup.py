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
    print(f"\nSuba  ·  {paths.home}")
    paths.home.mkdir(parents=True, exist_ok=True)
    paths.home.chmod(0o700)
    if not paths.env.exists():
        write_atomic(paths.env, "", 0o600)
    if not paths.config.exists():
        write_atomic(paths.config, _CONFIG)
    if not sys.stdin.isatty():
        await agents(paths)
        print("\nRun `suba setup` in a terminal to finish.")
        return 0
    first = not questions.has_address(paths)
    if not first:
        options = {"install": "Install agents", **questions.SECTIONS, "service": "Start or restart the service"}
        title = "What would you like to do?"
        sections: set[str] = set()
    else:
        options = {k: v for k, v in questions.SECTIONS.items() if k != "address"}
        print("Set up the server address, choose agents, then start the service.")
        title = "Optional settings · you can add these later"
        sections = {"address", "install"}
    keys = list(options)
    chosen = choose(title, list(options.values()), skip_first=first)
    sections.update(keys[i] for i in chosen)
    if not sections:
        return 0

    settings = sections.intersection(questions.SECTIONS)
    if settings:
        questions.ask(paths, frozenset(settings))
    result = await install(paths) if "install" in sections else 0
    restart = bool(settings - {"google"})
    if load(paths).api.url is None:
        print("\nNext: `suba setup` again, to give the address of this server.")
    elif "service" in sections or (restart and _yes("\nStart or restart suba now, and at every boot?")):
        return service(paths) or result
    elif restart:
        print("\nNext: `suba service` to apply the settings.")
    return result


def _yes(question: str) -> bool:
    return input(f"{question} [Y/n] ").strip().lower() in ("", "y", "yes")


async def agents(paths: Paths) -> int:
    await _show_agents(list(create(load(paths), paths).values()))
    return 0


async def install(paths: Paths, names: list[str] | None = None) -> int:
    backends = create(load(paths), paths)
    targets = [backends[name] for name in dict.fromkeys(names)] if names else list(backends.values())
    missing = await _show_agents(targets)
    chosen = [agent for agent in missing if not agent.settings.path]
    failed = bool(names) and (len(chosen) != len(missing) or any(not agent.settings.enabled for agent in targets))
    if not names and chosen:
        if not sys.stdin.isatty():
            print("Specify the agents to install, for example: suba install codex", file=sys.stderr)
            return 1
        places = choose("Install agents", [agent.label for agent in chosen])
        chosen = [chosen[i] for i in places]
    for agent in chosen:
        print(f"\n→ Installing {agent.label}", flush=True)
        script = f"set -o pipefail; curl -fsSL {agent.installer} | CODEX_NON_INTERACTIVE=1 bash"
        if subprocess.run(["bash", "-c", script], stdin=subprocess.DEVNULL, check=False).returncode:
            print(f"✗ {agent.label} was not installed", file=sys.stderr)
            failed = True
    if chosen and await _show_agents(chosen):
        failed = True
    return int(failed)


async def _show_agents(agents: list[Backend]) -> list[Backend]:
    """Return agents that need installation or repair. Login is a separate step."""
    print("\nAgents")
    missing = []
    for agent in agents:
        if not agent.settings.enabled:
            problem = "disabled in config.yaml"
        elif problem := await agent.version_problem():
            missing.append(agent)
            if agent.settings.path:
                problem += " · check the custom path in config.yaml"
            else:
                problem += f" · suba install {agent.name}"
        elif problem := await agent.login_problem():
            problem += " · Réglages › Quotas › Reconnecter"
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
    print("✓ suba runs, and starts with the machine.\n  Logs: suba logs -f\n"
          "  Next: `suba doctor` to check everything, then `suba pair` to add your iPhone.")
    return 0


def _succeeds(command: list[str]) -> bool:
    try:
        return subprocess.run(command, check=False).returncode == 0
    except OSError:
        return False


def unit_value(text: str) -> str:
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("%", "%%")
