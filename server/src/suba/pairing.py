"""`suba pair`: shows the QR code that the iPhone scans, and the link that a Mac takes, and waits for one of them."""

import base64
import json

import segno

from .api.auth import CODE_S
from .config import Config
from .ipc import request
from .paths import Paths


def link(config: Config, code: str) -> str:
    address = config.api.url or f"http://{config.api.host}:{config.api.port}"
    data = json.dumps({"url": address.rstrip("/"), "code": code, "headers": config.api.headers}, separators=(",", ":"))
    return "suba://pair#" + base64.urlsafe_b64encode(data.encode()).decode().rstrip("=")


def pair(paths: Paths, config: Config) -> int:
    """Returns the exit code."""
    try:
        code = str(request(paths.socket, {"op": "pair"}, 5)["code"])
    except (OSError, ValueError):
        print("✗ suba is not running: start it with `suba service`, or `suba run`.")
        return 1
    address = link(config, code)
    segno.make(address, error="l").terminal(compact=True)
    if config.api.url is None:
        print("⚠️ api.url is not set in config.yaml: this code only works on this machine.")
    print(f"Scan it with the app, or with the iPhone's camera. On a Mac, paste this in the app:\n\n{address}\n\n"
          "It is valid once, for five minutes.")
    answer = request(paths.socket, {"op": "paired", "code": code}, CODE_S + 10)
    if "error" in answer:
        print(f"✗ {answer['error']}")
        return 1
    print(f"✓ {answer['device']} is paired")
    return 0
