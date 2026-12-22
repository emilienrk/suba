"""Turns parsed YAML or JSON into the annotated dataclasses, and names the faulty key in errors."""

import types
import typing
from dataclasses import fields, is_dataclass
from typing import Any, Literal


class ShapeError(ValueError):
    """Something is missing, unknown or of the wrong type; the message says where."""


def build(kind: Any, raw: Any, where: str = "") -> Any:
    """`raw` as this type. In a dataclass, an empty value means the default one, and an unknown key is an error."""
    origin, args = typing.get_origin(kind), typing.get_args(kind)
    if kind is Any:
        return raw
    if origin is types.UnionType:
        return None if raw is None else build(args[0], raw, where)
    if origin is Literal:
        if raw not in args:
            raise ShapeError(f"{where}: expected one of {', '.join(map(str, args))}, got {raw!r}")
        return raw
    if origin is list:
        if not isinstance(raw, list):
            raise ShapeError(f"{where}: expected a list, got {raw!r}")
        return [build(args[0], item, f"{where}[{index}]") for index, item in enumerate(raw)]
    if origin is dict:
        if not isinstance(raw, dict):
            raise ShapeError(f"{where}: expected a mapping, got {raw!r}")
        return {str(key): build(args[1], value, f"{where}.{key}") for key, value in raw.items()}
    if is_dataclass(kind):
        given = {key: value for key, value in _items(kind, raw, where) if value is not None}
        values = {key: build(hint, value, name) for key, value, hint, name in _typed(kind, given, where)}
        make: Any = kind
        try:
            return make(**values)
        except TypeError as error:
            text = str(error).replace(f"{make.__name__}.__init__()", "").strip()
            raise ShapeError(f"{where}: {text}" if where else text) from error
    if kind is str and isinstance(raw, int | float) and not isinstance(raw, bool):
        return str(raw)
    if kind is float and isinstance(raw, int) and not isinstance(raw, bool):
        return float(raw)
    if not isinstance(raw, kind) or (kind is int and isinstance(raw, bool)):
        raise ShapeError(f"{where}: expected {kind.__name__}, got {raw!r}")
    return raw


def changes(kind: Any, raw: Any) -> dict[str, Any]:
    """Only the given keys of a dataclass, checked. Here null is a value, for the keys that accept it."""
    return {key: build(hint, value, name) for key, value, hint, name in _typed(kind, dict(_items(kind, raw, "")), "")}


def _items(kind: Any, raw: Any, where: str) -> list[tuple[str, Any]]:
    raw = {} if raw is None else raw
    if not isinstance(raw, dict):
        raise ShapeError(f"{where + ': ' if where else ''}expected a mapping, got {raw!r}")
    known = {field.name for field in fields(kind)}
    for key in raw:
        if key not in known:
            raise ShapeError(f"unknown key {where + '.' if where else ''}{key} (known: {', '.join(sorted(known))})")
    return list(raw.items())


def _typed(kind: Any, given: dict[str, Any], where: str) -> list[tuple[str, Any, Any, str]]:
    hints = typing.get_type_hints(kind)
    return [(key, value, hints[key], f"{where}.{key}" if where else key) for key, value in given.items()]
