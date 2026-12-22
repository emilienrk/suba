"""The supported CLIs."""

from ..config import Config
from ..paths import Paths
from .agy import Agy
from .base import Backend
from .claude import Claude
from .codex import Codex
from .opencode import OpenCode

__all__ = ["ALL", "Backend", "create"]

ALL: tuple[type[Backend], ...] = (Claude, Agy, OpenCode, Codex)


def create(config: Config, paths: Paths) -> dict[str, Backend]:
    return {kind.name: kind(config, paths) for kind in ALL}
