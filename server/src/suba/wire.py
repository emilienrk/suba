"""JSON as it comes in and goes out. It may spell half an emoji (`\\ud83d`), which UTF-8 and SQLite cannot write."""

import json
import re
from typing import Any

_HALF = re.compile("[\ud800-\udfff]")
_SPELLED = re.compile(r"\\u[dD][89a-fA-F]")


def loads(text: str | bytes) -> Any:
    """Raises ValueError. Each half becomes `�`."""
    text = text.decode() if isinstance(text, bytes) else text
    data = json.loads(text)
    return whole(data) if _SPELLED.search(text) else data


def dumps(data: Any) -> str:
    return _HALF.sub("�", json.dumps(data, ensure_ascii=False, separators=(",", ":")))


def whole(data: Any) -> Any:
    if isinstance(data, str):
        return _HALF.sub("�", data)
    if isinstance(data, list):
        return [whole(item) for item in data]
    return {whole(key): whole(value) for key, value in data.items()} if isinstance(data, dict) else data
