"""Codex (`codex exec`)."""

import asyncio
import json
import os
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any, ClassVar

from ..process import stop_group
from ..run import Action, Failure, Run
from ..usage import Context, Spent, Tokens, Window, count
from .base import SIGNED_IN_BY_KEY, Backend, describe, rewrite_database, text_of

_MAX_INSTRUCTIONS = 128 * 1024  # bytes of AGENTS.md: codex stops at 32 KiB otherwise
_TOOLS = ("command_execution", "file_change", "mcp_tool_call", "web_search")
_AGENTS = ("collab_tool_call", "sub_agent_activity")
_BY_KEY = re.compile(r"^(?:API key configured|Logged in using (?:an API key|Amazon Bedrock))", re.M)


class Codex(Backend):
    name = "codex"
    can_fork = True
    label = "Codex"
    # Not OPENAI_API_KEY, which it only reads for a provider of the user's own configuration. Ours stays out of it.
    replacing = ("CODEX_API_KEY", "OPENAI_BASE_URL", "OPENAI_FEDERATION_RULE_ID")
    installer = "https://chatgpt.com/codex/install.sh"
    logins: ClassVar = {"ChatGPT": ("login", "--device-auth")}
    failures = (
        (Failure.LOST, re.compile(r"no rollout found|thread/resume failed|context.{0,20}(?:window|length)", re.I)),
        (Failure.QUOTA, re.compile(r"usage limit|quota|rate.?limit|\b429\b", re.I)),
        (Failure.LOGIN, re.compile(r"not logged in|codex login|\b401\b|unauthorized", re.I)),
        (Failure.TRANSIENT, re.compile(r"stream disconnected|\b5\d\d\b|overloaded|at capacity|timed? ?out", re.I)),
    )

    async def command(self, run: Run, prompt: str) -> tuple[list[str], str | None]:
        if run.session:
            run.told_before = await asyncio.to_thread(_requests, _home() / "sessions", run.session)
        # The folder is trusted for this run only, so codex reads the generated .codex files. The user's own
        # config.toml stays out: suba is the only place where agents are configured.
        trust = f'projects={{{json.dumps(str(run.folder))}={{trust_level="trusted"}}}}'
        known = [("fork" if run.fork else "resume"), run.session] if run.session else []
        # Only exec accepts --sandbox. Keep --image after resume/fork, where it belongs to the new turn.
        sandbox = [] if run.access.full else ["--sandbox", "read-only"]
        arguments = ["exec", *sandbox, *known, "--json", "--skip-git-repo-check",
                     "--ignore-user-config", "-c", trust,
                     "-c", f"project_doc_max_bytes={_MAX_INSTRUCTIONS}", *_rights(run)]
        if run.model:
            arguments += ["-m", run.model]
        if run.effort:
            arguments += ["-c", f'model_reasoning_effort="{run.effort}"']
        return [*arguments, *self.settings.extra_args, "-"], prompt

    def on_event(self, run: Run, event: dict[str, Any]) -> None:
        kind, item = event.get("type"), event.get("item") or {}
        if kind == "thread.started":
            run.session_id = event.get("thread_id")
        elif item.get("type") in _AGENTS:
            run.spent.partial = True  # they have sessions of their own
        elif kind == "item.started" and item.get("type") in _TOOLS:
            run.tool_started(str(item.get("id")), _describe_item(item))
        elif kind == "item.completed" and item.get("type") in _TOOLS:
            ok = item.get("status") != "failed" and not item.get("exit_code") and not item.get("error")
            run.tool_ended(str(item.get("id")), ok=ok, action=_describe_item(item))
        elif kind == "item.completed" and item.get("type") == "agent_message":
            run.step += 1
            run.add_text(text_of(item, "text"))
        elif kind == "turn.completed":
            if run.session is None and isinstance(usage := event.get("usage"), dict):  # else it is the whole session's
                run.spent.add(run.model or "", _tokens(usage))
            run.finish(True, run.texts.get(run.step, ""))
        elif kind == "turn.failed":
            run.finish(False, error=str((event.get("error") or {}).get("message") or "the turn failed"))
        # An `error` event, or an item of type `error`, is only a warning: a failed turn ends with turn.failed.

    async def login_problem(self) -> str:
        code, output = await self.query("login", "status")
        return "not logged in" if code else SIGNED_IN_BY_KEY if _BY_KEY.search(output) else ""

    async def forget(self, session: str, folder: Path) -> bool:
        code, output = await self.query("delete", session, "--force")
        if code and "failed to delete session" in output:
            # With --force, a missing session and a parent with a live fork give the same error.
            # Without it, stdin is closed and the CLI can report a missing session explicitly.
            _, output = await self.query("delete", session)
        if code and not re.search(r"session .*not found|no (?:active or archived |saved )?session|no rollout",
                                  output, re.I):
            return False
        return await asyncio.to_thread(_clean_history)

    async def usage(self, reported: Any) -> list[Window]:
        process = await self.start("app-server")
        try:
            async with asyncio.timeout(8):
                assert process.stdin and process.stdout
                limits = await _limits(process.stdin, process.stdout)
        finally:
            await stop_group(process)
        windows = []
        for key in ("primary", "secondary"):
            if window := limits.get(key):
                minutes = window.get("windowDurationMins")
                label = {300: "5 h", 10080: "week"}.get(minutes, f"{minutes} min" if minutes else key)
                windows.append(Window(label, float(window["usedPercent"]), window.get("resetsAt")))
        return windows

    async def context(self, session: str) -> Context | None:
        return await asyncio.to_thread(_session_context, _home() / "sessions", session)

    async def spent(self, run: Run) -> dict[str, Tokens]:
        """From the file of the session: its events say nothing of a turn that is stopped or fails, and count a resumed
        session from its beginning."""
        session = run.session_id or run.session
        told = await asyncio.to_thread(_requests, _home() / "sessions", session) if session else None
        if told and (run.session is None or run.told_before is not None):
            run.spent.totals = _since(run.told_before or [], told, run.model or "")
        return await super().spent(run)

    async def list_models(self) -> dict[str, str]:
        _, output = await self.query("debug", "models")
        try:
            start = max(output.find('{"models"'), 0)  # after its warnings
            models = json.JSONDecoder().raw_decode(output, start)[0]["models"]
            return {model["slug"]: model["display_name"] for model in models if model["visibility"] == "list"}
        except (ValueError, KeyError, TypeError):
            return {}


def _home() -> Path:
    return Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")


def _clean_history() -> bool:
    root = Path(os.environ.get("CODEX_SQLITE_HOME") or _home())
    return all(rewrite_database(root / name) for name in ("state_5.sqlite", "thread_history_1.sqlite"))


def _rights(run: Run) -> list[str]:
    access = run.access
    agents = [] if access.own_agents else ["-c", "agents.enabled=false"]
    if access.full:
        return ["--dangerously-bypass-approvals-and-sandbox", *agents,
                *([] if access.web else ["-c", 'web_search="disabled"'])]
    # Without its shell, it reads no file but the images that it is given.
    shell = [] if access.read_only else ["-c", "features.shell_tool=false"]
    images = [part for image in access.images for part in ("--image", image)] if not access.read_only else []
    web = f'web_search="{"live" if access.web else "disabled"}"'
    return [*agents, *shell, "-c", web, *images]


def _rollout(root: Path, session: str) -> Path | None:
    if not re.fullmatch(r"[a-zA-Z0-9-]+", session):
        return None
    return next(root.glob(f"*/*/*/rollout-*-{session}.jsonl"), None)


def _tokens(usage: dict[str, Any]) -> Tokens:
    """Its input holds what its cache read and wrote, and its output its reasoning."""
    whole, output, read, write = (count(usage.get(name)) or 0 for name in (
        "input_tokens", "output_tokens", "cached_input_tokens", "cache_write_input_tokens"))
    return Tokens(max(0, whole - read - write), output, read, write)


@dataclass(frozen=True)
class _Request:
    """One request to a model, as the file of a session tells of it."""
    recorded: bool  # by a line of its own: older versions only had the counters of the session
    key: str  # its id, or the total of the session after it
    model: str
    tokens: Tokens


def _requests(root: Path, session: str) -> list[_Request] | None:
    """None without a file."""
    if (path := _rollout(root, session)) is None:
        return None
    found, model = [], ""
    with path.open("rb") as stream:
        for line in stream:
            if not any(name in line for name in (b'"token_count"', b'"token_usage_record"', b'"turn_context"')):
                continue
            try:
                event = json.loads(line)
            except ValueError:
                continue  # the last line may still be written
            payload = event.get("payload")
            if not isinstance(payload, dict):
                continue
            if event.get("type") == "turn_context":
                model = str(payload.get("model") or "")
            elif event.get("type") == "token_usage_record" and isinstance(payload.get("usage"), dict):
                found.append(_Request(True, str(payload.get("response_id")), str(payload.get("model") or model),
                                      _tokens(payload["usage"])))
            elif payload.get("type") == "token_count" and isinstance(info := payload.get("info"), dict):
                found.append(_Request(False, json.dumps(info.get("total_token_usage"), sort_keys=True), model,
                                      _tokens(info.get("last_token_usage") or {})))
    return found


def _since(before: list[_Request], now: list[_Request], model: str) -> dict[str, Tokens]:
    """What was consumed since `before`, by model. The file of a fork begins with a copy of the other one.

    The total of a session is not subtracted: it may start again at zero when the session is resumed or compacted."""
    known = 0
    while known < min(len(before), len(now)) and before[known] == now[known]:
        known += 1
    recorded = any(request.recorded for request in now[known:])
    total = next((request.key for request in reversed(now[:known]) if not request.recorded), "")
    spent = Spent()
    for request in now[known:]:
        if request.recorded == recorded and request.key != total:  # the same total again is the same request
            spent.add(request.model or model, request.tokens)
            total = request.key
    return spent.totals


def _session_context(root: Path, session: str) -> Context | None:
    """Turn totals include every tool round. Only the last model request reflects the window."""
    if (path := _rollout(root, session)) is None:
        return None
    latest = None
    with path.open("rb") as stream:
        for line in stream:
            if b'"token_count"' not in line:
                continue
            try:
                event = json.loads(line)
            except ValueError:
                continue  # the last line may still be written
            payload = event.get("payload") or {}
            if event.get("type") != "event_msg" or payload.get("type") != "token_count":
                continue
            info = payload.get("info") or {}
            last = info.get("last_token_usage") or {}
            if (used := count(last.get("total_tokens"))) is not None:
                latest = Context(tokens=used, limit=count(info.get("model_context_window")))
    return latest


async def _limits(writer: asyncio.StreamWriter, reader: asyncio.StreamReader) -> dict[str, Any]:
    def send(method: str, **fields: object) -> None:
        writer.write((json.dumps({"method": method, **fields}) + "\n").encode())

    send("initialize", id=1, params={"clientInfo": {"name": "suba", "version": "0.1.0"}})
    while line := await reader.readline():
        try:
            reply = json.loads(line)
        except ValueError:
            continue  # stderr shares the pipe
        if not isinstance(reply, dict) or reply.get("id") not in (1, 2):
            continue
        if "error" in reply:
            raise OSError("codex does not give its limits")
        if reply["id"] == 2:
            limits = reply["result"]["rateLimits"]
            return limits if isinstance(limits, dict) else {}
        send("initialized")
        send("account/rateLimits/read", id=2, params={})
    raise OSError("codex ended without its limits")


def _describe_item(item: dict[str, Any]) -> Action:
    kind = item.get("type")
    if kind == "command_execution":
        return describe("shell", item, "shell")
    if kind == "mcp_tool_call":
        return describe(f"{item.get('server')}.{item.get('tool')}", item.get("arguments"), "tool")
    if kind == "file_change":
        return describe("edit", (item.get("changes") or [{}])[0], "edit")
    return describe("search", item, "web")
