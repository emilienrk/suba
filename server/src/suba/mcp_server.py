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
_EFFORT = "none, low, medium, high, xhigh or max. null: the default one"
_WHY = {"type": "string", "description": "For the user, next to what they approve: why you ask, in a few words"}

TOOLS: list[dict[str, Any]] = [
    {
        "name": "show",
        "description": "Show something under your answer, to act on or to look at. checklist: title, items; the user "
                       "checks them at any time. buttons: options, 8 at most; the choice comes as their next message. "
                       "form: title, submit (the button), fields. album: files (absolute paths of images), caption. "
                       "chart: title, kind, unit, x (labels or ISO dates), series. secret: name (capital letters, such "
                       "as MAIL_PASSWORD), why, kind (variable for one line, text for multiline, file for an upload). "
                       "Use the environment variable directly (for file it holds a temporary path). Never read or "
                       "print the contents, or ask for secrets in words.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "type": {"type": "string", "enum": ["checklist", "buttons", "form", "album", "chart", "secret"]},
                "title": {"type": "string"}, "items": _TEXTS, "options": _TEXTS, "files": _TEXTS,
                "caption": {"type": "string"}, "submit": {"type": "string"}, "name": {"type": "string"},
                "why": {"type": "string"}, "unit": {"type": "string"}, "x": _TEXTS,
                "kind": {"type": "string", "enum": ["bar", "line", "area", "point", "pie", "variable", "text", "file"]},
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
        "description": "Tasks and reminders. For a manual run or an iPhone trigger, set schedule to @ondemand. "
                       "Only the user can set up the automation in Raccourcis with « Lancer une tâche ».\n"
                       "Give one of three.\n"
                       "- text: a reminder, when they only have to be told something (\"remind me to…\"), even if they "
                       "want to talk about it then. They read it word for word, without any agent or quota: write to "
                       "them, never an instruction to yourself.\n"
                       "- prompt: when something has to be done or checked at that time: look up, write, compare, or "
                       "a condition (\"if it does not rain\"). Each run wakes an agent in a new session, and its "
                       "answer is shown to the user: the prompt must stand on its own.\n"
                       "- command: the same without any judgment to make. A shell command, without any agent or "
                       "quota: what it prints is shown as it is, nothing when it prints nothing, and its stderr when "
                       "it fails. The output is shown as Markdown: put aligned columns and raw text between ``` "
                       "lines.\n"
                       "List them before you change one, or say that there is none. What has a date stays in the "
                       "user's list once it ran, until they are done with it: done when they say so, delete only for "
                       "what they do not want any more.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["create", "list", "run", "update", "pause", "resume",
                                                       "done", "delete"]},
                "name": {"type": "string", "description": "Short name (create, update)"},
                "schedule": {"type": "string", "description": "In the user's time zone: a cron expression such as "
                             "\"0 8 * * 1-5\", a date such as \"2026-01-31 18:00\" to run once, or \"@ondemand\" "
                             "for Suba or Raccourcis only (create, update)"},
                "prompt": {"type": "string", "description": "What to do at each run (create, update)"},
                "command": {"type": "string", "description": "Instead of a prompt: a bash command, 10 minutes at most. "
                            "It must end with 0 when all is well, or it is shown as a failure: with nothing to say, "
                            "`test … && echo …` and `grep` do not. Write `if …; then echo …; fi` (create, update)"},
                "text": {"type": "string", "description": "Instead of a prompt: a reminder, in the user's language, "
                         "with what they need to know of its subject (create, update)"},
                "agent": {"type": "string", "description": "The id of another agent than you, only if the user wants "
                          "it (create, update)"},
                "ring": {"type": "boolean", "description": "Whether the iPhone rings for a result. By default, only "
                         "for one-off tasks, commands and reminders: set it for a recurring alert (create, update)"},
                "own": {"type": "boolean", "description": "Only with a date. By default, the answer comes in this "
                        "conversation. True: it has a conversation of its own, named after the task. A prompt for "
                        "another agent always has its own, and so has each prompt or command when you create several "
                        "in one turn (create, update)"},
                "runs": {"type": "string", "enum": ["apart", "together", "following"], "description":
                         "Leave it out, but in two cases. \"following\": the user wants each run to go on from the "
                         "previous ones, or to be compared with them. All are then in one conversation, and each is "
                         "given what was said there lately, their replies included. \"together\": they ask for all the "
                         "runs in one conversation, where each still knows nothing of the others. By default, each "
                         "has its own, \"apart\", and a reminder keeps to one (create, update)"},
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
        "description": "Act on the user's iPhone: their reminders, in Apple's Reminders app, their calendar, "
                       "their location. What changes anything, and the location, wait for their approval, 10 minutes "
                       "at most.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["add_reminder", "change_reminder", "complete_reminder",
                                                      "delete_reminder", "list_reminders", "add_event", "list_events",
                                                      "location"]},
                "id": {"type": "string", "description": "Of a reminder, from list_reminders (change_reminder, "
                       "complete_reminder, delete_reminder), with its present title in `title`"},
                "new_title": {"type": "string", "description": "change_reminder only. Of the others, give only what "
                              "changes"},
                "repeat": {"type": "string", "description": "add_reminder and change_reminder: FREQ, INTERVAL, BYDAY "
                           "and UNTIL of iCalendar, in this order, such as \"FREQ=DAILY\" or "
                           "\"FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH\". \"none\" stops it (change_reminder)"},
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
    {
        "name": "conversations",
        "description": "The user's conversations in the app. list: the latest first, 40 at a time. change: what you "
                       "give, for all the ids. These wait for the user's approval in the app, 10 minutes at most: "
                       "delete; write, in the user's place, in one conversation, or in a new one with an agent; stop "
                       "its work; resume its last answer, which failed or was cut. To read or search what was said, "
                       "use `history`. The locked ones are not for you.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["list", "change", "delete", "write", "stop", "resume"]},
                "ids": {**_TEXTS, "description": "From list, or \"this\" for the one that you are in (all but list)"},
                "query": {"type": "string", "description": "Words of the title (list)"},
                "archived": {"type": "boolean", "description": "Only the archived ones (list), or to archive (change)"},
                "agent": {"type": "string", "description": "The id of an agent: whose conversations (list), who goes "
                          "on with them (change), who answers a new one (write)"},
                "title": {"type": "string", "description": "(change)"},
                "pinned": {"type": "boolean", "description": "(change)"},
                "backend": {"type": ["string", "null"], "description": "Instead of its agent's, null for the agent's "
                            "(change)"},
                "model": {"type": ["string", "null"], "description": "Of this backend (change)"},
                "effort": {"type": ["string", "null"], "description": f"{_EFFORT} (change)"},
                "text": {"type": "string", "description": "The message (write)"},
                "before": {"type": "number", "description": "What the end of a list says, for the next page"},
                "why": _WHY,
            },
            "required": ["action"],
        },
    },
    {
        "name": "files",
        "description": "The files of the conversations. list: the latest first, 40 at a time, and all the folders. "
                       "move: puts files in a folder, which exists as long as something is in it.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["list", "move"]},
                "query": {"type": "string", "description": "A part of the name (list)"},
                "kind": {"type": "string", "enum": ["image", "video", "audio", "voice", "page", "document"]},
                "folder": {"type": ["string", "null"], "description": "Only this one (list), or where they go, null "
                           "for no folder (move)"},
                "ids": {**_TEXTS, "description": "From list (move)"},
                "from_folder": {"type": "string", "description": "Instead of ids: all the files of a folder, to "
                                "rename it (move)"},
                "before": {"type": "number", "description": "What the end of a list says, for the next page"},
            },
            "required": ["action"],
        },
    },
    {
        "name": "agents",
        "description": "The agents of the app, you included. get: all the settings of one, by the names that create "
                       "and change take. create, change (only what you give) and delete wait for the user's approval "
                       "in the app, 10 minutes at most. Without a word on its rights, a new one has the web and the "
                       "general memory, and no terminal.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["list", "get", "create", "change", "delete"]},
                "id": {"type": "string", "description": "From list (get, change, delete)"},
                "name": {"type": "string"},
                "description": {"type": "string", "description": "What it is for, in a few words"},
                "instructions": {"type": "string", "description": "How it speaks, what it knows, what it never does: "
                                 "the whole text, which replaces the former one"},
                "backend": {"type": "string", "enum": ["claude", "agy", "opencode", "codex"]},
                "model": {"type": ["string", "null"], "description": "From `server`, engines. null: the default one"},
                "effort": {"type": ["string", "null"], "description": _EFFORT},
                "folder": {"type": ["string", "null"], "description": "Where it works on the server"},
                "voice": {"type": ["string", "null"], "description": "From `server`, voices"},
                "terminal": {"type": "boolean", "description": "Commands and files, with all the user's rights"},
                "web": {"type": "boolean"},
                "memory": {"type": "boolean", "description": "Reads the general memory"},
                "memory_write": {"type": "boolean", "description": "Writes there what it learns"},
                "own_memory": {"type": "boolean", "description": "Keeps what it learns for itself"},
                "phone": {"type": "boolean", "description": "The user's reminders, calendar and location"},
                "autonomous": {"type": "boolean", "description": "Acts without asking"},
                "secrets": {**_TEXTS, "description": "The names of all those that it has. For a new secret: `show`"},
                "mcp_servers": {"type": ["array", "null"], "items": {"type": "string"}, "description": "The names of "
                                "all those that it has, null for every one"},
                "skills": {"type": ["array", "null"], "items": {"type": "string"}, "description": "The same"},
                "symbol": {"type": "string", "description": "Of its avatar, an SF Symbol: sparkle, book, dumbbell, "
                           "fork.knife, cart, creditcard, envelope, house, server.rack…"},
                "color": {"type": "string", "description": "Of its avatar, such as #0f766e"},
                "position": {"type": "integer", "description": "In the list, from 0: the first is the default agent"},
                "why": _WHY,
            },
            "required": ["action"],
        },
    },
    {
        "name": "memory",
        "description": "What the app remembers of the user, one fact a line. list: the files that are open to you, and "
                       "what the server changed there. change: one fact, and undo: one of these changes. Both wait "
                       "for the user's approval in the app, 10 minutes at most.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["list", "change", "undo"]},
                "file": {"type": "string", "enum": ["USER.md", "MEMORY.md", "OWN_MEMORY.md"]},
                "before": {"type": "string", "description": "The exact line to replace, nothing to add one (change)"},
                "after": {"type": "string", "description": "The new line, without a bullet, nothing to remove it "
                          "(change)"},
                "id": {"type": "string", "description": "Of a change, from list (undo)"},
                "why": _WHY,
            },
            "required": ["action"],
        },
    },
    {
        "name": "server",
        "description": "The server of the app. status, check (what is wrong with it), usage (of the subscriptions), "
                       "engines (the CLIs and their models), tools (the MCP servers and the skills), voices, secrets "
                       "(their names, and who has them). These wait for the user's approval in the app, 10 minutes at "
                       "most: add_mcp_server (by its url, or its command), remove_mcp_server, delete_secret, "
                       "change_settings, update (the CLIs and the server).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["status", "check", "usage", "engines", "tools", "voices",
                                                       "secrets", "add_mcp_server", "remove_mcp_server",
                                                       "delete_secret", "change_settings", "update"]},
                "language": {"type": "string", "description": "Such as fr (voices)"},
                "name": {"type": "string", "description": "Of the MCP server or of the secret"},
                "url": {"type": "string", "description": "Such as https://mail.example/mcp (add_mcp_server)"},
                "command": {"type": "string", "description": "Instead of a url: the program that the server starts, "
                            "such as npx (add_mcp_server)"},
                "args": {**_TEXTS, "description": "Of the command, one by one (add_mcp_server)"},
                "env": {**_TEXTS, "description": "For the command: NAME=value, or NAME=${SECRET} for a secret, never "
                        "its value (add_mcp_server)"},
                "headers": {**_TEXTS, "description": "For the url: \"Authorization: Bearer ${SECRET}\" "
                            "(add_mcp_server)"},
                "backends": {**_TEXTS, "description": "The CLIs that get it, every one by default (add_mcp_server)"},
                "archive_after_days": {"type": ["integer", "null"], "description": "When a conversation without "
                                       "activity is archived, null for never (change_settings)"},
                "why": _WHY,
            },
            "required": ["action"],
        },
    },
    {
        "name": "delegate",
        "description": "Your sub-agents: yourself, each one in a conversation of its own, that the user can open and "
                       "write to. start: a new one, with its mission. write: more for one of them, which knows all it "
                       "did so far. Neither waits: finish your turn, and you are woken once, with the results, when "
                       "none of them is at work any more. 4 at once at most. stop. list. read: the last answer of "
                       "one, when its result was cut.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["start", "write", "stop", "list", "read"]},
                "title": {"type": "string", "description": "Of the mission, two to five words in the user's language "
                          "(start)"},
                "text": {"type": "string", "description": "The mission (start) or the message (write): all that it has "
                         "to know, since it sees nothing of this conversation"},
                "id": {"type": "string", "description": "Of a sub-agent (write, stop, read)"},
                "backend": {"type": "string", "enum": ["claude", "agy", "opencode", "codex"], "description": "Another "
                            "engine than yours, only when the user asks for it (start)"},
                "model": {"type": "string", "description": "Only when the user names one (start)"},
                "effort": {"type": "string", "enum": ["none", "low", "medium", "high", "xhigh", "max"], "description":
                           "Yours by default (start)"},
                "from": {"type": "integer", "description": "The character to go on from (read)"},
            },
            "required": ["action"],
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
