"""Stand-in for Codex: the events of `codex exec --json`, as recorded from 0.177.4."""

import json
import sys
import uuid
from pathlib import Path

from common import HOME, answer, emit, log, login, mode, pause_for, remember, toml_server, work


def rollout(session: str) -> Path:
    return HOME / ".codex" / "sessions" / "2026" / "01" / "01" / f"rollout-2026-01-01T00-00-00-{session}.jsonl"


def main() -> None:
    arguments = sys.argv[1:]
    if arguments == ["--version"]:
        print("codex-cli 0.178.0")
        return
    if arguments == ["login", "status"]:
        said = {"logged-out": "Not logged in", "api-key": "API key configured - sk-***", "no-method": "Ready"}
        print("WARNING: proceeding", said.get(mode("codex"), "Logged in using ChatGPT"), sep="\n", file=sys.stderr)
        sys.exit(1 if mode("codex") == "logged-out" else 0)
    if arguments == ["login", "--device-auth"]:
        login("codex", "1. Open this link\n   \x1b[94mhttps://login.example/device\x1b[0m\n2. Enter this one-time code\n"
                       "   \x1b[94m6VSI-GCVPT\x1b[0m\n", with_code=False)
        return
    if arguments == ["update"]:
        if mode("codex") == "update-waits":
            pause_for(60)
        return
    if arguments == ["app-server"]:
        hello = json.loads(sys.stdin.readline())
        assert hello["method"] == "initialize"
        emit({"id": hello["id"], "result": {}})
        assert json.loads(sys.stdin.readline())["method"] == "initialized"
        request = json.loads(sys.stdin.readline())
        assert request["method"] == "account/rateLimits/read"
        emit({"method": "account/updated"})
        if mode("codex") == "usage-fails":
            emit({"id": request["id"], "error": {"code": -32603, "message": "failed to fetch the limits"}})
            return
        emit({"id": request["id"], "result": {"rateLimits": {
            "primary": {"usedPercent": 68, "windowDurationMins": 300, "resetsAt": 1893456000},
            "secondary": {"usedPercent": 0, "windowDurationMins": 10080}}}})
        return
    if arguments == ["debug", "models"]:
        print("WARNING: proceeding {anyway}")
        print(json.dumps({"models": [{"slug": "gpt-x", "display_name": "GPT X", "visibility": "list"},
                                     {"slug": "internal", "display_name": "Internal", "visibility": "hide"}]}))
        return
    if arguments[0] == "delete":
        rollout(arguments[1]).unlink()
        return
    prompt = sys.stdin.read()
    offset = 3 if arguments[1:3] == ["--sandbox", "read-only"] else 1
    assert "--sandbox" not in arguments[offset:]
    command = arguments[offset]
    resumed = arguments[offset + 1] if command in ("resume", "fork") else None
    log("codex", prompt, resumed, fork=command == "fork")
    current = mode("codex")
    if current == "lost" and resumed:
        print(f"Error: thread/resume: thread/resume failed: no rollout found for thread id {resumed} (code -32600)")
        sys.exit(1)
    session = resumed if resumed and command == "resume" else str(uuid.uuid4())
    remember(rollout(session), session, prompt=prompt)
    emit({"type": "thread.started", "thread_id": session})
    emit({"type": "item.completed", "item": {"id": "item_0", "type": "error", "message": "only a warning"}})
    emit({"type": "turn.started"})
    if current == "quota":
        emit({"type": "error", "message": "Quota exceeded. Check your plan and billing details."})
        emit({"type": "turn.failed", "error": {"message": "Quota exceeded. Check your plan and billing details."}})
        sys.exit(1)
    emit({"type": "item.completed", "item": {"id": "item_1", "type": "agent_message", "text": "Looking."}})
    call = {"id": "item_2", "type": "command_execution", "command": "bash -lc 'ls projects'"}
    emit({"type": "item.started", "item": {**call, "exit_code": None, "status": "in_progress"}})
    if current == "odd":
        emit({"type": "item.completed", "item": "hunter2"})
    work(current)
    emit({"type": "item.completed", "item": {**call, "exit_code": 0, "status": "completed"}})
    if current == "quota-after-action":
        emit({"type": "turn.failed", "error": {"message": "Quota exceeded"}})
        sys.exit(1)
    if current == "steer" and "while you were working" not in prompt:
        pause_for(20)
    text = answer(prompt, toml_server(Path(".codex/config.toml").read_text()))
    emit({"type": "item.completed", "item": {"id": "item_3", "type": "agent_message", "text": {"was": text} if current == "odd-end" else text}})
    remember(rollout(session), session, type="event_msg", payload={"type": "token_count", "info": {
        "total_token_usage": {"total_tokens": 90000}, "last_token_usage": {"total_tokens": 4000}, "model_context_window": 16000}})
    usage = {"input_tokens": 3900, "cached_input_tokens": 3000, "output_tokens": 100, "reasoning_output_tokens": 40}
    remember(rollout(session), session, type="token_usage_record", payload={
        "response_id": f"resp_{uuid.uuid4()}", "model": "gpt-x", "usage": usage})
    emit({"type": "turn.completed", "usage": {**usage, "input_tokens": 90000} if resumed else usage})


main()
