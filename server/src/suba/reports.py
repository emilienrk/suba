"""What a sub-agent did, told to its chief: the conversation that gave it its mission.

A report waits in the conversation of the chief until no other sub-agent is on a mission. All of them then wake it once.
What the user did there is only a note, which the chief gets with its next message."""

import secrets

from . import context, prompts
from .store import Conversation, Message, Store

_REPORT_CHARS = 12_000
_TALK_CHARS = 4_000


def answer_of(store: Store, answer: Message) -> str:
    """With what it sent on the way, and what it had done when it failed."""
    return context.said(store, [message for message in store.messages(answer.conversation_id)
                                if message.role == "agent" and answer.id in (message.id, message.turn_id)])


def tell(store: Store, answer_id: str) -> str | None:
    """Belongs in the transaction that ends this answer: its chief is then told exactly once, whatever happens next.

    Returns the chief's conversation when a turn now waits there."""
    answer = store.message(answer_id)
    conversation = store.conversation(answer.conversation_id) if answer else None
    if answer is None or conversation is None or conversation.chief is None:
        return None
    if store.conversation(conversation.chief) is None:
        return None
    # Never named after the answer: the same one can fail, then run again.
    identifier, mission = secrets.token_hex(16), store.is_mission(answer)
    if mission and answer.status in ("done", "failed"):
        store.report(identifier, conversation.chief, _report(store, conversation, answer), conversation.id)
    elif mission:
        _note_cut(store, conversation)
    elif answer.status == "done":
        talk = context.said(store, [*store.turn_messages(answer.id), answer])
        if len(talk) > _TALK_CHARS:
            talk = f"{talk[:_TALK_CHARS]} […]"
        store.note(identifier, conversation.chief, prompts.SUB_AGENT_TALKED.format(
            title=conversation.title, id=conversation.id, talk=talk), conversation.id)
    return conversation.chief if store.gather_reports(conversation.chief) else None


def drop_queue(store: Store, conversation_id: str, among: set[str] | None = None) -> str | None:
    """Empty a queue. A mission may have been stopped before it began: its chief is told, as `tell` does."""
    conversation = store.conversation(conversation_id)
    with store.write():
        dropped = store.drop_queue(conversation_id, among)
        if (conversation is None or conversation.chief is None or store.conversation(conversation.chief) is None
                or conversation_id in store.on_mission(conversation.chief)  # its turn tells it once it is stopped
                or not any(store.is_mission(message) if message.role == "agent" else message.sender
                           for message in dropped)):
            return None
        _note_cut(store, conversation)
        return conversation.chief if store.gather_reports(conversation.chief) else None


def recover(store: Store) -> None:
    """At the start of the server: what was at work was cut."""
    with store.write():
        for answer in store.recover():
            tell(store, answer.id)


def _note_cut(store: Store, conversation: Conversation) -> None:
    assert conversation.chief is not None
    store.note(secrets.token_hex(16), conversation.chief,
               prompts.SUB_AGENT_CUT.format(title=conversation.title, id=conversation.id), conversation.id)


def _report(store: Store, conversation: Conversation, answer: Message) -> str:
    text = answer_of(store, answer)
    if answer.status == "failed":  # its end says the most
        reason = "\n".join(part for part in (answer.failure, answer.error) if part)
        text = text if len(text) <= _REPORT_CHARS else f"[…] {text[-_REPORT_CHARS:]}"
        return prompts.SUB_AGENT_FAILED.format(title=conversation.title, id=conversation.id, reason=reason, text=text)
    if len(text) > _REPORT_CHARS:
        rest = prompts.SUB_AGENT_READ.format(id=conversation.id, start=_REPORT_CHARS)
        text = f"{text[:_REPORT_CHARS]}\n\n{rest}"
    return prompts.SUB_AGENT_DONE.format(title=conversation.title, id=conversation.id, text=text)
