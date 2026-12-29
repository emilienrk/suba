"""What `suba setup` asks, to write config.yaml and .env itself."""

import getpass
import re
from pathlib import Path
from typing import Any

import yaml

from .config import VARIABLE, ConfigError, load
from .files import read_text, write_atomic
from .paths import Paths
from .vault import GOOGLE_KEY, Vault

_HEADERS = {"CF-Access-Client-Id": "SUBA_ACCESS_ID", "CF-Access-Client-Secret": "SUBA_ACCESS_SECRET"}
_REMOVE = "-"

SECTIONS = {"address": "Server address and proxy", "access": "Cloudflare Access",
            "apple": "Apple notifications", "google": "Google voices"}


def _settings(paths: Paths) -> dict[str, Any]:
    # Setup must still open when a Cloudflare secret is missing from .env.
    try:
        raw: dict[str, Any] = yaml.safe_load(read_text(paths.config) or "") or {}
    except yaml.YAMLError as error:
        raise ConfigError(f"config.yaml is not valid YAML: {error}") from error
    if not isinstance(raw, dict) or not isinstance(raw.get("api") or {}, dict):
        raise ConfigError("Expected a mapping for config.yaml and its api section")
    return raw


def has_address(paths: Paths) -> bool:
    return bool((_settings(paths).get("api") or {}).get("url"))


def ask(paths: Paths, sections: frozenset[str] = frozenset(SECTIONS)) -> None:
    print("\nSettings. Enter keeps what is there, or skips the question. - removes it. `suba setup` asks again.")
    raw = _settings(paths)
    before, vault = yaml.safe_dump(raw), Vault(paths)
    api = raw.get("api") or {}
    if "address" in sections:
        _address(api)
    if "access" in sections and api.get("url"):
        _access(api, vault)
    if api:
        raw["api"] = api
    else:
        raw.pop("api", None)
    if "apple" in sections:
        _apple(raw, paths)
    if "google" in sections:
        _google(vault)
    if yaml.safe_dump(raw) != before:
        _write(paths, raw)


def _write(paths: Paths, raw: dict[str, Any]) -> None:
    """The comments of the user do not come through: their file stays next to the new one."""
    former = read_text(paths.config) or ""
    text = "# config.example.yaml, next to the code, lists every setting.\n" + yaml.safe_dump(
        raw, sort_keys=False, allow_unicode=True)
    write_atomic(paths.config, text)
    try:
        load(paths)
    except ConfigError:
        write_atomic(paths.config, former)
        raise
    if yaml.safe_load(former):
        write_atomic(paths.config.with_name("config.yaml.old"), former)
    print(f"✓ Wrote {paths.config}")


def _line(question: str, known: str = "") -> str:
    """The new value, or the known one. Empty once removed."""
    answer = input(f"{question}{f' [{known}]' if known else ''}: ").strip()
    return "" if answer == _REMOVE else answer or known


def _secret(question: str, vault: Vault, name: str) -> bool:
    """Nothing of it shows. Returns whether there is one in the end."""
    known = bool(vault.value(name))
    answer = getpass.getpass(f"{question}{' [already there]' if known else ''}, it does not show: ").strip()
    if answer == _REMOVE:
        vault.remove(name)
    elif answer:
        vault.keep(name, answer)
    return bool(vault.value(name))


def _address(api: dict[str, Any]) -> None:
    print("\nThe address of this server, as your iPhone reaches it: https://suba.example.com")
    while True:
        url = _line("  Address", api.get("url") or "").rstrip("/")
        if url and "://" not in url:
            url = f"https://{url}"
        if not url or re.fullmatch(r"https?://[^/\s]+(/\S*)?", url):
            break
        print("  ✗ That is not an address")
    api["url"] = url or None
    if not url:
        api.pop("url")
        return
    is_open = api.get("host", "127.0.0.1") != "127.0.0.1"
    answer = input(f"  Is your proxy or tunnel on another machine, or in Docker? [{'Y/n' if is_open else 'y/N'}]: ")
    if answer.strip().lower() in ("y", "yes") and not is_open:
        api["host"] = "0.0.0.0"
    elif answer.strip().lower() in ("n", "no"):
        api.pop("host", None)


def _access(api: dict[str, Any], vault: Vault) -> None:
    print("\nThe service token of Cloudflare Access, if it protects this address")
    headers = dict(api.get("headers") or {})
    names = {}
    for header, name in _HEADERS.items():
        # A name of their own in .env stays.
        found = VARIABLE.fullmatch(str(headers.get(header, "")))
        names[header] = found[1] if found else name
        if header in headers and not found:
            vault.keep(name, str(headers[header]))
    if _secret("  Client ID", vault, names["CF-Access-Client-Id"]):
        if not _secret("  Client secret", vault, names["CF-Access-Client-Secret"]):
            print("  ✗ Without its secret, the token is of no use: skipped")
            vault.remove(names["CF-Access-Client-Id"])
            names = {}
    else:
        vault.remove(names["CF-Access-Client-Secret"])
        names = {}
    for header in _HEADERS:
        headers.pop(header, None)
    headers |= {header: f"${{{name}}}" for header, name in names.items()}
    api["headers"] = headers
    if not headers:
        api.pop("headers")


def _apple(raw: dict[str, Any], paths: Paths) -> None:
    print("\nApple's notifications: the .p8 key of your developer account")
    push = dict(raw.get("push") or {})
    while True:
        file = _line("  File", push.get("key", ""))
        if not file:
            raw.pop("push", None)
            return
        path = Path(file.strip("'\"")).expanduser()
        text = read_text(path) or ""
        if "PRIVATE KEY" in text:
            break
        print(f"  ✗ There is no such key in {path}")
    kept = paths.home / "apns.p8"
    if path.resolve() != kept.resolve():
        write_atomic(kept, text, 0o600)
        found = re.fullmatch(r"AuthKey_([A-Z0-9]{10})\.p8", path.name)
        push |= {"key": str(kept), **({"key_id": found[1]} if found else {})}
    for name, question in (("key_id", "Key ID"), ("team_id", "Team ID"), ("topic", "Bundle identifier of the app")):
        while not (value := _line(f"  {question}", push.get(name, ""))):
            print("  ✗ Apple needs it")
        push[name] = value
    raw["push"] = push


def _google(vault: Vault) -> None:
    print("\nGoogle's voices, to have the answers read aloud")
    _secret("  API key", vault, GOOGLE_KEY)
