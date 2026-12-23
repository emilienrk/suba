"""The skills: kept once for all the agents, and shown to those that the user chooses."""

import shutil
from pathlib import Path
from typing import Any

import pytest

from suba.config import BACKENDS

from .client import Client
from .conftest import Harness
from .test_api import refused


def add(suba: Harness, *names: str) -> None:
    for name in names:
        (suba.paths.skills / name).mkdir(parents=True)
        (suba.paths.skills / name / "SKILL.md").write_text(f"---\nname: {name}\ndescription: How to {name}\n---\nDo it.")


async def commands(client: Client, agent: str = "assistant") -> list[str]:
    found = await client.call("GET", "/commands", params={"backend": "codex", "agent": agent})
    return [one["name"] for one in found["commands"] if one["skill"]]


def seen(suba: Harness, agent: str = "assistant") -> dict[str, Path]:
    """What each CLI finds in the folder of the agent."""
    claude, others = ({file.parent.name: file.resolve() for file in sorted((suba.paths.agent(agent) / place).glob("skills/*/SKILL.md"))}
                      for place in (".claude", ".agents"))
    assert claude == others
    return claude


@pytest.mark.parametrize("agent", BACKENDS)
async def test_an_agent_has_only_its_skills(suba: Harness, agent: str) -> None:
    await suba.start(agent)
    client = await suba.client()
    assert await client.call("GET", "/skills") == {"skills": []}
    add(suba, "backup", "deploy", "water")
    assert (await client.call("GET", "/skills"))["skills"][0] == {"name": "backup", "description": "How to backup"}
    await suba.exchange("hello")
    assert (await client.call("GET", "/agents/assistant"))["skills"] is None and len(seen(suba)) == 3
    assert (await client.call("PATCH", "/agents/assistant", {"skills": ["water", "backup"]}))["skills"] == ["water", "backup"]
    await suba.until(lambda: suba.app.rows["agents"]["assistant"]["skills"] == ["water", "backup"])
    assert await commands(client) == ["backup", "water"]
    await suba.exchange("/backup the NAS")
    prompt, own = suba.calls()[-1]["prompt"], suba.paths.agent("assistant") / "skills"
    assert prompt.endswith("Use the skill backup. the NAS") and f"{own}/<name>/SKILL.md" in prompt  # its rules changed
    assert str(suba.paths.skills) not in prompt + (suba.paths.agent("assistant") / "AGENTS.md").read_text()
    assert seen(suba) == {name: suba.paths.skills / name / "SKILL.md" for name in ("backup", "water")}
    await suba.exchange("/deploy it")
    assert suba.calls()[-1]["prompt"].endswith("/deploy it")
    # One that is deleted since then is only left out.
    shutil.rmtree(suba.paths.skills / "water")
    await suba.exchange("again")
    assert list(seen(suba)) == await commands(client) == ["backup"]
    await client.call("PATCH", "/agents/assistant", {"skills": []})
    await suba.exchange("again")
    assert not seen(suba) and not await commands(client)
    await client.call("PATCH", "/agents/assistant", {"skills": None})
    await suba.exchange("again")
    assert list(seen(suba)) == await commands(client) == ["backup", "deploy"]


async def test_the_skills_that_exist(suba: Harness) -> None:
    await suba.start()
    add(suba, "backup")
    client = await suba.client()
    wrong: list[Any] = [["backup", "nope"], [""], [".."], "backup"]
    for skills in wrong:
        await refused(client.call("PATCH", "/agents/assistant", {"skills": skills}), "invalid", 400)
    coach = await client.call("POST", "/agents", {"name": "Coach", "skills": ["backup"]})
    assert coach["skills"] == ["backup"] and suba.store.default_agent().skills is None  # type: ignore[union-attr]


async def test_an_agent_keeps_the_skill_that_it_makes(suba: Harness) -> None:
    await suba.start()
    add(suba, "backup", "deploy")
    client = await suba.client()
    await client.call("POST", "/agents", {"name": "Coach", "skills": ["deploy"], "backend": "claude"})
    await client.call("POST", "/agents", {"name": "Other", "skills": ["deploy"]})
    own = suba.paths.agent("coach") / "skills"

    async def coach(text: str) -> None:
        await client.say(text, "gym", agent="coach")
        await suba.until(lambda: suba.app.rows["conversations"].get("gym"))
        await suba.ends(conversation="gym")

    await coach(f"WRITE {own}/stretch/SKILL.md Slowly.")
    await suba.until(lambda: suba.app.rows["agents"]["coach"]["skills"] == ["deploy", "stretch"])
    assert (suba.paths.skills / "stretch/SKILL.md").read_text() == "Slowly." and (own / "stretch").is_symlink()
    assert await commands(client, "coach") == ["deploy", "stretch"] and await commands(client, "other") == ["deploy"]
    assert await commands(client) == ["backup", "deploy", "stretch"]
    # It does not know that another one has this name, which must not be lost.
    await coach(f"WRITE {own}/backup/SKILL.md Mine.")
    await suba.until(lambda: suba.app.rows["agents"]["coach"]["skills"] == ["deploy", "stretch", "backup-2"])
    assert "How to backup" in (suba.paths.skills / "backup/SKILL.md").read_text()
    await coach(f"WRITE {own}/stretch/SKILL.md Slowly, twice a day.")
    assert (suba.paths.skills / "stretch/SKILL.md").read_text() == "Slowly, twice a day."
    assert list(seen(suba, "coach")) == ["backup-2", "deploy", "stretch"]
    # One that is not finished waits, and what is in the way of a link stops nothing.
    await coach(f"WRITE {own}/later/notes.txt Soon.")
    add(suba, "later")
    await client.call("PATCH", "/agents/coach", {"skills": ["later"]})
    await coach("hello")
    assert (own / "later/notes.txt").read_text() == "Soon."
    await client.call("DELETE", "/agents/coach")
    assert not own.exists() and (suba.paths.skills / "stretch/SKILL.md").is_file()
