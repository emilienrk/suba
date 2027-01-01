"""What an agent is told around the user's messages: what its session has missed, the time, and what is expected."""

from collections.abc import Callable
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from . import blocks, prompts
from .backends import Backend
from .files import write_atomic
from .store import Block, File, Message, Step, Store

CONTEXT_CHARS = 48_000
# Some 3,000 tokens: a week of daily results. Less than above, because every run of a task pays for it.
FOLLOWED_CHARS = 12_000


def now(tz: ZoneInfo) -> str:
    return f"({datetime.now(tz):%A %d %B %Y, %H:%M %Z})"


def not_a_command(prompt: str, backend: Backend, tz: ZoneInfo) -> str:
    """What goes to a neutral agent begins with the user's own words, and not with the time: a CLI that runs commands
    must not take it for one."""
    if not prompt.startswith("/") or not backend.expands_commands:
        return prompt
    return "\n" + prompt if backend.reads_blank_line else f"{now(tz)}\n\n{prompt}"


def compose(store: Store, messages: list[Message], words: Callable[[str], str] = str, hears: bool = False,
            plain: bool = False) -> str:
    """The user's messages as one text, with the paths of their files, after what the sub-agents did.

    `words` writes the commands in full. With `hears`, the agent listens to the voice notes itself. `plain`: nothing is
    said of how many messages there are."""
    reports = [message.text for message in messages if message.is_report]
    written = [message for message in messages if not message.is_report]
    texts = [_words(store, message, words, hears) for message in written]
    if len(texts) > 1 and not plain:
        several = prompts.SEVERAL_WRITERS if any(message.sender for message in written) else prompts.SEVERAL_MESSAGES
        texts = [several.format(messages="\n\n".join(f"{number}. {text}" for number, text in enumerate(texts, 1)))]
    if reports:
        texts = [prompts.REPORTS.format(reports="\n\n".join(reports)), *(texts or [prompts.ALL_REPORTED])]
    return "\n\n".join(texts)


def _words(store: Store, message: Message, words: Callable[[str], str] = str, hears: bool = False) -> str:
    if message.sender:
        return message.text if message.is_report else prompts.MISSION.format(text=message.text)
    if message.opening:
        return message.text
    files, spoken, typed = store.files(message.id), [], message.text
    for file in files:
        if file.kind == "voice":
            transcript = str(file.info.get("transcript") or "")
            typed = "" if typed == transcript else typed  # it is there to be read and searched, see Service
            spoken.append(prompts.VOICE_AS_AUDIO if hears and not file.deleted
                          else prompts.VOICE.format(text=transcript) if transcript
                          else prompts.VOICE_NOT_TRANSCRIBED)
    text = "\n".join(part for part in (words(typed), *spoken) if part)
    if message.shared:
        text = prompts.SHARED.format(shared=message.shared, text=text or prompts.LOOK_AT_SHARED)
    if not files:
        return text
    return prompts.FILES.format(text=text or prompts.LOOK_AT_FILES,
                                files="\n".join(f"- {_place(store, file)}" for file in files))


def _place(store: Store, file: File) -> str:
    return prompts.FILE_DELETED.format(name=file.name) if file.deleted else str(store.path_of(file))


def shown(changed: list[Block]) -> str:
    """What the user did with the blocks of an agent, as a part of its next prompt."""
    texts = "\n\n".join(blocks.text(block.type, block.data, block.state) for block in changed)
    return prompts.BLOCKS_CHANGED.format(blocks=texts) if texts else ""


def actions(steps: list[Step]) -> str:
    """One line for each. An action without a mark was cut."""
    return "\n".join(f"{ {None: '?', 0: '✗', 1: '✓'}[step.ok]} {step.kind}: {step.label}" for step in steps)


def missed(store: Store, messages: list[Message], transcript: Path, seed: str = "", tasks: bool = True) -> str:
    """The exchanges that a session does not have, or "". The oldest are cut when they are too long, and all that it
    may know of the conversation is then written in `transcript`. `seed` is what was said before the conversation
    began. `tasks`: it has the tool of this name."""
    texts = [*([seed] if seed else []), *(_exchange(store, message, tasks) for message in messages)]
    kept, size = len(texts), 0
    while kept and size + len(texts[kept - 1]) <= CONTEXT_CHARS:
        kept -= 1
        size += len(texts[kept]) + 2
    latest = "\n\n".join(texts[kept:])
    if kept:
        everything = said(store, _remembered(store, messages[0].conversation_id), tasks) if messages else ""
        write_atomic(transcript, "\n\n".join(text for text in (seed, everything) if text), 0o600)
        latest = f"{prompts.EXCHANGES_CUT.format(path=transcript)}\n\n{latest}".strip()
    return prompts.MISSED_EXCHANGES.format(exchanges=latest) if latest else ""


def lately(store: Store, conversation_id: str, tasks: bool = True) -> str:
    """What was last said in a conversation. The exchange that does not fit whole loses its end."""
    texts: list[str] = []
    room = FOLLOWED_CHARS
    for message in reversed(_remembered(store, conversation_id)):
        if room <= 0:
            break
        text = _exchange(store, message, tasks)
        texts.append(text if len(text) <= room else f"{text[:room]} […]")
        room -= len(text) + 2
    return "\n\n".join(reversed(texts))


def _remembered(store: Store, conversation_id: str) -> list[Message]:
    """Without what a neutral agent begins with, which is given apart."""
    start = store.memory_start(conversation_id)
    return [message for message in store.messages(conversation_id)
            if message.finished is not None and message.position >= start and not message.opening]


def whole(store: Store, conversation_id: str) -> str:
    """Everything said in a conversation, except what is still waiting or being written, and what a neutral agent began
    with, which the user does not see either."""
    return said(store, [message for message in store.messages(conversation_id)
                        if message.finished is not None and not message.opening])


def said(store: Store, messages: list[Message], tasks: bool = True) -> str:
    return "\n\n".join(_exchange(store, message, tasks) for message in messages)


def _exchange(store: Store, message: Message, tasks: bool = True) -> str:
    if message.role == "user":
        return _words(store, message) if message.sender else f"User: {_words(store, message)}"
    author = message.backend or "agent"
    if message.kind not in ("chat", "copy"):
        author += f" ({message.kind})"
    extras = [blocks.text(block.type, block.data, block.state) for block in store.blocks(message.id)]
    extras += [prompts.REMINDED.format(task=block.data["task"]) for block in (store.blocks(message.id) if tasks else [])
               if block.type == "reminder" and (task := store.task(str(block.data.get("task")))) and task.waits]
    extras += [f"(file sent: {_place(store, file)})" for file in store.files(message.id)]
    if message.status == "done":
        return "\n".join([f"{author}: {message.text}", *extras])
    # An answer that was cut: what the agent said and did on the way tells where it was.
    said = [step.detail or step.label if step.kind == "text" else actions([step]) for step in store.steps(message.id)]
    return "\n".join([f"{author}:", *said, *([message.text] if message.text else []), *extras, f"[{message.status}]"])
