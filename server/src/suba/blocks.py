"""The parts of a message that the user can act on: what an agent may put in them, and what an answer means."""

import re
from dataclasses import asdict, dataclass, field
from typing import Any, Literal

from .shapes import ShapeError, build

MAX_OPTIONS = 8
_TEXT_CHARS = 4000
# What the iPhone takes of an iCalendar rule, in the order in which it is given to it.
_RULE = {"FREQ": r"DAILY|WEEKLY|MONTHLY|YEARLY", "INTERVAL": r"[1-9]\d{0,2}",
         "BYDAY": r"(MO|TU|WE|TH|FR|SA|SU)(,(MO|TU|WE|TH|FR|SA|SU))*", "UNTIL": r"\d{8}"}
_KNOWN_REMINDER = ("change_reminder", "complete_reminder", "delete_reminder")


@dataclass
class Checklist:
    items: list[str]
    title: str = ""


@dataclass
class Buttons:
    options: list[str]


@dataclass
class Field:
    id: str
    label: str
    type: Literal["text", "long_text", "number", "date", "time", "choice", "choices", "toggle"] = "text"
    options: list[str] = field(default_factory=list)
    required: bool = False
    value: Any = None


@dataclass
class Form:
    fields: list[Field]
    title: str = ""
    submit: str = ""


@dataclass
class Album:
    files: list[str]
    caption: str = ""


@dataclass
class Series:
    name: str
    values: list[float | None]


@dataclass
class Chart:
    kind: Literal["bar", "line", "area", "point", "pie"]
    x: list[str]
    series: list[Series]
    title: str = ""
    unit: str = ""


@dataclass
class Secret:
    name: str
    kind: Literal["variable", "text", "file"] = "variable"
    why: str = ""


@dataclass
class Question:
    question: str
    options: list[str] = field(default_factory=list)


@dataclass
class Phone:
    action: Literal["add_reminder", "change_reminder", "complete_reminder", "delete_reminder", "list_reminders",
                    "add_event", "list_events", "location"]
    title: str = ""
    notes: str = ""
    list: str = ""
    start: str = ""
    end: str = ""
    place: str = ""
    repeat: str = ""
    id: str = ""  # of a reminder that is already there. The iPhone checks that `title` is its own: the user reads that
    new_title: str = ""


@dataclass
class Change:
    """Of long texts, only the lines that differ. `before` is null for what was not there, and `after` for what goes."""
    field: str
    before: Any = None
    after: Any = None


@dataclass
class Approval:
    """Written by the server alone, from what is true: an agent has no way to choose these words, but `why`."""
    action: str
    name: str = ""  # of what it is about
    agent: str | None = None  # the id of the one that it is about
    changes: list[Change] = field(default_factory=list)
    conversations: list[dict[str, Any]] = field(default_factory=list)  # title, agent, messages, active_at
    deletes: bool = False  # something is lost for good
    why: str = ""  # in the words of the agent that asks


SHOWN: dict[str, Any] = {"checklist": Checklist, "buttons": Buttons, "form": Form, "album": Album, "chart": Chart,
                         "secret": Secret}
_KINDS: dict[str, Any] = {**SHOWN, "question": Question, "phone": Phone}
ASKING = ("question", "phone", "approval")  # the agent waits for their answer, in the middle of its work
WAKING = ("buttons", "form")  # their answer is for the agent, and so it wakes it


def check(kind: str, raw: dict[str, Any]) -> dict[str, Any]:
    """The block's data, complete. Raises ValueError with what the agent has to correct."""
    if kind not in _KINDS:
        raise ShapeError(f"unknown type {kind!r} (known: {', '.join(SHOWN)})")
    data: dict[str, Any] = asdict(build(_KINDS[kind], raw))
    options = data.get("options")
    if options is not None and len(options) > MAX_OPTIONS:
        raise ShapeError(f"options: {MAX_OPTIONS} at most")
    if kind == "buttons" and not options:
        raise ShapeError("options: at least one")
    needed = {"checklist": ("items",), "form": ("fields",), "album": ("files",), "chart": ("x", "series")}
    for name in needed.get(kind, ()):
        if not data[name]:
            raise ShapeError(f"{name}: at least one")
    if kind == "phone":
        _check_phone(data)
    if kind == "chart":
        for series in data["series"]:
            if len(series["values"]) != len(data["x"]):
                raise ShapeError(f"series {series['name']!r}: as many values as x, {len(data['x'])}")
    if kind == "form":
        if len({one["id"] for one in data["fields"]}) != len(data["fields"]):
            raise ShapeError("fields: each one needs its own id")
        for one in data["fields"]:
            if (one["type"] in ("choice", "choices")) != bool(one["options"]):
                raise ShapeError(f"fields: {one['id']}: options go with the types choice and choices")
    return data


def _rule(text: str) -> str:
    """The same rule as the iPhone reads it. Raises ValueError."""
    parts = [part.partition("=") for part in text.strip().upper().removeprefix("RRULE:").strip(";").split(";")]
    rule = {name: value.partition("T")[0].replace("-", "") if name == "UNTIL" else value for name, _, value in parts}
    if "FREQ" not in rule or len(rule) != len(parts) or not all(
            name in _RULE and re.fullmatch(_RULE[name], value) for name, value in rule.items()):
        raise ShapeError("repeat: expected a rule such as FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH;UNTIL=20270131, with "
                         "only these parts")
    return ";".join(f"{name}={rule[name]}" for name in _RULE if name in rule)


def _check_phone(data: dict[str, Any]) -> None:
    action = data["action"]
    if data["repeat"].strip().lower() == "none":
        data["repeat"] = "none" if action == "change_reminder" else ""
    elif data["repeat"]:
        data["repeat"] = _rule(data["repeat"])
    rule = data["repeat"]
    if action in _KNOWN_REMINDER and not (data["id"] and data["title"]):
        raise ShapeError(f"{action}: give the id and the title of the reminder, from list_reminders")
    changes = ("start", "notes", "list", "repeat", "new_title")
    if action == "change_reminder" and not any(data[name] for name in changes):
        raise ShapeError("change_reminder: give what changes: start, notes, list, repeat or new_title")
    if rule and action not in ("add_reminder", "change_reminder"):
        raise ShapeError("repeat: only for add_reminder and change_reminder")
    if rule and action == "add_reminder" and not data["start"]:
        raise ShapeError("repeat: give start too, the first time")


@dataclass(frozen=True)
class Answer:
    state: dict[str, Any]
    words: str = ""  # what the user's message says, when there is one
    closes: bool = True


def answer(kind: str, data: dict[str, Any], raw: dict[str, Any]) -> Answer:
    """What the user did with a block. Raises ValueError. A secret's value is handled before, and never comes here."""
    if kind == "checklist":
        done = raw.get("done")
        if not isinstance(done, list) or not all(type(n) is int and 0 <= n < len(data["items"]) for n in done):
            raise ShapeError("done: expected the numbers of the items that are done")
        return Answer({"done": sorted(set(done))}, closes=False)
    if kind in ("buttons", "question") and "option" in raw:
        option = raw["option"]
        if type(option) is not int or not 0 <= option < len(data["options"]):
            raise ShapeError("option: expected the number of an option")
        return Answer({"option": option}, data["options"][option])
    if kind == "question" and isinstance(raw.get("text"), str) and raw["text"].strip():
        return Answer({"text": raw["text"]}, raw["text"])
    if kind == "form" and isinstance(raw.get("values"), dict):
        return _filled(data, raw["values"])
    if kind == "phone":
        if raw.get("refused") is True:
            return Answer({"refused": True}, "The user refused.")
        if isinstance(raw.get("error"), str):
            return Answer({"error": raw["error"][:500]}, f"The iPhone could not do it: {raw['error'][:500]}")
        if isinstance(raw.get("result"), dict):
            return Answer({"result": raw["result"]}, f"Done. The iPhone answered: {raw['result']}")
    if kind == "approval":  # nothing but these: no text is ever an approval
        for choice in ("approved", "refused"):
            if raw.get(choice) is True and len(raw) == 1:
                return Answer({choice: True})
    raise ShapeError("this is not an answer to this block")


def _filled(data: dict[str, Any], values: dict[str, Any]) -> Answer:
    known = {one["id"]: one for one in data["fields"]}
    if unknown := set(values) - set(known):
        raise ShapeError(f"values: no field {sorted(unknown)[0]!r}")
    for name, one in known.items():
        value, kind = values.get(name), one["type"]
        if value in (None, "", []):
            if one["required"]:
                raise ShapeError(f"values.{name}: required")
            continue
        right = {"number": isinstance(value, int | float) and not isinstance(value, bool),
                 "toggle": isinstance(value, bool),
                 "choices": isinstance(value, list) and all(item in one["options"] for item in value),
                 "choice": value in one["options"]}.get(kind, isinstance(value, str))
        if not right:
            raise ShapeError(f"values.{name}: not a value for {kind}")
    lines = [f"- {one['label']}: {_shown(values.get(name))}" for name, one in known.items()]
    return Answer({"values": values}, "\n".join([data["title"] or "Form filled in:", *lines]))


def _shown(value: Any) -> str:
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, list):
        return ", ".join(map(str, value)) or "(empty)"
    return "(empty)" if value in (None, "") else str(value)


def text(kind: str, data: dict[str, Any], state: dict[str, Any]) -> str:
    """The same block in words, for an app that does not know its type, and for the agents."""
    lines: list[str] = [str(data[name]) for name in ("title", "question", "caption", "why") if data.get(name)]
    if kind == "checklist":
        done = state.get("done", [])
        lines += [f"[{'x' if number in done else ' '}] {item}" for number, item in enumerate(data["items"])]
    elif kind in ("buttons", "question"):
        chosen = state.get("option")
        lines += [f"{'→' if number == chosen else '•'} {option}" for number, option in enumerate(data["options"])]
        lines += [f"→ {state['text']}"] if "text" in state else []
    elif kind == "form":
        values = state.get("values", {})
        lines += [f"{one['label']}: {_shown(values.get(one['id'], one['value']))}" for one in data["fields"]]
    elif kind == "album":
        lines.append(f"({len(data['files'])} images)")
    elif kind == "chart":
        unit = f" {data['unit']}" if data["unit"] else ""
        for series in data["series"]:
            points = ", ".join(f"{x}: {value:g}{unit}" for x, value in zip(data["x"], series["values"], strict=True)
                               if value is not None)
            lines.append(f"{series['name']}: {points}")
    elif kind == "secret":
        lines.append(f"{data['name']}: {'given' if state else 'not given yet'}")
    elif kind == "approval":
        lines = _approval(data, state)
    elif kind == "reminder":  # its text is that of the message
        lines = [f"Reminder: {data['title']}"]
    elif kind == "phone":
        details = [str(value) for name, value in data.items() if name not in ("action", "title") and value]
        lines.append(" · ".join([data["action"].replace("_", " "), *details]))
        lines += [str(state)] if state else []
    return "\n".join(lines)[:_TEXT_CHARS]


_ACTIONS = {
    "delete_conversations": "Delete these conversations, with their messages and their files",
    "write": "Write in the conversation “{name}”", "open": "Open a conversation with {name}",
    "stop": "Stop the work in the conversation “{name}”",
    "resume": "Go on with the last answer of the conversation “{name}”",
    "create_agent": "Create the agent {name}", "change_agent": "Change the agent {name}",
    "delete_agent": "Delete the agent {name}, with its instructions and its own memory",
    "change_memory": "Change the memory, in {name}", "undo_memory": "Undo a change of the memory, in {name}",
    "add_mcp_server": "Add the MCP server {name}", "remove_mcp_server": "Remove the MCP server {name}",
    "delete_secret": "Delete the secret {name}", "change_settings": "Change the settings of the server",
    "update": "Update the agents and the server",
}


def _approval(data: dict[str, Any], state: dict[str, Any]) -> list[str]:
    lines = [_ACTIONS.get(data["action"], data["action"]).format(name=data["name"])]
    lines += [f"• {one['title']} ({one['messages']} messages)" for one in data["conversations"]]
    for change in data["changes"]:
        lines.append(f"{change['field']}:")
        lines += [f"{mark} {line}" for mark, value in (("-", change["before"]), ("+", change["after"]))
                  if value is not None for line in _shown(value).splitlines()]
    lines += [f"Why, in the words of the agent: {data['why']}"] if data["why"] else []
    if state.get("approved"):
        lines.append("→ approved, and done" if state.get("done") else "→ approved, but nothing was done"
                     if state.get("problem") else "→ approved")
    elif state.get("refused"):
        lines.append("→ refused")
    return lines
