"""The parts of a message that the user can act on: what an agent may put in them, and what an answer means."""

from dataclasses import asdict, dataclass, field
from typing import Any, Literal

from .shapes import ShapeError, build

MAX_OPTIONS = 8
_TEXT_CHARS = 4000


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
    why: str = ""


@dataclass
class Question:
    question: str
    options: list[str] = field(default_factory=list)


@dataclass
class Phone:
    action: Literal["add_reminder", "list_reminders", "add_event", "list_events", "location"]
    title: str = ""
    notes: str = ""
    list: str = ""
    start: str = ""
    end: str = ""
    place: str = ""


SHOWN: dict[str, Any] = {"checklist": Checklist, "buttons": Buttons, "form": Form, "album": Album, "chart": Chart,
                         "secret": Secret}
_KINDS: dict[str, Any] = {**SHOWN, "question": Question, "phone": Phone}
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
    elif kind == "phone":
        details = [str(value) for name, value in data.items() if name not in ("action", "title") and value]
        lines.append(" · ".join([data["action"].replace("_", " "), *details]))
        lines += [str(state)] if state else []
    return "\n".join(lines)[:_TEXT_CHARS]
