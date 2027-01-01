"""Stand-in for opencode v2: the events of `opencode run --format json`, as recorded from 2.5.1."""

import json
import os
import sqlite3
import sys
import threading
import uuid
from base64 import b64encode
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from common import DIRECTORY, HOME, answer, emit, log, login, mode, option, pause_for, work

ACCOUNT = {"id": "device", "type": "oauth", "label": "Sign in"}
# As recorded from 2.6.7. The first has both, and the second wants an address with its key.
INTEGRATIONS = {
    "openai": ("OpenAI", [{"type": "key"}, {"type": "env", "names": ["OPENAI_API_KEY"]}, ACCOUNT]),
    "litellm": ("LiteLLM", [{"type": "key", "form": [{"key": "baseURL", "title": "LiteLLM proxy URL", "required": True, "type": "string", "placeholder": "http://localhost:4000"}]}]),
    "acme": ("Acme", [{"type": "key"}]),
    "github-copilot": ("GitHub Copilot", [ACCOUNT]),
    "local": ("Local", [{"type": "key"}]),
}
if mode("opencode") in ("catalog", "many"):
    INTEGRATIONS |= {"opencode": ("OpenCode", [{"type": "key"}, ACCOUNT]), "opencode-go": ("OpenCode Go", [{"type": "key"}]),
                     "deepseek": ("DeepSeek", [{"type": "key"}]), "zai-coding-plan": ("Z.AI Coding Plan", [{"type": "key"}]), "openrouter": ("OpenRouter", [{"type": "key"}])}

# What they are called and what their tokens cost, as recorded from 2.6.7. Only with the mode `catalog`, or `many` for a long list.
CATALOG = {
    "opencode": [("big-pickle", "Big Pickle", 0), ("deepseek-v4.1-flash", "DeepSeek V4.1 Flash 1214", 0.3),
                 ("deepseek-v4.1-flash-free", "DeepSeek V4.1 Flash 1214 Free", 0), ("hy4-flash-free", "Hy4 flash Free", 0),
                 ("nemotron-3.5-super-vl-free", "Nemotron 3.5 Super VL Free", 0), ("claude-sonnet-5-6", "Claude Sonnet 5.6", 3)],
    "opencode-go": [("glm-5.4", "GLM-5.4", 1), ("iceman-contributor-free", "Iceman Contributor Free", 0)],
    "deepseek": [("deepseek-flash", "DeepSeek V4.1 Flash 1214", 0.15), ("deepseek-v4-pro", "DeepSeek V4 Pro", 0.66)],
    "openai": [("gpt-6.3-astra", "GPT-6.3 Astra", 2)],
    "zai-coding-plan": [("glm-5.4", "GLM-5.4", 0)],
    "github-copilot": [("claude-sonnet-5-6", "Claude Sonnet 5.6", 3)],
}

if mode("opencode") == "many":
    CATALOG["openrouter"] = [(f"maker-{n % 9}/model-{n}{':free' * (n % 20 == 0)}", f"Model {n}{' (free)' * (n % 20 == 0)}", n % 20) for n in range(1, 300)]

INLINE = json.loads(os.environ.get("OPENCODE_CONFIG_CONTENT", "{}")).get("providers", {})
INTEGRATIONS |= {one: (what["name"], [{"type": "key"}]) for one, what in INLINE.items()}


def open_database() -> sqlite3.Connection:
    file = HOME / ".local" / "share" / "opencode" / "opencode.db"
    file.parent.mkdir(parents=True, exist_ok=True)
    database = sqlite3.connect(file, timeout=10, isolation_level=None)
    database.execute("CREATE TABLE IF NOT EXISTS said (session, text)")
    database.execute("CREATE TABLE IF NOT EXISTS credential (at INTEGER PRIMARY KEY AUTOINCREMENT, id, provider, label, method, secret, active)")
    return database


def listed() -> list[tuple[str, str, str, float | None]]:
    """The provider, the id, the name and the price of each model that can be used now."""
    found = [("test", "one", "one", None), ("test", "two", "two", None)]
    serving = dict(open_database().execute("SELECT provider, method FROM credential ORDER BY active, at"))
    if mode("opencode") in ("catalog", "many"):
        found = [("opencode", *one) for one in CATALOG["opencode"] if one[2] == 0 or "opencode" in serving]
        for provider, method in serving.items():
            if provider != "opencode":  # its own account pays for those of OpenAI, which then have no price
                found += [(provider, model, name, None if (provider, method) == ("openai", "oauth") else price)
                          for model, name, price in CATALOG.get(provider, ())]
    else:
        found += [(provider, "large", "large", None) for provider in serving if provider not in INLINE]
    return found + [(provider, model, model, None) for provider, what in INLINE.items() for model in what["models"]]


class Server(BaseHTTPRequestHandler):
    """`opencode serve --stdio`: a key that is added serves at once, and the last of those that stay when it goes."""

    def log_message(self, *arguments: object) -> None:
        pass

    def reply(self, status: int, body: object = None) -> None:
        content = b"" if body is None else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def handle_request(self) -> None:
        body = json.loads(self.rfile.read(int(self.headers.get("content-length") or 0)) or b"{}")
        expected = b64encode(f"opencode:{os.environ['OPENCODE_PASSWORD']}".encode()).decode()
        if self.headers.get("authorization") != f"Basic {expected}":
            return self.reply(401)
        database = open_database()

        def connections(provider: str) -> list[dict]:
            return [{"type": "credential", "id": row[0], "label": row[1], "method": row[2]} for row in database.execute(
                "SELECT id, label, method FROM credential WHERE provider = ? ORDER BY active DESC, at DESC", (provider,))]

        def info(provider: str) -> dict:
            name, methods = INTEGRATIONS[provider]
            return {"id": provider, "name": name, "methods": methods, "connections": connections(provider)}

        parts = self.path.strip("/").split("/")[1:]
        match (self.command, *parts):
            case ("GET", "plugin"):
                self.reply(200, {"data": [] if mode("opencode") == "no-plugins" else [{"id": "x"}]})
            case ("GET", "model") if mode("opencode") == "no-details":
                self.reply(404)
            case ("GET", "model"):
                models = [] if mode("opencode") == "logged-out" else listed()
                self.reply(200, {"data": [
                    {"id": model, "providerID": provider, "name": name, "enabled": True,
                     "cost": [] if price is None else [{"input": price, "output": price * 4, "cache": {"read": 0, "write": 0}}]}
                    for provider, model, name, price in models]})
            case ("GET", "integration"):
                mcp = {"id": "mcp_mail", "name": "mail", "metadata": {"source": "mcp"}, "methods": [ACCOUNT],
                       "connections": [{"type": "credential", "id": "cred_mcp", "label": "mail", "method": "oauth"}]}
                self.reply(200, {"data": [*map(info, INTEGRATIONS), mcp]})
            case ("GET", "provider"):
                self.reply(200, {"data": [{"id": one, "name": INTEGRATIONS[one][0]} for one in INTEGRATIONS if one == "local" or one in INLINE or connections(one)]
                                 + [{"id": "opencode", "name": "OpenCode"}]})
            case (_, "integration", provider, *_) if provider not in INTEGRATIONS:
                self.reply(404, {"_tag": "IntegrationNotFoundError"})
            case ("GET", "integration", provider):
                self.reply(200, {"data": info(provider)})
            case ("POST", "integration", provider, "connect", "key"):
                if mode("opencode") == "add-fails":
                    return self.reply(500, {"message": f"cannot store {body['key']}"})
                if "form" in INTEGRATIONS[provider][1][0] and not (body["answer"] or {}).get("baseURL"):
                    return self.reply(400, {"message": f"Missing required form field for {body['key']}"})
                database.execute("BEGIN IMMEDIATE")
                database.execute("UPDATE credential SET active = 0 WHERE provider = ?", (provider,))
                database.execute("INSERT INTO credential (id, provider, label, method, secret, active) VALUES (?, ?, ?, 'key', ?, 1)",
                                 (f"cred_{uuid.uuid4().hex[:20]}", provider, INTEGRATIONS[provider][0], body["key"]))
                database.execute("COMMIT")
                self.reply(204)
            case ("DELETE", "credential", identifier):
                if mode("opencode") == "delete-fails":
                    return self.reply(500)
                database.execute("DELETE FROM credential WHERE id = ?", (identifier,))
                self.reply(204)
            case _:
                self.reply(404)
        return None

    do_GET = do_POST = do_DELETE = handle_request


def serve() -> None:
    with (DIRECTORY / "serves.jsonl").open("a") as file:
        file.write(json.dumps({"pid": os.getpid(), "args": sys.argv[1:], "env": dict(os.environ)}) + "\n")
    if mode("opencode") != "silent":
        server = ThreadingHTTPServer(("127.0.0.1", 0), Server)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        emit({"url": f"http://127.0.0.1:{server.server_address[1]}"})
    sys.stdin.read()


def main() -> None:
    arguments = sys.argv[1:]
    if arguments == ["--version"]:
        print("1.18.35" if mode("opencode") == "old" else "2.6.0")
        return
    if arguments[:2] == ["auth", "login"]:
        login("opencode", "●  Enter code: F421-CE83\n│\n●  https://login.example/device\n│\n◇  Waiting for authorization...",
              with_code=False)
        return
    if arguments == ["serve", "--stdio", "--port", "0"]:
        return serve()
    if arguments[0] == "models":
        if mode("opencode") == "logged-out":
            return
        for provider, model, *_ in listed():
            print(f"{provider}/{model}")
        return
    if arguments == ["upgrade"]:
        return
    if arguments == ["api", "GET", "/api/experimental/usage/limits", "--standalone"]:
        if mode("opencode") == "usage-fails":
            sys.exit("Error: 502")
        if mode("opencode") == "no-go":
            emit({"data": {"budgets": []}})
        else:
            emit({"data": {"go": {"weekly": {"percent": 35, "resetsAt": 1893456000000}}}})
        return
    if arguments[:2] == ["api", "GET"] and arguments[2].endswith("/context/usage"):
        assert arguments[2].startswith("/api/experimental/session/ses_")
        if mode("opencode") == "no-context":
            sys.exit(1)
        emit({"data": {"window": {"measured": 12000, "limit": 24000, "model": {"id": "one", "providerID": "test"}}}})
        return
    database = open_database()
    if arguments[:2] == ["session", "delete"]:
        database.execute("DELETE FROM said WHERE session = ?", (arguments[2],))
        return
    prompt, given, fork = sys.stdin.read(), option("--session"), "--fork" in arguments
    connected = [row[0] for row in database.execute("SELECT provider FROM credential WHERE active")]
    current = log("opencode", prompt, given, fork=fork, connected=connected)
    session = given if given and not fork else f"ses_{uuid.uuid4().hex[:26]}"

    database.execute("INSERT INTO said VALUES (?, ?)", (session, prompt))
    database.close()

    def event(kind: str, **more: object) -> None:
        emit({"type": kind, "timestamp": 1, "sessionID": session, **more})

    def finish(reason: str) -> None:
        event("step_finish", part={"type": "step-finish", "reason": reason, "cost": 0,
                                   "tokens": {"input": 10, "output": 5, "reasoning": 0, "cache": {"read": 0, "write": 0}}})

    if current == "lost" and given:
        session = ""
        event("error", error={"type": "unknown", "message": "Session not found"})
        sys.exit(1)
    if current == "quota":
        event("step_start", part={"type": "step-start"})
        event("error", error={"type": "provider.quota", "message": "You exceeded your current quota", "status": 429})
        sys.exit(1)
    model = option("--model") or ""
    if current == "no-variant" and "#" in model:
        name, _, variant = model.partition("#")
        event("error", error={"type": "provider.no-route", "message": f"Variant unavailable for {name}: {variant}"})
        sys.exit(1)
    event("step_start", part={"type": "step-start"})
    event("text", part={"type": "text", "text": "Looking."})
    if current == "odd":
        event("text", part="hunter2")
    work(current)
    event("tool_use", part={"type": "tool", "id": "call_1", "tool": "shell", "state": {
        "status": "completed", "input": {"command": "ls projects"}, "output": "x"}})
    finish("tool-calls")
    if current == "steer" and "while you were working" not in prompt:
        pause_for(20)
    server = json.loads(Path(".opencode/opencode.json").read_text())["mcp"]["servers"].get("suba", {}).get("command", [""])
    event("step_start", part={"type": "step-start"})
    text = answer(prompt, {"command": server[0], "args": server[1:]})
    event("text", part={"type": "text", "text": {"was": text} if current == "odd-end" else text})
    finish("stop")
    if current == "background":
        event("background_wait", jobs=[{"id": "j1", "kind": "shell", "title": "server"}])
        pause_for(60)


main()
