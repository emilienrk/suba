"""The folder that each agent works from: its instructions, its memory, and the files generated for each CLI.

They only hold what the agent may use, so two agents never share a generated file."""

import asyncio
import hashlib
import json
import logging
import shlex
import shutil
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any

from . import prompts
from .attachments import disk_name
from .config import Config, McpServer
from .files import read_text, write_if_changed
from .paths import Paths
from .run import NO_OWN_AGENTS, Access
from .store import Agent, File
from .vault import Vault

logger = logging.getLogger(__name__)

MEMORY_LIMITS = {"USER.md": 2000, "MEMORY.md": 4000}  # characters
OWN_MEMORY = "OWN_MEMORY.md"  # in the agent's folder
CARD = "Your settings"  # not a file: what the user chose for the agent, which its sessions have to know too
LIMITS = {CARD: 8000, "SOUL.md": 4000, **MEMORY_LIMITS, OWN_MEMORY: 8000}
SPARE = 1000  # what an undo may write over the limit, until the memory is tidied
PILOT = ("conversations", "files", "agents", "memory", "server")  # the tools that act on Suba itself
_PRIVATE = 0o600  # the MCP servers' settings may hold secrets
_AGY_RULE_BYTES = 23_000  # agy cuts each file of rules at 24,000
_TOOL_TIMEOUT_S = 660  # longer than the 10 minutes left to the user to answer
# Each request to the model goes through this hook of opencode v2. `execute` calls the MCP servers that the user
# declared for opencode itself, and is useless without what the system prompt says of it.
_NEUTRAL_PLUGIN = """\
export default {
  id: "suba.neutral",
  setup: async (ctx) => {
    await ctx.session.hook("context", (event) => {
      event.system.length = 0
      delete event.tools.execute
      delete event.tools.skill
    })
  },
}
"""


def claude_settings(folder: Path) -> Path:
    return folder / ".claude" / "suba-settings.json"


def claude_mcp_config(folder: Path) -> Path:
    return folder / ".claude" / "suba-mcp.json"


def digests(files: dict[str, str]) -> dict[str, str]:
    return {name: hashlib.sha256(text.encode()).hexdigest()[:16] for name, text in files.items()}


def changes(files: dict[str, str], seen: dict[str, str]) -> str:
    """The files that differ from what a session last saw, as a block for its next message."""
    changed = [name for name, digest in digests(files).items() if seen.get(name) != digest]
    blocks = "\n".join(_block(name, files[name]) for name in changed).strip()
    return prompts.FILES_CHANGED.format(files=blocks) if changed else ""


def _block(name: str, text: str) -> str:
    text, limit = text.strip(), LIMITS[name]
    if len(text) > limit + SPARE:
        text = f"{text[:limit + SPARE]}\n[cut here: {name} is over its {limit} characters, shorten it]"
    return f"# {name}\n\n{text}\n"


def opencode_rules(access: Access) -> list[dict[str, str]]:
    """`--auto` approves everything but what is denied, and the last rule that matches wins."""
    denied = [] if access.full else ["shell", "edit", "subagent"]
    if not access.full and not access.read_only:
        denied += ["read", "glob", "grep", "skill", "external_directory"]
    if access.read_only:
        denied.append("grep")  # it shows the lines of any file, those that `read` is refused too
    denied += [] if access.web else ["webfetch", "websearch"]
    denied += ["subagent"] if access.full and not access.own_agents else []
    rules = [{"action": action, "resource": "*", "effect": "deny"} for action in denied]
    return rules + [{"action": "read", "resource": path, "effect": "deny"} for path in access.private]


class Agents:
    def __init__(self, paths: Paths, config: Config, vault: Vault) -> None:
        self._paths = paths
        self._config = config
        self._vault = vault
        self._locks: defaultdict[str, asyncio.Lock] = defaultdict(asyncio.Lock)

    def folder(self, agent: Agent) -> Path:
        return self._paths.agent(agent.id)

    def tools(self, agent: Agent) -> list[str]:
        """Those of our MCP server that this agent may call."""
        if agent.neutral:  # these need no rule: their descriptions say it all
            return ["show", "ask_user", *(["send"] if agent.terminal else [])] if agent.suba_tools else []
        names = ["show", "ask_user", "task"]
        names += ["send"] if agent.terminal else []
        names += ["history"] if agent.memory or agent.has_own_memory else []
        names += ["iphone"] if agent.phone else []
        names += PILOT if agent.suba else []
        names += ["delegate"] if agent.delegate else []
        return names

    def all_skills(self) -> dict[str, Path]:
        return {file.parent.name: file for file in sorted(self._paths.skills.glob("*/SKILL.md"))}

    def skills(self, agent: Agent) -> dict[str, Path]:
        """Those that it knows of. Without its terminal, it could not read them."""
        return {name: file for name, file in self.all_skills().items() if agent.terminal and not agent.neutral
                and (agent.skills is None or name in agent.skills)}

    def take_skills(self, agent: Agent) -> list[str]:
        """Put the skills that an agent made in its own folder with the others. Returns their names."""
        own, taken = self.folder(agent) / "skills", []
        for file in sorted(own.glob("*/SKILL.md")):
            made = file.parent
            if made.is_symlink():
                continue
            # It may not know of the one that already has this name.
            names = (made.name, *(f"{made.name}-{number}" for number in range(2, 1000)))
            place = next(place for name in names
                         if not (place := self._paths.skills / name).exists(follow_symlinks=False))
            shutil.move(made, place)
            _link(own / place.name, place)
            taken.append(place.name)
        return taken

    def access(self, agent: Agent, files: list[File], own_command: bool = False, conversation_id: str = "") -> Access:
        """What it may use in a conversation that has these files. It may read its transcript too, once there is one.

        With `delegate`, a model still takes the sub-agents of its CLI if it can. But some of the CLI's own commands,
        such as /swarm, are made of them."""
        found = [(str(self._paths.files / file.id / disk_name(file.name)), file.kind)
                 for file in files if file.missing is None and not file.deleted]
        past = [str(self.transcript(agent, conversation_id))] if conversation_id else []
        return Access(bool(agent.terminal), bool(agent.web), readable=(*past, *(path for path, _ in found)),
                      images=tuple(path for path, kind in found if kind == "image"),
                      private=tuple(map(str, self._paths.unreadable)),
                      own_agents=own_command or not agent.delegate or bool(agent.neutral))

    def secret_names(self, agent: Agent) -> list[str]:
        return [] if agent.neutral else sorted(set(agent.secrets).intersection(self._vault.names))

    async def prepare(self, agent: Agent) -> dict[str, str]:
        """Write everything that the agent's CLI reads, before each turn, so that any hand edit is picked up.

        Returns the texts that its sessions have to know."""
        async with self._locks[agent.id]:  # two of its conversations may begin together
            return await asyncio.to_thread(self._prepare, agent)

    def files(self, agent: Agent) -> dict[str, str]:
        """The texts that an agent and the user edit, and the agent's settings. A neutral one has none to know."""
        if agent.neutral:
            return {}
        names = ["SOUL.md", *self.readable(agent)]
        return {CARD: self._rules(agent), **{name: read_text(self._source(agent, name)) or "" for name in names}}

    def general_memory(self) -> dict[str, Path]:
        return {name: self._paths.workspace / name for name in MEMORY_LIMITS}

    def own_memory(self, agent: Agent) -> dict[str, Path]:
        return {OWN_MEMORY: self.folder(agent) / OWN_MEMORY} if agent.has_own_memory else {}

    def readable(self, agent: Agent) -> dict[str, Path]:
        """The files of memory that it is given."""
        return {**(self.general_memory() if agent.memory and not agent.neutral else {}), **self.own_memory(agent)}

    def writable(self, agent: Agent) -> dict[str, Path]:
        """Where what it learns goes."""
        return self.general_memory() if agent.writes_memory else self.own_memory(agent)

    def _source(self, agent: Agent, name: str) -> Path:
        return (self._paths.workspace if name in MEMORY_LIMITS else self.folder(agent)) / name

    def instructions(self, agent: Agent) -> str:
        """Of a neutral agent, the first message of its conversations."""
        return read_text(self._source(agent, "SOUL.md")) or ("" if agent.neutral else prompts.DEFAULT_SOUL)

    def opening(self, agent: Agent) -> str:
        """What a neutral agent begins with. Raises ValueError when its file is gone."""
        if text := self.instructions(agent).strip():
            return text
        raise ValueError("this neutral agent has lost its first message: write it again on its page")

    def set_instructions(self, agent: Agent, text: str) -> None:
        write_if_changed(self._source(agent, "SOUL.md"), text.strip() + "\n")

    def remove(self, agent: Agent) -> None:
        shutil.rmtree(self.folder(agent), ignore_errors=True)

    def transcript(self, agent: Agent, conversation_id: str) -> Path:
        """Where the agent finds a whole conversation, when it is too long for a message."""
        return self.folder(agent) / "conversations" / f"{conversation_id}.txt"

    def forget(self, conversation_id: str) -> None:
        """Erase the copies of a deleted conversation."""
        for file in self._paths.agents.glob(f"*/conversations/{conversation_id}.txt"):
            file.unlink(missing_ok=True)

    # ── generated files ──

    def _skills_folder(self, agent: Agent) -> Path:
        """Where its CLI finds them. Each one is kept once: an agent that has only some of them has links to these."""
        return self._paths.skills if agent.skills is None else self.folder(agent) / "skills"

    def _rules(self, agent: Agent) -> str:
        where = (prompts.RULE_FOLDER.format(folder=Path(agent.folder).expanduser()) if agent.folder else
                 prompts.RULE_PROJECTS.format(projects=self._config.projects))
        secrets = [f"{name} (temporary file path)" if self._vault.kind(name) == "file" else name
                   for name in self.secret_names(agent)]
        skills = self._skills_folder(agent)
        rules = (
            prompts.RULE_ACT if agent.autonomous else prompts.RULE_ASK,
            prompts.RULE_TERMINAL.format(out=self.folder(agent) / "out", folder=where, skills=skills)
            if agent.terminal else prompts.RULE_NO_TERMINAL,
            "" if agent.web else prompts.RULE_NO_WEB,
            prompts.RULE_HISTORY if agent.memory else prompts.RULE_OWN_HISTORY if agent.has_own_memory else "",
            prompts.RULE_PHONE if agent.phone else "",
            prompts.RULE_SUBA if agent.suba else "",
            prompts.RULE_DELEGATE if agent.delegate else "",
            prompts.RULE_SECRETS.format(names=", ".join(secrets)) if secrets else "")
        text = prompts.RULES.format(name=agent.name, rules="\n".join(rule for rule in rules if rule))
        return text + self._memory(agent)

    def _memory(self, agent: Agent) -> str:
        """What it may do with each memory. Among its settings: its sessions have to know when that changes."""
        rules = []
        if agent.memory:
            rules.append(prompts.MEMORY_WRITE if agent.writes_memory and agent.terminal else prompts.MEMORY_READ)
        elif agent.terminal:
            rules.append(prompts.MEMORY_CLOSED)
        if agent.has_own_memory:
            rules.append(prompts.MEMORY_OWN if agent.terminal else prompts.MEMORY_OWN_READ)
        elif not agent.writes_memory:
            rules.append(prompts.MEMORY_NOWHERE)
        return prompts.MEMORY.format(rules="\n".join(rules).format(
            workspace=self._paths.workspace, folder=self.folder(agent), user_limit=LIMITS["USER.md"],
            memory_limit=LIMITS["MEMORY.md"], own_limit=LIMITS[OWN_MEMORY]))

    def _prepare(self, agent: Agent) -> dict[str, str]:
        folder = self.folder(agent)
        for directory in (self._paths.skills, folder / "out"):
            directory.mkdir(parents=True, exist_ok=True)
        for name, default in {"SOUL.md": prompts.DEFAULT_SOUL, **prompts.DEFAULT_MEMORY}.items():
            if name == "SOUL.md" and agent.neutral:
                continue
            if not self._source(agent, name).exists() and (name != OWN_MEMORY or agent.has_own_memory):
                write_if_changed(self._source(agent, name), default)
        files = self.files(agent)
        parts = [] if agent.neutral else [
                 files[CARD],
                 f"SOUL.md, in {folder}/, says how you speak. This AGENTS.md is generated: never edit it.\n",
                 *(_block(name, text) for name, text in files.items() if name != CARD)]
        text = "\n".join(parts)
        write_if_changed(folder / "AGENTS.md", text)
        _write_agy_rules(folder / ".agents" / "rules", text)
        if agent.skills is not None or agent.neutral:
            own, usable = folder / "skills", self.skills(agent)
            own.mkdir(exist_ok=True)
            for name in {*usable, *(path.name for path in own.iterdir())}:
                _link(own / name, usable[name].parent if name in usable else None)
        for directory in (folder / ".agents", folder / ".claude"):
            _link(directory / "skills", self._skills_folder(agent) if agent.terminal and not agent.neutral else None)
        secrets = self._vault.variables  # read again for each turn: a new secret needs no restart
        _write_claude(folder, self._servers(agent, "claude", secrets))
        _write_agy(folder, self._servers(agent, "agy", secrets), self.tools(agent))
        rules = opencode_rules(self.access(agent, []))
        if agent.neutral:  # nobody would see its questions: opencode has no window here
            rules.append({"action": "question", "resource": "*", "effect": "deny"})
        _write_opencode(folder, self._servers(agent, "opencode", secrets), rules)
        _write_codex(folder, self._servers(agent, "codex", secrets), approved=not agent.terminal)
        _write_opencode_plugin(folder, agent)
        return files

    def _own_server(self, name: str, agent: Agent) -> McpServer:
        """`name` is what our server is called back with."""
        return McpServer(command=sys.executable, args=["-I", "-m", "suba.mcp_server", name, str(self._paths.home),
                                                       ",".join(self.tools(agent))])

    def _servers(self, agent: Agent, backend: str, secrets: dict[str, str]) -> dict[str, McpServer]:
        servers = {"suba": self._own_server(agent.id, agent)} if self.tools(agent) else {}
        if agent.neutral:
            return servers
        for name, server in self._config.mcp_servers.items():
            if (server.backends is None or backend in server.backends) and (
                    agent.mcp_servers is None or name in agent.mcp_servers):
                try:
                    servers[name] = server.expanded(secrets)
                except KeyError as error:
                    logger.warning("mcp_servers.%s is left out: there is no secret %s", name, error)
        return servers


def _link(link: Path, target: Path | None) -> None:
    link.parent.mkdir(exist_ok=True)
    if link.is_symlink() and link.readlink() != target:  # suba's folder was moved, or the right withdrawn
        link.unlink()
    if target is not None and not link.exists(follow_symlinks=False):
        link.symlink_to(target, target_is_directory=True)


def _write_json(path: Path, data: dict[str, Any]) -> None:
    write_if_changed(path, json.dumps(data, indent=2, ensure_ascii=False) + "\n", _PRIVATE)


def _write_claude(folder: Path, servers: dict[str, McpServer]) -> None:
    described: dict[str, Any] = {
        name: {"type": "http", "url": server.url, "headers": server.headers} if server.url else
              {"command": server.command, "args": server.args, "env": server.env}
        for name, server in servers.items()}
    # Without alwaysLoad, Claude has to search for our tools before it can call them.
    if "suba" in described:
        described["suba"] |= {"timeout": _TOOL_TIMEOUT_S * 1000, "alwaysLoad": True}
    _write_json(claude_mcp_config(folder), {"mcpServers": described})
    _write_json(claude_settings(folder), {"attribution": {"commit": "", "pr": ""}})


def _write_agy(folder: Path, servers: dict[str, McpServer], names: list[str]) -> None:
    described: dict[str, Any] = {
        name: {"serverUrl": server.url, "headers": server.headers} if server.url else
              {"command": server.command, "args": server.args, "env": server.env}
        for name, server in servers.items()}
    if "suba" in described:
        described["suba"] |= {"timeoutSeconds": _TOOL_TIMEOUT_S, "tools": {tool: {"eager": True} for tool in names}}
    _write_json(folder / ".agents" / "mcp_config.json", {"mcpServers": described})
    if "delegate" in names:
        refusal = json.dumps({"decision": "deny", "reason": prompts.OWN_AGENTS_CLOSED})
        # The variable is that of the turn: see Agy.environment.
        command = f'[ -z "${NO_OWN_AGENTS}" ] || echo {shlex.quote(refusal)}'
        _write_json(folder / ".agents" / "hooks.json", {"suba": {"PreToolUse": [
            {"matcher": "invoke_subagent", "hooks": [{"type": "command", "command": command}]}]}})


def _write_agy_rules(directory: Path, text: str) -> None:
    """What agy cuts from the end of AGENTS.md, in files that only agy reads."""
    parts, size = [""], 0
    for line in text.splitlines(keepends=True):
        size += len(line.encode())
        if size > _AGY_RULE_BYTES:
            parts.append("")
            size = len(line.encode())
        parts[-1] += line
    rest = {f"agents-md-{number}.md": part for number, part in enumerate(parts[1:], 2)}
    for old in directory.glob("agents-md-*.md"):
        if old.name not in rest:
            old.unlink()
    for name, part in rest.items():
        write_if_changed(directory / name, prompts.AGENTS_MD_GOES_ON + part)


def _write_opencode(folder: Path, servers: dict[str, McpServer], rules: list[dict[str, str]]) -> None:
    described: dict[str, Any] = {
        name: {"type": "remote", "url": server.url, "headers": server.headers} if server.url else
              {"type": "local", "command": [server.command, *server.args], "environment": server.env}
        for name, server in servers.items()}
    # codemode: false makes our tools direct calls instead of code to write for the `execute` tool.
    if "suba" in described:
        described["suba"] |= {"codemode": False, "timeout": {"execution": _TOOL_TIMEOUT_S * 1000}}
    _write_json(folder / ".opencode" / "opencode.json", {
        "$schema": "https://opencode.ai/config.json", "update": "disable", "share": "disabled", "automations": False,
        "mcp": {"servers": described}, "permissions": rules})


def _write_opencode_plugin(folder: Path, agent: Agent) -> None:
    """opencode has no option to begin without its own system prompt."""
    if agent.neutral:
        write_if_changed(folder / ".opencode" / "plugin" / "suba-neutral.js", _NEUTRAL_PLUGIN)


def _write_codex(folder: Path, servers: dict[str, McpServer], approved: bool) -> None:
    lines = []
    for name, server in servers.items():
        lines.append(f"[mcp_servers.{name}]")
        if server.url:
            lines += [f"url = {_toml(server.url)}", f"http_headers = {_toml(server.headers)}"]
        else:
            lines += [f"command = {_toml(server.command)}", f"args = {_toml(server.args)}"]
            lines.append(f"env = {_toml(server.env)}")
        if approved:
            # In its read-only sandbox, and with nobody to ask, codex may refuse these calls otherwise.
            lines.append('default_tools_approval_mode = "approve"')
        if name == "suba":
            # codex starts MCP servers with a minimal environment: the turn's id has to be let through.
            lines += [f"tool_timeout_sec = {_TOOL_TIMEOUT_S}", 'env_vars = ["AGENT_TURN_ID"]']
        lines.append("")
    write_if_changed(folder / ".codex" / "config.toml", "\n".join(lines), _PRIVATE)


def _toml(value: Any) -> str:
    """A string, a list or a flat table as inline TOML. JSON strings are valid TOML strings."""
    if isinstance(value, dict):
        return "{ " + ", ".join(f"{_toml(key)} = {_toml(item)}" for key, item in value.items()) + " }"
    return json.dumps(value, ensure_ascii=False)
