"""Subscription limits, context windows and tokens consumed, as the CLIs report them."""

from dataclasses import dataclass, field, replace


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


@dataclass(frozen=True)
class Tokens:
    """What requests to a model consumed. Nothing is in two of these counts."""
    input: int = 0  # what no cache was used for
    output: int = 0  # with its reasoning
    cache_read: int = 0
    cache_write: int = 0
    estimated: bool = False  # the CLI does not tell it all: it is at least this

    def __bool__(self) -> bool:
        return bool(self.input or self.output or self.cache_read or self.cache_write)

    def __add__(self, other: Tokens) -> Tokens:
        return Tokens(self.input + other.input, self.output + other.output, self.cache_read + other.cache_read,
                      self.cache_write + other.cache_write, self.estimated or other.estimated)


@dataclass
class Spent:
    """What a run consumed, by model. A context says how full a session is: this only ever grows."""
    totals: dict[str, Tokens] = field(default_factory=dict)
    requests: dict[tuple[str, str], tuple[str, Tokens]] = field(default_factory=dict)  # not in the totals yet, by id
    partial: bool = False  # something else was consumed, that the CLI does not tell

    def add(self, model: str, tokens: Tokens) -> None:
        self.totals[model] = self.totals.get(model, Tokens()) + tokens

    def by_model(self) -> dict[str, Tokens]:
        whole = Spent(dict(self.totals))
        for model, tokens in self.requests.values():
            whole.add(model, tokens)
        return {model: replace(tokens, estimated=tokens.estimated or self.partial)
                for model, tokens in whole.totals.items() if tokens}


def count(value: object) -> int | None:
    return value if type(value) is int and 0 <= value < 2**53 else None
