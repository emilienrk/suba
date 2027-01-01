"""Stand-in for Claude Code: the stream-json events of `claude -p`."""

import json
import select
import sys
import uuid
from pathlib import Path

from common import DIRECTORY, HOME, answer, emit, leave_child, log, login, mode, once, option, remember, work


def result(text: str, session: str, **more: object) -> None:
    emit({"type": "result", "subtype": "success", "is_error": False, "session_id": session, "result": text, **more})


def read_joined() -> list[str]:
    """The messages that came while it worked: it takes them between two actions, and says so."""
    texts = []
    while select.select([sys.stdin], [], [], 0)[0] and (line := sys.stdin.readline()):
        message = json.loads(line)
        texts.append(message["message"]["content"])
        for state in ("queued", "started") if message.get("uuid") else ():
            emit({"type": "command_lifecycle", "command_uuid": message["uuid"], "state": state})
    return texts


def report_later(kind: str, session: str) -> None:
    """Its answer is given, and a work of this kind goes on. Once it ends, a turn that nobody asked for tells of it."""
    answer("HOLD background", {})
    emit({"type": "system", "subtype": "task_notification", "task_id": "b1", "status": "completed", "summary": "KIWI"})
    emit({"type": "system", "subtype": "background_tasks_changed", "tasks": []})
    emit({"type": "system", "subtype": "init", "session_id": session})
    emit({"type": "stream_event", "event": {"type": "message_start"}})
    emit({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": f"{kind} KIWI"}}})
    result(f"{kind} KIWI", session, origin={"kind": "task-notification"})


def transcript(session: str) -> Path:
    return HOME / ".claude" / "projects" / "folder" / f"{session}.jsonl"


def main() -> None:
    if sys.argv[1:] == ["--version"]:
        print("2.1.352 (Claude Code)" if (DIRECTORY / "claude-updated").exists() else "2.1.351 (Claude Code)")
        return
    if sys.argv[1:] == ["auth", "status"]:
        method = {"logged-out": "none", "api-key": "api_key"}.get(mode("claude"), "claude.ai")
        print(json.dumps({"loggedIn": method != "none", **({} if mode("claude") == "no-method" else {"authMethod": method})}))
        return
    if sys.argv[1:] == ["auth", "login"]:
        login("claude", "Opening browser to sign in…\nIf the browser didn't open, visit:\nhttps://login.example/a?b_c=d_e\n"
                        "Paste code here if prompted > ", with_code=True)
        return
    if sys.argv[1:] == ["update"]:
        if mode("claude").startswith("updated"):
            (DIRECTORY / "claude-updated").touch()
        sys.exit(1 if mode("claude") == "update-fails" else 0)
    if sys.argv[1:2] == ["purge"]:
        with (DIRECTORY / "purged").open("a") as file:
            file.write(sys.argv[-1] + "\n")
        return
    first = json.loads(sys.stdin.readline())
    if first["type"] == "control_request":
        models = [("default", "Default"), ("opus", "Opus 5.5"), ("claude-opus-5", "Opus 5")]
        emit({"type": "control_response", "response": {"response": {
            "models": [{"value": name, "displayName": label} for name, label in models]}}})
        return
    prompt = first["message"]["content"]
    resumed, fork = option("--resume"), "--fork-session" in sys.argv
    if prompt.startswith("/rename"):  # a copy of the session, up to an anchor
        lines = transcript(resumed).read_text().splitlines()
        end = next((n for n, line in enumerate(lines) if json.loads(line).get("uuid") == option("--resume-session-at")), None)
        if end is None or mode("claude") == "no-cut":
            sys.exit(1)
        copy = option("--session-id")
        transcript(copy).write_text("".join(f"{line}\n" for line in lines[:end + 1]))
        emit({"type": "system", "subtype": "init", "session_id": copy})
        return result("", copy)
    log("claude", prompt, resumed, fork=fork)
    if mode("claude") == "lost" and resumed:
        emit({"type": "result", "subtype": "error_during_execution", "is_error": True, "result": "",
              "errors": [f"No conversation found with session ID: {resumed}"]})
        sys.exit(1)
    session = resumed if resumed and not fork else str(uuid.uuid4())
    remember(transcript(session), session, prompt=prompt)
    emit({"type": "system", "subtype": "init", "session_id": session})
    emit({"type": "rate_limit_event", "rate_limit_info": {
        "status": "allowed", "unifiedWindows": {"five_hour": {"utilization": 0.42, "resetsAt": 1893456000}}}})
    if mode("claude") == "quota":
        emit({"type": "assistant", "message": {"model": "<synthetic>", "usage": {"input_tokens": 0, "output_tokens": 0},
              "content": [{"type": "text", "text": "You've hit your session limit"}]}})
        emit({"type": "result", "subtype": "success", "is_error": True, "result": "You've hit your session limit"})
        return
    if prompt == "/compact":
        emit({"type": "system", "subtype": "compact_boundary"})
        result("", session)
        sys.stdin.read()
        return
    if mode("claude") == "overloaded" and once("claude-overloaded"):
        emit({"type": "result", "subtype": "success", "is_error": True, "result": "API Error: 529 overloaded"})
        return
    server = json.loads(Path(option("--mcp-config")).read_text())["mcpServers"].get("suba", {})
    emit({"type": "stream_event", "event": {"type": "message_start"}})
    emit({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "Looking."}}})
    if mode("claude") == "overloaded-after-text" and once("overloaded-after-text"):
        emit({"type": "result", "subtype": "success", "is_error": True, "result": "API Error: 529 overloaded"})
        return
    if mode("claude") != "updated-no-tool":
        emit({"type": "assistant", "message": {"id": f"msg_1_{session}", "model": "claude-test", "usage": {"input_tokens": 900, "output_tokens": 100}, "content": [
            {"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "ls projects"}}]}})
    if mode("claude") in ("odd", "updated-odd"):
        emit({"type": "assistant", "message": "hunter2"})
    work(mode("claude"))
    emit({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "content": "x"}]}})
    for current, error in (("full-after-action", "Prompt is too long"), ("overloaded-after-action", "API Error: 529 overloaded")):
        if mode("claude") == current and once(current):
            emit({"type": "result", "subtype": "success", "is_error": True, "result": error})
            return
    if mode("claude") == "fails-after-action":
        emit({"type": "result", "subtype": "success", "is_error": True, "result": "something broke"})
        return
    text = answer(prompt, server)
    joined = read_joined() if mode("claude") == "steer" else []
    text += "".join(f" ALSO {message}" for message in joined)
    emit({"type": "stream_event", "event": {"type": "message_start"}})
    emit({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": text}}})
    for message in joined:
        answer(message, server)
    if mode("claude") == "child":
        leave_child()
    background = mode("claude") if mode("claude") in ("local_agent", "local_bash") else ""
    if background:
        emit({"type": "system", "subtype": "background_tasks_changed", "tasks": [{"task_id": "b1", "task_type": background}]})
    anchor = str(uuid.uuid4())
    remember(transcript(session), session, uuid=anchor, answer=text)
    emit({"type": "assistant", "uuid": anchor, "message": {"id": f"msg_2_{session}", "content": [], "model": "claude-test",
          "usage": {"input_tokens": 1000, "cache_read_input_tokens": 500, "cache_creation_input_tokens": 400, "output_tokens": 100}}})
    if mode("claude") == "odd-end":
        emit({"type": "result", "subtype": "success", "is_error": False, "result": {"text": "hunter2"}})
        sys.stdin.read()
        return
    # The usage of the turn, and that of the whole session: the latter holds what came before it was resumed.
    result(text, session, usage={"input_tokens": 1900, "output_tokens": 300, "cache_read_input_tokens": 500,
                                 "cache_creation_input_tokens": 400},
           modelUsage={"claude-test": {"contextWindow": 8000, "inputTokens": 50000 if resumed else 1900, "outputTokens": 300,
                                       "cacheReadInputTokens": 500, "cacheCreationInputTokens": 400}})
    if background:
        report_later(background, session)
    sys.stdin.read()  # like the real one: it exits once its input ends


main()
