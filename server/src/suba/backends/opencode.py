"""opencode v2 (`opencode run`)."""

import asyncio
import json
import re
from datetime import datetime
from pathlib import Path
from typing import Any, ClassVar
from urllib.parse import quote

from ..agents import opencode_rules
from ..config import Config
from ..paths import Paths, opencode_data
from ..run import Access, Failure, Run
from ..usage import Context, Tokens, Window, count
from .base import Backend, describe, rewrite_database, text_of

_CONFIG = "OPENCODE_CONFIG_CONTENT"
_COMPATIBLE = "@opencode/ai/providers/openai-compatible"
_GO = "opencode-go"  # the provider of the models that this subscription pays for
_NO_VARIANT = re.compile(r"Variant unavailable for (\S+): (\S+)")


class OpenCode(Backend):
    name = "opencode"
    label = "opencode"
    can_fork = True
    installer = "https://opencode.ai/v2/install"
    oldest_version = 2
    has_providers = True
    # Accounts that sign in with a link. For the API keys, see providers.py.
    logins: ClassVar = {
        "OpenCode": ("auth", "login", "--standalone", "opencode", "--method", "device"),
        "ChatGPT": ("auth", "login", "--standalone", "openai", "--method", "chatgpt-headless"),
        "GitHub Copilot": ("auth", "login", "--standalone", "github-copilot", "--answer", "deploymentType=github.com"),
        "xAI": ("auth", "login", "--standalone", "xai", "--method", "device"),
    }
    update_command = ("upgrade",)
    failures = (
        (Failure.TRANSIENT, _NO_VARIANT),  # run again without the effort, see on_event
        (Failure.LOST, re.compile(r"Session not found|context.{0,20}(?:overflow|exceeded|too long)", re.I)),
        (Failure.QUOTA, re.compile(r"provider\.(?:quota|rate-limit|free-limit|go-limit)|rate.?limit|usage limit|quota"
                                   r"|Insufficient Balance|HTTP 4(?:29|02)", re.I)),
        (Failure.LOGIN, re.compile(r"provider\.auth|HTTP 401|invalid api key|authentication", re.I)),
        (Failure.TRANSIENT, re.compile(r"HTTP 5\d\d|overloaded|ECONNRESET|socket hang up|fetch failed|timed? ?out",
                                       re.I)),
    )

    def __init__(self, config: Config, paths: Paths) -> None:
        super().__init__(config, paths)
        self._missing_variants: set[str] = set()  # "model#effort" that opencode refused

    async def command(self, run: Run, prompt: str) -> tuple[list[str], str | None]:
        arguments = ["run", "--standalone", "--format", "json", "--auto"]
        if run.model:
            # The effort can only be given with a model.
            with_effort = f"{run.model}#{run.effort}"
            plain = not run.effort or "#" in run.model or with_effort in self._missing_variants
            arguments += ["--model", run.model if plain else with_effort]
        if run.session:
            arguments += ["--session", run.session]
            if run.fork:
                arguments.append("--fork")
        else:
            # Without a title, opencode asks the model for one.
            arguments += ["--title", f"suba {datetime.now():%Y-%m-%d %H:%M}"]
        return [*arguments, *self.settings.extra_args], prompt

    def environment(self, env: dict[str, str], access: Access = Access()) -> dict[str, str]:  # noqa: B008
        env = {**super().environment(env, access), "OPENCODE_DISABLE_CLAUDE_CODE": "1"}
        if config := self._config(env.get(_CONFIG), access):
            env[_CONFIG] = config
        return env

    def _config(self, given: str | None, access: Access) -> str | None:
        """What no file of opencode says: the files of this conversation, and the providers that the user added here.

        What is denied is in the generated file, so that nothing opens up if opencode stops reading this variable, which
        its documentation does not mention. One that the server was given stays, but for the rules of a conversation."""
        added = self.added_providers()
        if access.readable and not access.full and not access.read_only:
            rules = opencode_rules(access)
            for file in access.readable:
                if (resource := self._resource(file)) == file:  # elsewhere: opencode asks for its folder first
                    folder = f"{Path(file).parent}/*"
                    rules.append({"action": "external_directory", "resource": folder, "effect": "allow"})
                rules.append({"action": "read", "resource": resource, "effect": "allow"})
            config: Any = {"permissions": rules}
        elif not added:
            return given
        else:
            try:
                config = json.loads(given or "{}")
            except ValueError:  # it may have comments
                return given
        if added and isinstance(config, dict):
            config["providers"] = {**(config.get("providers") or {}), **{
                identifier: {"name": one["name"], "package": _COMPATIBLE, "settings": {"baseURL": one["url"]},
                             "models": {model: {} for model in one["models"]}} for identifier, one in added.items()}}
        return json.dumps(config)

    def _resource(self, file: str) -> str:
        """What its rules call a file: from the folder of the agent, where it works, when the file is in there."""
        path = Path(file)
        if not path.is_relative_to(self.paths.agents):
            return file
        return str(Path(*path.relative_to(self.paths.agents).parts[1:]))

    def on_event(self, run: Run, event: dict[str, Any]) -> None:
        kind, part = event.get("type"), event.get("part") or {}
        run.session_id = run.session_id or event.get("sessionID") or None
        if kind == "step_start":
            run.step += 1
            run.settled = False
        elif kind == "text":
            separator = "\n\n" if run.texts.get(run.step) else ""
            run.add_text(separator + text_of(part, "text"))
        elif kind == "tool_use":
            state = part.get("state") or {}
            action = describe(part.get("tool"), state.get("input"))
            run.tool_ended(str(part.get("id")), ok=state.get("status") != "error", action=action)
            run.spent.partial = run.spent.partial or action.kind == "agent"  # its agents have sessions of their own
            run.at_boundary = False  # other calls of the same step may still run
        elif kind == "step_finish":
            tokens = part.get("tokens")
            if isinstance(tokens, dict):
                run.spent.add((run.model or "").partition("#")[0], _tokens(tokens))
            if isinstance(tokens, dict) and (used := count(tokens.get("input"))) is not None:
                cache = tokens.get("cache")
                if isinstance(cache, dict):
                    used += (count(cache.get("read")) or 0) + (count(cache.get("write")) or 0)
                run.context = Context(tokens=used + (count(tokens.get("output")) or 0), estimated=True)
            if part.get("reason") == "tool-calls":
                run.at_boundary = True
            else:
                run.finish(True, run.texts.get(run.step, ""))
        elif kind == "background_wait":
            # opencode waits for its background jobs. A shell may be a server that never ends: only wait for agents.
            run.settled = run.settled and all(job.get("kind") == "shell" for job in event.get("jobs") or ())
        elif kind == "error":
            self._on_error(run, event.get("error") or {})

    def _on_error(self, run: Run, error: dict[str, Any]) -> None:
        text = f"{error.get('message') or 'unknown error'} ({error.get('type')})"
        if error.get("status"):
            text += f" HTTP {error['status']}"
        if missing := _NO_VARIANT.search(text):
            self._missing_variants.add(f"{missing[1]}#{missing[2]}")
        run.finish(False, error=text)

    async def login_problem(self) -> str:
        return "" if await self.models(fresh=True) else "no model available: not logged in"

    async def api(self, path: str) -> dict[str, Any] | None:
        """None when it does not answer."""
        code, output = await self.query("api", "GET", f"/api/experimental/{path}", "--standalone", timeout=8)
        if code != 0:
            return None
        data = json.loads(output).get("data")
        return data if isinstance(data, dict) else {}

    async def forget(self, session: str, folder: Path) -> bool:
        code, output = await self.query("session", "delete", session, "--standalone")
        if code != 0 and "not found" not in output.lower():
            return False
        # Its database keeps the text of what it deletes until its pages are written again.
        return await asyncio.to_thread(rewrite_database, opencode_data() / "opencode.db")

    async def usage(self, reported: Any) -> list[Window]:
        if (limits := await self.api("usage/limits")) is None:
            raise OSError("opencode does not give its limits")
        go = limits.get("go") or {}
        return [Window(f"Go · {label}", float(go[key]["percent"]), go[key].get("resetsAt"), scope=_GO)
                for key, label in (("rolling", "5 h"), ("weekly", "week"), ("monthly", "month")) if go.get(key)]

    def family(self, model: str) -> str:
        provider, slash, _ = model.partition("/")
        return provider if slash else ""

    async def context(self, session: str) -> Context | None:
        data = await self.api(f"session/{quote(session, safe='')}/context/usage") or {}
        window = data.get("window") or {}
        measured = count(window.get("measured"))
        estimated = count(data.get("estimatedTotal"))
        if not measured and not estimated:
            return None
        model = window.get("model") or {}
        name = f"{model['providerID']}/{model['id']}" if model else ""
        return Context(name, measured or estimated, count(window.get("limit")), estimated=not measured)

    async def list_models(self) -> dict[str, str]:
        code, output = await self.query("models", "--standalone")
        lines = [line.strip() for line in output.splitlines()] if code == 0 else []
        return {line: line for line in lines if re.fullmatch(r"\S+/\S+", line)}


def _tokens(step: dict[str, Any]) -> Tokens:
    """Those of one step, which is one request. Its reasoning is not in its output, nor its cache in its input."""
    cache = step.get("cache")
    cache = cache if isinstance(cache, dict) else {}
    return Tokens(count(step.get("input")) or 0, (count(step.get("output")) or 0) + (count(step.get("reasoning")) or 0),
                  count(cache.get("read")) or 0, count(cache.get("write")) or 0)
