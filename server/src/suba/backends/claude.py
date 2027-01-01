"""Claude Code (`claude -p`)."""

import contextlib
import json
import math
import os
import re
import time
import uuid
from dataclasses import replace
from pathlib import Path
from typing import Any, ClassVar

from ..agents import claude_mcp_config, claude_settings
from ..files import remove_all
from ..run import Access, Failure, Run
from ..usage import Context, Tokens, Window, count, seconds
from .base import SIGNED_IN_BY_KEY, Backend, describe, text_of

# Tools that need a person in front of the terminal, or that die with the process.
_DISALLOWED = ("AskUserQuestion", "EnterPlanMode", "ExitPlanMode", "CronCreate", "CronDelete", "CronList",
               "ScheduleWakeup", "RemoteTrigger", "PushNotification")
_AGENTS = ("local_agent", "local_workflow")  # the background tasks that always end, unlike a command or a monitor
_WINDOWS = {"five_hour": "5 h", "seven_day": "week"}
_NO_MODEL = "<synthetic>"  # what the CLI writes itself, such as the news of a limit


class Claude(Backend):
    name = "claude"
    label = "Claude"
    live_input = True
    last_event = "result"
    can_fork = True
    expands_commands = True
    reads_blank_line = True
    # CLAUDE_CODE_OAUTH_TOKEN is not one of them: it stands for a subscription.
    replacing = (
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_CUSTOM_HEADERS",
        "ANTHROPIC_PROFILE", "ANTHROPIC_CONFIG_DIR", "ANTHROPIC_FEDERATION_RULE_ID", "CLAUDE_CODE_USE_BEDROCK",
        "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY", "CLAUDE_CODE_USE_MANTLE", "CLAUDE_CODE_USE_ANTHROPIC_AWS",
        "CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD")
    installer = "https://claude.ai/install.sh"
    logins: ClassVar = {"Claude": ("auth", "login")}
    login_takes_code = True
    forwarded = ("compact", "code-review", "security-review", "goal")
    failures = (
        (Failure.LOST, re.compile(r"No conversation found with session ID|prompt is too long", re.I)),
        (Failure.QUOTA, re.compile(r"usage limit|limit reached|(?:hit|reached) your .*limit|rate.?limit|\b429\b"
                                   r"|out of (?:extra usage|usage credits)|credit balance", re.I)),
        (Failure.LOGIN, re.compile(r"/login|not logged in|invalid api key|OAuth|authentication|\b401\b", re.I)),
        (Failure.TRANSIENT, re.compile(r"overloaded|\b529\b|API Error: 5\d\d|ECONNRESET|socket hang up|fetch failed",
                                       re.I)),
    )

    async def command(self, run: Run, prompt: str) -> tuple[list[str], str | None]:
        arguments = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--setting-sources", "project",
            "--strict-mcp-config", "--mcp-config", str(claude_mcp_config(run.folder)),
            "--settings", str(claude_settings(run.folder)), *_rights(run)]
        if run.model:
            arguments += ["--model", run.model]
        if run.effort and run.effort != "none":
            arguments += ["--effort", run.effort]
        if run.session:
            arguments += ["--resume", run.session]
        if run.fork:
            arguments.append("--fork-session")
        return [*arguments, *self.settings.extra_args], self.input_line(prompt)

    def input_line(self, prompt: str, message: str = "") -> str:
        identity = {"uuid": message} if message else {}
        return json.dumps({"type": "user", **identity, "message": {"role": "user", "content": prompt}}) + "\n"

    def environment(self, env: dict[str, str], access: Access = Access()) -> dict[str, str]:  # noqa: B008
        return {**super().environment(env, access), "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"}

    def on_event(self, run: Run, event: dict[str, Any]) -> None:
        kind = event.get("type")
        if kind == "system" and event.get("subtype") == "init":
            run.session_id = event.get("session_id")
            run.settled = False  # a message sent at the very end of a turn gets a turn of its own
        elif kind == "system" and event.get("subtype") == "compact_boundary":
            run.compacted = True
            run.context = Context()
        elif kind == "system" and event.get("subtype") == "background_tasks_changed":  # all of them, each time
            agents = [task.get("task_type") in _AGENTS for task in event.get("tasks") or () if not task.get("ambient")]
            run.agents_left, run.commands_left = any(agents), not all(agents)
        elif kind == "stream_event" and not event.get("parent_tool_use_id"):
            inner = event.get("event") or {}
            if inner.get("type") == "message_start":
                run.model_answers()
                _count_request(run, inner.get("message") or {})
            elif inner.get("type") == "message_delta":
                _count_output(run, inner.get("usage") or {})
            elif (inner.get("delta") or {}).get("type") == "text_delta":
                run.add_text(inner["delta"].get("text", ""))
        elif kind == "assistant":
            _count_request(run, event.get("message") or {}, str(event.get("parent_tool_use_id") or ""))
            if not event.get("parent_tool_use_id"):
                run.anchor = str(event.get("uuid") or run.anchor)
                message = event.get("message") or {}
                usage = message.get("usage")
                if (isinstance(usage, dict) and count(usage.get("input_tokens")) is not None
                        and message.get("model") != _NO_MODEL):
                    keys = ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens")
                    tokens = sum(count(usage.get(key)) or 0 for key in keys)
                    run.context = Context(str(message.get("model") or ""), tokens, estimated=True)
            for block in _blocks(event, "tool_use"):
                run.tool_started(str(block.get("id")), describe(block.get("name"), block.get("input")))
        elif kind == "user":
            for block in _blocks(event, "tool_result"):
                if block.get("tool_use_id") in run.open_tools:
                    run.tool_ended(block["tool_use_id"], ok=not block.get("is_error"))
        elif kind == "command_lifecycle" and event.get("state") == "started":
            run.taken.append(str(event.get("command_uuid")))
        elif kind == "rate_limit_event":
            if isinstance(told := event.get("rate_limit_info"), dict):
                run.usage = self.add_limits(run.usage, told)
        elif kind == "result":
            self._on_result(run, event)

    def _on_result(self, run: Run, event: dict[str, Any]) -> None:
        models = event.get("modelUsage")
        if isinstance(models, dict):
            model = models.get(run.context.model)
            if isinstance(model, dict):
                run.context.limit = count(model.get("contextWindow"))
        _count_result(run, event)
        if event.get("is_error") or event.get("subtype") != "success":
            errors = "; ".join(str(error) for error in event.get("errors") or ())
            run.finish(False, error=errors or str(event.get("result") or event.get("subtype")))
        else:  # another one comes for a message of the last moment, or for what it had left at work
            run.finish(True, text_of(event, "result"), more=True)

    async def login_problem(self) -> str:
        if os.geteuid() == 0:
            return "it refuses to work unattended as root: run suba as a normal user"
        _, output = await self.query("auth", "status")
        try:
            status = json.loads(output)
            logged_in, method = status.get("loggedIn"), status.get("authMethod")
        except (ValueError, AttributeError):
            return "`claude auth status` failed"
        # Not `api_key_helper`: it may come from the user's settings, which our turns do not read.
        return "not logged in" if not logged_in else SIGNED_IN_BY_KEY if method == "api_key" else ""

    async def list_models(self) -> dict[str, str]:
        # The handshake of a session holds the list. Without a message after it, no turn begins.
        hello = json.dumps({"type": "control_request", "request_id": "1", "request": {"subtype": "initialize"}})
        _, output = await self.query(
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--setting-sources", "project", "--strict-mcp-config", stdin=hello + "\n")
        for line in output.splitlines():
            with contextlib.suppress(ValueError, AttributeError):
                models = json.loads(line).get("response", {}).get("response", {}).get("models", [])
                if models:
                    return {model["value"]: model["displayName"] for model in models if model["value"] != "default"}
        return {}

    async def knows_model(self, name: str) -> bool:
        return name.startswith("claude-") or await super().knows_model(name)

    async def forget(self, session: str, folder: Path) -> bool:
        root = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
        # projects/<folder>/<id>.jsonl and <id>/, file-history/<id>/, session-env/<id>/, debug/<id>.txt…
        if re.fullmatch(r"[0-9a-f-]{36}", session):
            remove_all([*root.glob(f"projects/*/{session}*"), *root.glob(f"*/{session}*")])
        if folder.parent == self.paths.incognito:
            code, _ = await self.query("purge", "--yes", str(folder))
            return code == 0
        return True

    async def cut(self, session: str, anchor: str, folder: Path) -> str | None:
        # Any command that is not for the model makes it write the copy. This one costs nothing.
        copy = str(uuid.uuid4())
        code, output = await self.query(
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--setting-sources",
            "project", "--strict-mcp-config", "--resume", session, "--resume-session-at", anchor, "--fork-session",
            "--session-id", copy, stdin=self.input_line("/rename suba"), cwd=folder)
        return copy if code == 0 and copy in output and '"is_error":true' not in output else None

    async def usage(self, reported: Any) -> list[Window]:
        return [Window(_WINDOWS.get(name, name), 100 * float(window["utilization"]), window.get("resetsAt"),
                       at=window["at"]) for name, window in _windows(reported or {}).items()]

    def add_limits(self, known: Any, told: dict[str, Any]) -> dict[str, Any]:
        """An event may be about one of them only, or without how much of it is used."""
        now = time.time()
        former = {name: window for name, window in _windows(known or {}).items()
                  if (seconds(window.get("resetsAt")) or math.inf) > now}  # else it says nothing any more
        # Another turn may have told of one later than this one, which only ends now.
        new = {name: window for name, window in _windows({"observed_at": now, **told}).items()
               if window["at"] >= (former.get(name, {}).get("at") or 0)}
        return {**told, "unifiedWindows": {**former, **new}}


def _windows(told: dict[str, Any]) -> dict[str, dict[str, Any]]:
    """The limits whose use is known, by name, each with the date when it was told."""
    windows = told.get("unifiedWindows")
    found = {name: {"at": told.get("observed_at"), **window}
             for name, window in (windows.items() if isinstance(windows, dict) else ())
             if isinstance(window, dict) and window.get("utilization") is not None}
    name = told.get("rateLimitType") or "limit"  # the one that the event is about, which may not be among the others
    if told.get("utilization") is not None and name not in found and (name in _WINDOWS or not found):
        found[name] = {"at": told.get("observed_at"), "utilization": told["utilization"],
                       "resetsAt": told.get("resetsAt")}
    return found


def _rights(run: Run) -> list[str]:
    """`--tools` is the list of those that exist, and `--allowedTools` of those that need no approval."""
    access, web = run.access, ["WebSearch", "WebFetch"]
    refused = [*_DISALLOWED, *([] if access.web else web), *(f"Read(/{path})" for path in access.private),
               *([] if access.own_agents else ("Agent", "Workflow"))]
    if access.full:
        rights = ["--permission-mode", "bypassPermissions"]
    elif access.read_only:
        rights = ["--permission-mode", "bypassPermissions",
                  "--tools", ",".join(["Read", "Glob", "Grep", *(web if access.web else [])])]
    else:
        servers = json.loads(claude_mcp_config(run.folder).read_text(encoding="utf-8"))["mcpServers"]
        # A rule for an absolute path begins with two slashes.
        allowed = [*(f"Read(/{file})" for file in access.readable), *(web if access.web else []),
                   *(f"mcp__{name}" for name in servers)]
        rights = ["--permission-mode", "dontAsk", "--tools", ",".join(["Read", *(web if access.web else [])]),
                  "--allowedTools", ",".join(allowed)]
    return [*rights, "--disallowedTools", ",".join(refused)]


# What it consumed. Each message comes several times, with the same id and usage, and an output that has only begun.
# A result gives the usage of its own turn, without the agents of the CLI. It also has `modelUsage`, with these agents,
# but for the whole session: that is the usage of the run only when the session is new.


def _count_request(run: Run, message: dict[str, Any], agent: str = "") -> None:
    usage, name = message.get("usage"), message.get("id")
    if not name or not isinstance(usage, dict) or message.get("model") == _NO_MODEL:
        return
    known = run.spent.requests.get((agent, name))
    tokens = _tokens(usage)
    output = max(tokens.output, known[1].output if known else 0)
    run.spent.requests[agent, name] = _model(message.get("model")), replace(tokens, output=output, estimated=True)


def _count_output(run: Run, usage: dict[str, Any]) -> None:
    """The end of the last message: only now does it say how long it is."""
    last = next((key for key in reversed(run.spent.requests) if not key[0]), None)
    if last and (output := count(usage.get("output_tokens"))) is not None:
        model, tokens = run.spent.requests[last]
        run.spent.requests[last] = model, replace(tokens, output=max(tokens.output, output))


def _count_result(run: Run, event: dict[str, Any]) -> None:
    spent, models, usage = run.spent, event.get("modelUsage"), event.get("usage")
    session = {_model(name): _tokens(one) for name, one in models.items() if isinstance(one, dict)} \
        if isinstance(models, dict) else {}
    if run.session is None and any(session.values()):
        spent.totals = session  # it holds those of the former results of this run
        spent.requests.clear()
    elif isinstance(usage, dict) and (tokens := _tokens(usage)):
        spent.add(_model(run.context.model), tokens)
        for key in [key for key in spent.requests if not key[0]]:
            del spent.requests[key]
        spent.partial = spent.partial or run.compacted  # it does not hold the summary either


def _tokens(usage: dict[str, Any]) -> Tokens:
    """`modelUsage` has other names for the same counts."""
    whole, output, read, write = (count(usage.get(name)) or count(usage.get(other)) or 0 for name, other in (
        ("input_tokens", "inputTokens"), ("output_tokens", "outputTokens"),
        ("cache_read_input_tokens", "cacheReadInputTokens"),
        ("cache_creation_input_tokens", "cacheCreationInputTokens")))
    return Tokens(whole, output, read, write)


def _model(name: object) -> str:
    return str(name or "").removesuffix("[1m]")


def _blocks(event: dict[str, Any], kind: str) -> list[dict[str, Any]]:
    content = (event.get("message") or {}).get("content")
    return [block for block in content if block.get("type") == kind] if isinstance(content, list) else []
