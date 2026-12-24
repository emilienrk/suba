"""The `suba` MCP server that every CLI starts: python -m suba.mcp_server <agent> <home> <tools>.

A thin proxy from stdio JSON-RPC to the server's socket. It holds no secret and no state."""

import contextlib
import json
import os
import sys
import threading
from pathlib import Path
from typing import Any

from .ipc import request
from .paths import Paths

_TIMEOUT_S = 650
_PROTOCOL = "2025-06-18"

_TEXTS = {"type": "array", "items": {"type": "string"}}

TOOLS: list[dict[str, Any]] = [
    {
        "name": "show",
        "description": "Show something under your answer, to act on or to look at. checklist: title, items; the user "
                       "checks them at any time. buttons: options, 8 at most; the choice comes as their next message. "
                       "form: title, submit (the button), fields. album: files (absolute paths of images), caption. "
                       "chart: title, kind, unit, x (labels or ISO dates), series. secret: name (capital letters, such "
                       "as MAIL_PASSWORD), why; the user types it in a hidden field, and you get it as an environment "
                       "variable without ever seeing it: never ask for a secret in words.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "type": {"type": "string", "enum": ["checklist", "buttons", "form", "album", "chart", "secret"]},
                "title": {"type": "string"}, "items": _TEXTS, "options": _TEXTS, "files": _TEXTS,
                "caption": {"type": "string"}, "submit": {"type": "string"}, "name": {"type": "string"},
                "why": {"type": "string"}, "unit": {"type": "string"}, "x": _TEXTS,
                "kind": {"type": "string", "enum": ["bar", "line", "area", "point", "pie"]},
                "series": {"type": "array", "items": {"type": "object", "properties": {
                    "name": {"type": "string"}, "values": {"type": "array", "items": {"type": ["number", "null"]}}},
                    "required": ["name", "values"]}},
                "fields": {"type": "array", "items": {"type": "object", "properties": {
                    "id": {"type": "string"}, "label": {"type": "string"},
                    "type": {"type": "string", "enum": ["text", "long_text", "number", "date", "time", "choice",
                                                        "choices", "toggle"]},
                    "options": {**_TEXTS, "description": "For choice and choices"},
                    "required": {"type": "boolean"}, "value": {"description": "What it holds at first"}},
                    "required": ["id", "label"]}},
            },
            "required": ["type"],
        },
    },
    {
        "name": "task",
        "description": "Scheduled tasks. With a prompt, each run wakes an agent in a new session, and its answer is "
                       "shown to the user: the prompt must stand on its own. With a command, each run is a shell "
                       "command without any agent or quota: what it prints is shown as it is, nothing when it prints "
                       "nothing, and its stderr when it fails. The output is shown as Markdown: put aligned columns "
                       "and raw text between ``` lines. Prefer a command when no judgment is needed.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["create", "list", "run", "update", "pause", "resume",
                                                       "delete"]},
                "name": {"type": "string", "description": "Short name (create, update)"},
                "schedule": {"type": "string", "description": "In the user's time zone: a cron expression such as "
                             "\"0 8 * * 1-5\", or a date such as \"2026-01-31 18:00\" to run once (create, "
                             "update)"},
                "prompt": {"type": "string", "description": "What to do at each run (create, update)"},
                "command": {"type": "string", "description": "Instead of a prompt: a bash command, 10 minutes at most "
                            "(create, update)"},
                "agent": {"type": "string", "description": "The id of another agent than you, only if the user wants "
                          "it (create, update)"},
                "ring": {"type": "boolean", "description": "Whether the iPhone rings for a result. By default, only "
                         "for one-off tasks and commands: set it for a recurring reminder or alert (create, update)"},
                "runs": {"type": "string", "enum": ["apart", "together", "following"], "description":
                         "\"apart\", by default: each run has a conversation of its own and knows nothing of the "
                         "others. \"following\", when a run needs the previous ones (\"compare with yesterday\", "
                         "\"what has changed\", \"the next lesson\"): all in one conversation, and each is given "
                         "what was said there lately, the user's replies included. \"together\", only if the user "
                         "wants everything in one place: one conversation too, but each run knows nothing of what is "
                         "above it (create, update)"},
                "id": {"type": "string", "description": "The task's id, from list (every other action)"},
            },
            "required": ["action"],
        },
    },
    {
        "name": "ask_user",
        "description": "Ask the user a question and wait for the answer, 10 minutes at most. No answer means no.",
        "inputSchema": {
            "type": "object",
            "properties": {"question": {"type": "string"},
                           "options": {**_TEXTS, "description": "Buttons, 8 at most. The user can also write."}},
            "required": ["question"],
        },
    },
    {
        "name": "send",
        "description": "Send the user a message or a file now, during long work. Your final answer is sent anyway: do "
                       "not repeat it here.",
        "inputSchema": {
            "type": "object",
            "properties": {"text": {"type": "string"}, "file": {"type": "string", "description": "Absolute path"}},
        },
    },
    {
        "name": "iphone",
        "description": "Act on the user's iPhone: their reminders, their calendar, their location. Additions and the "
                       "location wait for their approval, 10 minutes at most.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["add_reminder", "list_reminders", "add_event", "list_events",
                                                      "location"]},
                "title": {"type": "string"}, "notes": {"type": "string"},
                "list": {"type": "string", "description": "The list of reminders, or the calendar"},
                "start": {"type": "string", "description": "ISO date and time: when a reminder is due, when an event "
                          "begins, or the beginning of what to list"},
                "end": {"type": "string", "description": "ISO date and time"},
                "place": {"type": "string"},
            },
            "required": ["action"],
        },
    },
    {
        "name": "history",
        "description": "The user's past conversations: your instructions say with whom. With a query, "
                       "finds the titles and messages that hold all its words, or words that begin like them, the "
                       "latest first. With a conversation from these results, gives its text.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "A few words"},
                "conversation": {"type": "string", "description": "The id of a conversation, instead of a query"},
            },
        },
    },
]

_write_lock = threading.Lock()


def main() -> None:
    agent, paths, names = sys.argv[1], Paths(Path(sys.argv[2])), sys.argv[3].split(",")
    for line in sys.stdin:
        try:
            message = json.loads(line)
        except ValueError:
            _send({"id": None, "error": {"code": -32700, "message": "Parse error"}})
            continue
        if message.get("method") == "tools/call":
            # A tool may take a while: other requests must still be answered meanwhile.
            threading.Thread(target=_call_tool, args=(agent, paths, message), daemon=True).start()
        elif "id" in message and "method" in message:
            _send({"id": message["id"], **_answer(message, names)})


def _answer(message: dict[str, Any], names: list[str]) -> dict[str, Any]:
    method = message["method"]
    if method == "initialize":
        version = (message.get("params") or {}).get("protocolVersion", _PROTOCOL)
        return {"result": {"protocolVersion": version, "capabilities": {"tools": {}},
                           "serverInfo": {"name": "suba", "version": "1"}}}
    if method == "tools/list":
        return {"result": {"tools": [tool for tool in TOOLS if tool["name"] in names]}}
    if method == "ping":
        return {"result": {}}
    return {"error": {"code": -32601, "message": f"Method not found: {method}"}}


def _call_tool(agent: str, paths: Paths, message: dict[str, Any]) -> None:
    params = message.get("params") or {}
    try:
        answer = request(paths.socket, {
            "op": params.get("name"), "agent": agent, "turn": os.environ.get("AGENT_TURN_ID", ""),
            "arguments": params.get("arguments") or {}}, _TIMEOUT_S)
        text, failed = str(answer.get("error") or answer.get("text")), "error" in answer
    except (OSError, ValueError) as error:
        text, failed = f"suba cannot be reached: {error}", True
    _send({"id": message.get("id"), "result": {"content": [{"type": "text", "text": text}], "isError": failed}})


def _send(message: dict[str, Any]) -> None:
    """Straight to the output, without Python's buffer: a thread that still holds its lock when the CLI closes our input
    makes the interpreter crash at its exit, on Linux."""
    data = json.dumps({"jsonrpc": "2.0", **message}).encode() + b"\n"
    with _write_lock, contextlib.suppress(BrokenPipeError):  # the CLI is gone
        while data:
            data = data[os.write(sys.stdout.fileno(), data):]


if __name__ == "__main__":
    main()
