"""Subscription limits and context windows, as the CLIs report them."""

from dataclasses import dataclass


@dataclass
class Window:
    label: str
    used: float
    reset: float | str | None = None


@dataclass
class Context:
    model: str = ""
    tokens: int | None = None
    limit: int | None = None
    estimated: bool = False


def count(value: object) -> int | None:
    return value if type(value) is int and 0 <= value < 2**53 else None
