"""Changes of the memory proposed by an agent: their evidence, their limits and their undo."""

import json
from pathlib import Path

import pytest

from suba.memory import apply, contents, proposals, undo


def proposal(before: str, after: str) -> dict[str, object]:
    return {"file": "MEMORY.md", "before": before, "after": after, "evidence": [{"id": "1", "quote": "Pixel"}]}


def test_proposals_in_an_answer_with_text() -> None:
    changes = [proposal("", "Cat: Pixel")]
    assert proposals(f"Often [] or [1]. Here:\n```json\n{json.dumps(changes)}\n```") == changes
    assert proposals("Nothing to keep: []") == []
    for unclear in ("Nothing to keep.", f"{json.dumps(changes)} or {json.dumps(changes)}"):
        with pytest.raises(ValueError, match="arrays of changes"):
            proposals(unclear)


def test_invalid_evidence_ambiguous_lines_limits_and_deletion(tmp_path: Path) -> None:
    paths = {name: tmp_path / name for name in ("USER.md", "MEMORY.md")}
    paths["USER.md"].write_text("user\n")
    file = paths["MEMORY.md"]
    file.write_text("old\nold\none\n")
    original = contents(paths)
    messages = {"1": "Pixel"}
    for item in (proposal("old", "new"), proposal("absent", "new"), proposal("", "x" * 4000),
                 {**proposal("", "new"), "evidence": [{"id": "2", "quote": "Pixel"}]},
                 {**proposal("", "new"), "evidence": [{"id": "1", "quote": "Pixel"}, {"id": "1", "quote": "Luna"}]}):
        assert not apply(paths, [item], messages, "today", original)[0]
    with pytest.raises(ValueError, match="could be read"):
        apply(paths, [{**proposal("", "new"), "file": "SOUL.md"}], messages, "today", original)
    assert contents(paths) == original
    (change,), _ = apply(paths, [proposal("one", "")], messages, "today", original)
    assert "one" not in file.read_text()
    assert undo(paths, change) and contents(paths) == original
