"""A secret never travels as a chat message or a shared attachment."""

import base64
import json
from pathlib import Path

import pytest

from suba.attachments import FileProblem
from suba.paths import Paths
from suba.vault import Vault

from .conftest import Harness
from .test_api import refused
from .test_blocks import block, tool


def test_replacing_a_legacy_entry_encrypts_only_that_entry(tmp_path: Path) -> None:
    paths = Paths(tmp_path)
    paths.env.write_text("# kept\nexport TOKEN='old value'\nOTHER=still-here\n")
    vault = Vault(paths)
    vault.set("TOKEN", "new value")
    assert paths.env.read_text() == "# kept\nOTHER=still-here\n"
    assert Vault(paths).expand("${TOKEN} ${OTHER}") == "new value still-here"
    assert paths.vault_key.stat().st_mode & 0o777 == paths.vault.stat().st_mode & 0o777 == 0o600
    token = paths.vault.read_bytes()
    assert b"new value" not in token
    paths.vault_key.unlink()
    with pytest.raises(OSError):
        vault.set("KEY", "lost key")
    assert paths.vault.read_bytes() == token and not paths.vault_key.exists()


async def test_file_during_a_turn(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    raw = b"\x00\xff\x01binary-credential"
    value = base64.b64encode(raw).decode()
    await client.call("PUT", "/secrets/CONFIG", {"kind": "file", "value": value, "agents": ["assistant"]})
    await client.call("PUT", "/secrets/PEM", {"kind": "text", "value": "line-number-1\nline-number-2\n",
                                              "agents": ["assistant"]})
    await suba.restart()
    client = await suba.client()
    assert await client.call("GET", "/secrets") == {"secrets": [
        {"name": "CONFIG", "kind": "file", "agents": ["assistant"]},
        {"name": "PEM", "kind": "text", "agents": ["assistant"]}]}
    suba.app.say("HOLD secret")
    await suba.works()
    call = suba.calls()[-1]
    path = Path(call["env"]["CONFIG"])
    assert "CONFIG (temporary file path)" in (suba.paths.agent("assistant") / "AGENTS.md").read_text()
    assert path.read_bytes() == raw and path.stat().st_mode & 0o777 == 0o600
    assert path.parent.stat().st_mode & 0o777 == 0o700
    assert call["env"]["PEM"] == "line-number-1\nline-number-2\n"
    assert suba.engine.vault.mask("line-number-1\nline-number-2") == "•••\n•••"
    link = suba.paths.home / "link"
    link.symlink_to(path)
    for private in (link, path, suba.paths.vault, suba.paths.vault_key):
        with pytest.raises(FileProblem):
            await suba.engine.attachments.take(private)
    with suba.engine.vault.environment(["CONFIG"]) as second:
        other = Path(second["CONFIG"])
        assert other != path and other.read_bytes() == raw
    assert not other.exists() and path.exists()
    await suba.engine.stop("main")
    assert not path.parent.exists()
    await client.call("PUT", "/secrets/CONFIG", {"agents": []})
    await suba.exchange("hello")
    assert "CONFIG" not in suba.calls()[-1]["env"]
    await client.call("DELETE", "/secrets/CONFIG")
    assert Vault(suba.paths).names == ["PEM"]


async def test_file_card(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    await suba.exchange(tool("show", type="secret", name="CONFIG", kind="file", why="for the CLI"))
    shown = await block(suba)
    assert shown["data"]["kind"] == "file"
    url = f"/blocks/{shown['id']}"
    await refused(client.call("POST", url, {"value": "not base64!"}), "invalid", 400)
    value = base64.b64encode(b"TOKEN=really-private\n").decode()
    answer = await client.call("POST", url, {"value": value})
    assert answer["blocks"][0]["state"] == {"saved": True}
    await suba.ends()
    assert not Path(suba.calls()[-1]["env"]["CONFIG"]).exists()
    assert value not in json.dumps(suba.app.messages())
    assert suba.engine.vault.mask("really-private") == "•••"
    assert "already exists" in await suba.exchange(tool("show", type="secret", name="CONFIG", kind="file"))
    suba.store.checkpoint()
    for path in suba.paths.home.rglob("*"):
        if path.is_file():
            assert value.encode() not in path.read_bytes() and b"really-private" not in path.read_bytes()


async def test_invalid_inputs_leave_no_secret(suba: Harness) -> None:
    await suba.start()
    client = await suba.client()
    for kind, value in [("file", ""), ("file", "?"), ("file", base64.b64encode(bytes(512 * 1024 + 1)).decode()),
                        ("text", "a\0b"), ("text", "x" * 32769), ("variable", "x\n"), ("no", "x")]:
        await refused(client.call("PUT", "/secrets/KEY", {"kind": kind, "value": value}), "invalid", 400)
    await refused(client.call("PUT", "/secrets/KEY", {"value": "x", "agents": ["absent"]}), "not_found", 404)
    assert not suba.paths.vault.exists()
