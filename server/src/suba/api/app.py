"""The routes. Each one checks the shape of its request, then calls the service."""

import gzip
import hmac
import logging
import re
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field, fields
from typing import Any, Literal, cast

from starlette.applications import Starlette
from starlette.background import BackgroundTask
from starlette.exceptions import HTTPException
from starlette.requests import ClientDisconnect, Request
from starlette.responses import FileResponse, Response
from starlette.routing import Route
from starlette.types import ASGIApp, Receive, Scope, Send

from ..admin import Admin
from ..attachments import MAX_PREVIEW, NewFile
from ..incognito import Incognito
from ..service import ID, AgentChanges, ModelChoices, Refused, Service
from ..shapes import ShapeError, build, changes
from ..wire import dumps, loads
from .auth import Auth, WrongClock
from .relay import METHODS, Relays
from .stream import EventStream

logger = logging.getLogger(__name__)

MAX_BODY = 1024 * 1024
_STATUS = {"invalid": 400, "clock": 400, "unauthorized": 401, "signature": 403, "expired": 403, "unknown_device": 403,
           "not_found": 404, "conflict": 409, "too_large": 413, "busy": 429, "unavailable": 501, "unreachable": 502,
           "no_space": 507}
_CODES = {404: "not_found", 405: "invalid"}
_COMPRESS_FROM = 2048


@dataclass
class Pairing:
    code: str
    name: str
    key: str
    signature: str


@dataclass
class TokenRequest:
    device: str
    at: int
    signature: str


@dataclass
class DeviceChanges:
    name: str = ""
    push: dict[str, Any] = field(default_factory=dict)
    notify: dict[str, Any] = field(default_factory=dict)


@dataclass
class WidgetsToken:
    token: str = ""
    environment: Literal["production", "development"] = "production"


@dataclass
class SentMessage:
    id: str
    text: str = ""
    agent: str | None = None
    shared: str = ""
    files: list[NewFile] = field(default_factory=list)
    attach: list[str] = field(default_factory=list)
    backend: str | None = None  # with the first message of a conversation, as `agent`
    model: str | None = None
    effort: str | None = None
    opening: bool = False  # what a neutral agent begins with: the server has its text


@dataclass
class Branch:
    conversation: str


@dataclass
class Shown:
    conversation: str | None = None


@dataclass
class ActivityToken:
    token: str


@dataclass
class SecretChanges:
    kind: Literal["variable", "text", "file"] = "variable"
    value: str | None = None
    agents: list[str] | None = None


@dataclass
class ConversationChanges:
    title: str = ""
    pinned: bool = False
    locked: bool = False
    archived: bool = False
    agent: str = ""
    backend: str | None = None
    model: str | None = None
    effort: str | None = None


@dataclass
class FileChanges:
    folder: str | None = None


@dataclass
class Ids:
    ids: list[str]


@dataclass
class ReadThrough:
    position: int


@dataclass
class Retry:
    backend: str | None = None


@dataclass
class OpenIncognito:
    id: str
    agent: str | None = None


@dataclass
class TaskChanges:
    name: str = ""
    schedule: str = ""
    prompt: str = ""
    command: str = ""
    text: str = ""
    agent: str | None = None
    ring: bool = False
    runs: str = ""
    own: bool = False
    paused: bool = False


@dataclass
class TaskDone:
    wake: bool = False


@dataclass
class MemoryChanges:
    file: str
    text: str
    agent: str | None = None


@dataclass
class LoginRequest:
    account: str | None = None


@dataclass
class LoginCode:
    code: str


@dataclass
class ProviderKey:
    key: str = field(repr=False)
    answers: dict[str, str] = field(default_factory=dict)
    replaces: str = ""


@dataclass
class AddedProvider:
    name: str
    url: str
    models: list[str] = field(default_factory=list)
    key: str = field(default="", repr=False)


@dataclass
class SettingChanges:
    archive_after_days: int | None = None
    model_choices: dict[str, ModelChoices] = field(default_factory=dict)


async def _content(request: Request, limit: int = MAX_BODY) -> bytes:
    chunks, size = [], 0
    async for chunk in request.stream():
        size += len(chunk)
        if size > limit:
            raise Refused("too_large", "the body is over 1 MB")
        chunks.append(chunk)
    return b"".join(chunks)


async def _json(request: Request) -> Any:
    try:
        return loads(await _content(request) or b"{}")
    except ValueError as error:
        raise Refused("invalid", "the body is not JSON") from error


async def _changes(request: Request, kind: Any) -> tuple[list[str], dict[str, Any]]:
    """The `ids` of the body, and what changes for all of them."""
    body = await _json(request)
    if not isinstance(body, dict):
        raise Refused("invalid", "expected a mapping")
    return build(Ids, {"ids": body.pop("ids", None)}).ids, changes(kind, body)


async def _body[Body](request: Request, kind: type[Body]) -> Body:
    body: Body = build(kind, await _json(request))
    return body


async def _secret_body[Body](request: Request, kind: type[Body]) -> Body:
    """With a key in it: what is wrong is not quoted."""
    try:
        return await _body(request, kind)
    except ShapeError:
        raise Refused("invalid", f"expected {', '.join(one.name for one in fields(cast(Any, kind)))}") from None


def _reply(request: Request, data: Any, status: int = 200) -> Response:
    body = dumps(data).encode()
    headers = {"cache-control": "no-store"}
    if len(body) > _COMPRESS_FROM and "gzip" in request.headers.get("accept-encoding", ""):
        body, headers["content-encoding"] = gzip.compress(body, 5), "gzip"
    return Response(body, status, headers, "application/json")


def _number(request: Request, name: str) -> int | None:
    text = request.query_params.get(name)
    if text is None:
        return None
    if not text.isdecimal():
        raise Refused("invalid", f"{name}: expected a number")
    return int(text)


class Api:
    def __init__(self, service: Service, admin: Admin, incognito: Incognito, auth: Auth, relays: Relays) -> None:
        self._service = service
        self._admin = admin
        self._incognito = incognito
        self._relays = relays
        self._auth = auth
        self.app: ASGIApp = _Guard(self._routes(), auth)

    def _of(self, request: Request, kind: str) -> tuple[Service, str]:
        """The object of the path, and who has it: the incognito conversations have a service of their own."""
        identifier = request.path_params["id"]
        return self._incognito.service_of(kind, identifier) or self._service, identifier

    def _routes(self) -> Starlette:
        def route(method: str, path: str, handler: Callable[[Request], Awaitable[Response]]) -> Route:
            return Route(f"/v1{path}", handler, methods=[method])

        return Starlette(routes=[
            route("POST", "/pair", self.pair),
            route("POST", "/token", self.token),
            route("GET", "/devices", self.devices),
            route("PATCH", "/devices/{id}", self.change_device),
            route("DELETE", "/devices/{id}", self.remove_device),
            route("PUT", "/shown", self.show),
            route("POST", "/glance", self.glance),
            route("GET", "/bootstrap", self.bootstrap),
            route("GET", "/stream", self.stream),
            route("PATCH", "/conversations", self.change_conversations),
            route("POST", "/conversations/delete", self.delete_conversations),
            route("GET", "/conversations/{id}/messages", self.messages),
            route("POST", "/conversations/{id}/messages", self.send),
            route("POST", "/conversations/{id}/read", self.read),
            route("POST", "/conversations/{id}/stop", self.stop),
            route("GET", "/search", self.search),
            route("GET", "/messages/{id}/steps", self.steps),
            route("POST", "/messages/{id}/retry", self.retry),
            route("POST", "/messages/{id}/resume", self.resume),
            route("POST", "/messages/{id}/join", self.join),
            route("POST", "/messages/{id}/branch", self.branch),
            route("DELETE", "/messages/{id}", self.delete_message),
            route("GET", "/commands", self.commands),
            route("PUT", "/messages/{id}/activity", self.activity),
            route("POST", "/blocks/{id}", self.answer_block),
            route("GET", "/files", self.files),
            route("PATCH", "/files", self.change_files),
            route("POST", "/files/delete", self.delete_files),
            route("GET", "/files/{id}", self.file),
            route("GET", "/files/{id}/preview", self.preview),
            route("PUT", "/files/{id}/preview", self.set_preview),
            route("GET", "/files/{id}/parts", self.missing_parts),
            route("PUT", "/files/{id}/parts/{n:int}", self.receive_part),
            route("GET", "/agents/{id}", self.agent),
            route("POST", "/agents", self.add_agent),
            route("PATCH", "/agents/{id}", self.change_agent),
            route("DELETE", "/agents/{id}", self.delete_agent),
            route("GET", "/backends", self.backends),
            route("GET", "/mcp-servers", self.mcp_servers),
            route("GET", "/skills", self.skills),
            route("GET", "/secrets", self.secrets),
            route("PUT", "/secrets/{name}", self.set_secret),
            route("DELETE", "/secrets/{name}", self.delete_secret),
            route("PATCH", "/settings", self.change_settings),
            route("POST", "/incognito", self.open_incognito),
            route("POST", "/incognito/{id}/keep", self.keep_incognito),
            route("DELETE", "/incognito/{id}", self.close_incognito),
            route("PATCH", "/tasks/{id}", self.change_task),
            route("DELETE", "/tasks/{id}", self.delete_task),
            route("POST", "/tasks/{id}/run", self.run_task),
            route("POST", "/tasks/{id}/done", self.finish_task),
            route("DELETE", "/tasks/{id}/done", self.unfinish_task),
            route("POST", "/webhook/{name}", self.webhook),
            route("GET", "/memory", self.memory),
            route("PATCH", "/memory", self.change_memory),
            route("POST", "/memory/changes/{id}/undo", self.undo_memory),
            route("GET", "/usage", self.usage),
            route("GET", "/usage/history", self.usage_history),
            route("GET", "/backends/{name}/login", self.login),
            route("POST", "/backends/{name}/login", self.start_login),
            route("POST", "/backends/{name}/login/code", self.give_login_code),
            route("DELETE", "/backends/{name}/login", self.cancel_login),
            route("GET", "/backends/{name}/providers", self.providers),
            route("POST", "/backends/{name}/providers", self.add_provider),
            route("PUT", "/backends/{name}/providers/{provider}", self.change_provider),
            route("DELETE", "/backends/{name}/providers/{provider}", self.remove_provider),
            route("PUT", "/backends/{name}/providers/{provider}/key", self.set_provider_key),
            route("DELETE", "/backends/{name}/connections/{connection}", self.disconnect_provider),
            route("GET", "/voices", self.voices),
            route("GET", "/messages/{id}/speech", self.speech),
            route("GET", "/status", self.status),
            route("POST", "/update", self.update),
            route("GET", "/export", self.export),
            Route("/v1/relay/{name}/{path:path}", self._relays.forward, methods=METHODS),
        ], exception_handlers={Refused: _refused, ShapeError: _refused, HTTPException: _refused,
                               ClientDisconnect: _gone, Exception: _refused})

    # ── access ──

    async def pair(self, request: Request) -> Response:
        body = await _body(request, Pairing)
        device = self._auth.pair(body.code, body.name, body.key, body.signature)
        return _reply(request, {"device": device.id}, 201)

    async def token(self, request: Request) -> Response:
        body = await _body(request, TokenRequest)
        return _reply(request, {"token": self._auth.token(body.device, body.at, body.signature)})

    async def devices(self, request: Request) -> Response:
        return _reply(request, {"devices": self._service.devices(), "current": request.state.device})

    async def change_device(self, request: Request) -> Response:
        values = changes(DeviceChanges, await _json(request))
        return _reply(request, self._service.change_device(request.path_params["id"], values))

    async def remove_device(self, request: Request) -> Response:
        self._auth.remove(request.path_params["id"])
        return _reply(request, {})

    async def show(self, request: Request) -> Response:
        self._service.show(request.state.device, (await _body(request, Shown)).conversation)
        return _reply(request, {})

    async def glance(self, request: Request) -> Response:
        body = await _body(request, WidgetsToken)
        return _reply(request, self._service.glance(request.state.device, body.token, body.environment))

    # ── conversations ──

    async def bootstrap(self, request: Request) -> Response:
        return _reply(request, self._service.bootstrap())

    async def stream(self, request: Request) -> Response:
        after = _number(request, "after")
        subscription = self._service.follow(request.query_params.get("epoch", ""), after or 0, request.state.device)
        return EventStream(subscription)  # type: ignore[return-value]  # an ASGI app, which is all that Starlette needs

    async def change_conversations(self, request: Request) -> Response:
        ids, values = await _changes(request, ConversationChanges)
        for identifier in ids:  # an incognito one may choose its model too
            if private := self._incognito.service_of("conversation", identifier):
                private.change_conversations([identifier], dict(values))
        self._service.change_conversations([one for one in ids if one not in self._incognito.rooms], values)
        return _reply(request, {})

    async def delete_conversations(self, request: Request) -> Response:
        for identifier in (await _body(request, Ids)).ids:
            await self._service.delete(identifier)
        return _reply(request, {})

    async def messages(self, request: Request) -> Response:
        service, identifier = self._of(request, "conversation")
        return _reply(request, {"messages": service.page(
            identifier, before=_number(request, "before"), around=_number(request, "around"))})

    async def send(self, request: Request) -> Response:
        body = await _body(request, SentMessage)
        service, identifier = self._of(request, "conversation")
        if request.query_params.get("incognito") == "1" and identifier not in self._incognito.rooms:
            raise Refused("not_found", "this incognito conversation is over")  # or it would begin one that stays
        choice = {key: value for key in ("backend", "model", "effort") if (value := getattr(body, key)) is not None}
        return _reply(request, service.send(
            identifier, body.id, body.text, agent=body.agent, shared=body.shared, files=body.files,
            attach=body.attach, choice=choice, hold=request.query_params.get("hold") == "1",
            opening=body.opening), 201)

    async def read(self, request: Request) -> Response:
        service, identifier = self._of(request, "conversation")
        service.read(identifier, (await _body(request, ReadThrough)).position)
        return _reply(request, {})

    async def stop(self, request: Request) -> Response:
        service, identifier = self._of(request, "conversation")
        await service.stop(identifier)
        return _reply(request, {})

    async def search(self, request: Request) -> Response:
        found = await self._service.search(
            request.query_params.get("q", ""), agent=request.query_params.get("agent", ""),
            before=_number(request, "before"))
        return _reply(request, {"found": [
            {"conversation": one.conversation_id, "title": one.title, "at": one.at, "locked": one.locked,
             "message": one.message_id, "source": one.source, "extract": one.extract, "n": one.n} for one in found]})

    # ── messages ──

    async def steps(self, request: Request) -> Response:
        service, identifier = self._of(request, "message")
        return _reply(request, {"steps": service.steps(identifier)})

    async def retry(self, request: Request) -> Response:
        backend = (await _body(request, Retry)).backend
        service, identifier = self._of(request, "message")
        return _reply(request, service.retry(identifier, backend))

    async def resume(self, request: Request) -> Response:
        service, identifier = self._of(request, "message")
        return _reply(request, service.resume(identifier), 201)

    async def join(self, request: Request) -> Response:
        service, identifier = self._of(request, "message")
        return _reply(request, service.join(identifier))

    async def branch(self, request: Request) -> Response:
        conversation = (await _body(request, Branch)).conversation
        service, identifier = self._of(request, "message")
        if service is not self._service:
            raise Refused("conflict", "keep this incognito conversation first")
        return _reply(request, await service.branch(identifier, conversation), 201)

    async def commands(self, request: Request) -> Response:
        query = request.query_params
        return _reply(request, {"commands": self._service.commands(query.get("backend", ""), query.get("agent"))})

    async def delete_message(self, request: Request) -> Response:
        service, identifier = self._of(request, "message")
        if through := request.query_params.get("through"):
            await service.go_back(identifier, through)
        else:
            service.delete_message(identifier)
        return _reply(request, {})

    async def activity(self, request: Request) -> Response:
        token = (await _body(request, ActivityToken)).token
        service, identifier = self._of(request, "message")
        service.set_activity(identifier, request.state.device, token)
        return _reply(request, {})

    async def answer_block(self, request: Request) -> Response:
        body = await _json(request)
        if not isinstance(body, dict):
            raise Refused("invalid", "expected a mapping")
        service, identifier = self._of(request, "block")
        return _reply(request, service.answer_block(identifier, body))

    # ── files ──

    async def files(self, request: Request) -> Response:
        query = request.query_params
        try:
            before = float(query["before"]) if "before" in query else None
        except ValueError as error:
            raise Refused("invalid", "before: expected a date in seconds") from error
        return _reply(request, self._service.files(
            query.get("q", ""), query.get("kind", ""), before, query.get("folder", "")))

    async def change_files(self, request: Request) -> Response:
        self._service.change_files(*await _changes(request, FileChanges))
        return _reply(request, {})

    async def delete_files(self, request: Request) -> Response:
        self._service.delete_files((await _body(request, Ids)).ids)
        return _reply(request, {})

    async def file(self, request: Request) -> Response:
        service, identifier = self._of(request, "file")
        file, path = service.file(identifier)
        # Never shown by a browser as part of this site: a page of an agent is not ours.
        return FileResponse(path, media_type=file.mime, filename=file.name, headers={
            "x-content-type-options": "nosniff", "content-security-policy": "sandbox", "cache-control": "private"})

    async def preview(self, request: Request) -> Response:
        service, identifier = self._of(request, "file")
        return FileResponse(service.preview(identifier), media_type="image/jpeg")

    async def set_preview(self, request: Request) -> Response:
        service, identifier = self._of(request, "file")
        service.set_preview(identifier, await _content(request, MAX_PREVIEW))
        return _reply(request, {})

    async def missing_parts(self, request: Request) -> Response:
        service, identifier = self._of(request, "file")
        return _reply(request, service.missing_parts(identifier))

    async def receive_part(self, request: Request) -> Response:
        service, identifier = self._of(request, "file")
        await service.receive_part(identifier, request.headers.get("upload-key", ""), request.path_params["n"],
                                   request.stream())
        return _reply(request, {})

    # ── agents ──

    async def agent(self, request: Request) -> Response:
        return _reply(request, self._service.agent(request.path_params["id"]))

    async def add_agent(self, request: Request) -> Response:
        return _reply(request, self._service.add_agent(changes(AgentChanges, await _json(request))), 201)

    async def change_agent(self, request: Request) -> Response:
        values = changes(AgentChanges, await _json(request))
        return _reply(request, self._service.change_agent(request.path_params["id"], values))

    async def delete_agent(self, request: Request) -> Response:
        self._service.delete_agent(request.path_params["id"])
        return _reply(request, {})

    async def backends(self, request: Request) -> Response:
        return _reply(request, {"backends": await self._service.backends()})

    async def mcp_servers(self, request: Request) -> Response:
        return _reply(request, {"servers": self._service.mcp_servers()})

    async def skills(self, request: Request) -> Response:
        return _reply(request, {"skills": self._service.skills()})

    async def secrets(self, request: Request) -> Response:
        return _reply(request, {"secrets": self._service.secrets()})

    async def set_secret(self, request: Request) -> Response:
        body = await _body(request, SecretChanges)
        self._service.set_secret(request.path_params["name"], value=body.value, agents=body.agents,
                                 kind=body.kind)
        return _reply(request, {})

    async def delete_secret(self, request: Request) -> Response:
        self._service.delete_secret(request.path_params["name"])
        return _reply(request, {})

    # ── incognito ──

    async def open_incognito(self, request: Request) -> Response:
        body = await _body(request, OpenIncognito)
        if not ID.fullmatch(body.id):
            raise Refused("invalid", f"{body.id!r} is not an identifier")
        return _reply(request, self._incognito.open(body.id, body.agent, request.state.device), 201)

    async def keep_incognito(self, request: Request) -> Response:
        await self._incognito.keep(request.path_params["id"])
        return _reply(request, {})

    async def close_incognito(self, request: Request) -> Response:
        await self._incognito.close(request.path_params["id"])
        return _reply(request, {})

    # ── tasks, webhooks and memory ──

    async def change_task(self, request: Request) -> Response:
        values = changes(TaskChanges, await _json(request))
        return _reply(request, self._admin.change_task(request.path_params["id"], values))

    async def delete_task(self, request: Request) -> Response:
        self._admin.delete_task(request.path_params["id"])
        return _reply(request, {})

    async def run_task(self, request: Request) -> Response:
        self._admin.run_task(request.path_params["id"])
        return _reply(request, {}, 202)

    async def finish_task(self, request: Request) -> Response:
        body = await _body(request, TaskDone)
        return _reply(request, self._admin.finish_task(request.path_params["id"], body.wake))

    async def unfinish_task(self, request: Request) -> Response:
        return _reply(request, self._admin.unfinish_task(request.path_params["id"]))

    async def webhook(self, request: Request) -> Response:
        payload = (await _content(request)).decode(errors="replace")
        self._admin.call_webhook(request.path_params["name"], request.headers.get("x-webhook-secret", ""), payload)
        return _reply(request, {}, 202)

    async def memory(self, request: Request) -> Response:
        return _reply(request, self._admin.memory())

    async def change_memory(self, request: Request) -> Response:
        body = await _body(request, MemoryChanges)
        return _reply(request, self._admin.change_memory(body.file, body.text, body.agent))

    async def undo_memory(self, request: Request) -> Response:
        return _reply(request, self._admin.undo_memory(request.path_params["id"]))

    # ── the CLIs ──

    async def usage(self, request: Request) -> Response:
        return _reply(request, self._admin.usage())

    async def usage_history(self, request: Request) -> Response:
        days = _number(request, "days")
        return _reply(request, self._admin.usage_history(30 if days is None else days))

    async def login(self, request: Request) -> Response:
        return _reply(request, self._admin.login(request.path_params["name"]))

    async def start_login(self, request: Request) -> Response:
        account = (await _body(request, LoginRequest)).account
        return _reply(request, await self._admin.start_login(request.path_params["name"], account), 201)

    async def give_login_code(self, request: Request) -> Response:
        code = (await _body(request, LoginCode)).code
        return _reply(request, self._admin.give_login_code(request.path_params["name"], code))

    async def cancel_login(self, request: Request) -> Response:
        await self._admin.cancel_login(request.path_params["name"])
        return _reply(request, {})

    async def providers(self, request: Request) -> Response:
        return _reply(request, await self._admin.providers(request.path_params["name"]))

    async def set_provider_key(self, request: Request) -> Response:
        body = await _secret_body(request, ProviderKey)
        return _reply(request, await self._admin.set_provider_key(
            request.path_params["name"], request.path_params["provider"], body.key, body.answers, body.replaces))

    async def add_provider(self, request: Request) -> Response:
        body = await _secret_body(request, AddedProvider)
        return _reply(request, await self._admin.add_provider(
            request.path_params["name"], body.name, body.url, body.models, body.key), 201)

    async def change_provider(self, request: Request) -> Response:
        body = await _secret_body(request, AddedProvider)
        return _reply(request, await self._admin.change_provider(
            request.path_params["name"], request.path_params["provider"], body.name, body.url, body.models, body.key))

    async def remove_provider(self, request: Request) -> Response:
        await self._admin.remove_provider(request.path_params["name"], request.path_params["provider"])
        return _reply(request, {})

    async def disconnect_provider(self, request: Request) -> Response:
        await self._admin.disconnect_provider(request.path_params["name"], request.path_params["connection"])
        return _reply(request, {})

    async def voices(self, request: Request) -> Response:
        return _reply(request, {"voices": await self._admin.voices()})

    async def speech(self, request: Request) -> Response:
        # Not for an incognito conversation: the text goes to Google or to Microsoft.
        return Response(await self._admin.speech(request.path_params["id"]), media_type="audio/mpeg",
                        headers={"cache-control": "private"})

    # ── the server ──

    async def status(self, request: Request) -> Response:
        checks = {"checks": await self._admin.checks()} if "checks" in request.query_params else {}
        return _reply(request, {**self._admin.status(), **checks})

    async def update(self, request: Request) -> Response:
        self._admin.update()
        return _reply(request, {}, 202)

    async def export(self, request: Request) -> Response:
        path = await self._admin.export()
        return FileResponse(path, media_type="application/gzip", filename="suba.tar.gz",
                            background=BackgroundTask(path.unlink))

    async def change_settings(self, request: Request) -> Response:
        return _reply(request, self._service.change_settings(changes(SettingChanges, await _json(request))))


async def _refused(request: Request, error: Exception) -> Response:
    extra = {}
    if isinstance(error, Refused):
        code, message = error.code, str(error)
        extra = {"now": error.now} if isinstance(error, WrongClock) else {}
    elif isinstance(error, ShapeError):
        code, message = "invalid", str(error)
    elif isinstance(error, HTTPException):
        code, message = _CODES.get(error.status_code, "invalid"), error.detail
        return _reply(request, {"error": {"code": code, "message": message}}, error.status_code)
    else:  # Starlette then raises it again, and uvicorn logs it
        return _reply(request, {"error": {"code": "internal", "message": type(error).__name__}}, 500)
    return _reply(request, {"error": {"code": code, "message": message, **extra}}, _STATUS.get(code, 400))


async def _gone(request: Request, error: Exception) -> Response:
    """The iPhone lost its network in the middle of a request: nothing to say, and nobody to say it to."""
    return Response(status_code=400)


class _Guard:
    """Nothing but the routes below answers without a token."""

    # An upload in the background cannot renew a token: the key of the file takes its place.
    _OPEN = re.compile(r"/v1/(?:pair|token|files/[A-Za-z0-9_-]+/parts/\d+|webhook/[^/]+)")

    def __init__(self, app: ASGIApp, auth: Auth) -> None:
        self._app = app
        self._auth = auth

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] == "http" and not self._OPEN.fullmatch(scope["path"]):
            request = Request(scope)
            kind, _, token = request.headers.get("authorization", "").partition(" ")
            device = self._auth.device_of(token) if hmac.compare_digest(kind.lower(), "bearer") else None
            if device is None:
                response = await _refused(request, Refused("unauthorized", "a token is needed"))
                return await response(scope, receive, send)
            request.state.device = device
        await self._app(scope, receive, send)
