"""Passes requests on to other services of the local network, which the app reaches through this server.

It knows nothing of them, and never gives them the app's token."""

from collections.abc import AsyncIterator

import httpx
from starlette.background import BackgroundTask
from starlette.requests import Request
from starlette.responses import Response, StreamingResponse

from ..config import Relay
from ..service import Refused
from ..vault import Vault

METHODS = ["GET", "POST", "PUT", "PATCH", "DELETE"]
_ASKED = ("content-type", "content-length", "accept", "range", "if-none-match", "if-modified-since")
_ANSWERED = ("content-type", "content-length", "content-range", "content-disposition", "accept-ranges", "etag",
             "last-modified", "cache-control")


class Relays:
    def __init__(self, relays: dict[str, Relay], vault: Vault) -> None:
        self._relays = relays
        self._vault = vault
        # No timeout while reading: the other service may have a stream of events too.
        self._http = httpx.AsyncClient(timeout=httpx.Timeout(20, read=None), trust_env=False)

    async def close(self) -> None:
        await self._http.aclose()

    async def forward(self, request: Request) -> Response:
        name, path = request.path_params["name"], request.path_params["path"]
        relay = self._relays.get(name)
        if relay is None:
            raise Refused("not_found", f"there is no relay {name!r}")
        if ".." in path.split("/"):
            raise Refused("invalid", "the path leaves the service")
        headers = {key: request.headers[key] for key in _ASKED if key in request.headers}
        try:
            headers |= {key: self._vault.expand(value) for key, value in relay.headers.items()}
        except KeyError as error:
            raise Refused("unavailable", f"{error} is not set in .env") from error
        content = _content(request) if "content-length" in headers else None
        # As it was written: decoding it, then encoding it again, may change it.
        written = request.scope["raw_path"].decode("latin-1").split("/relay/", 1)[1].partition("/")[2]
        query = f"?{request.url.query}" if request.url.query else ""
        asked = self._http.build_request(request.method, f"{relay.url.rstrip('/')}/{written}{query}", headers=headers,
                                         content=content)
        try:
            answer = await self._http.send(asked, stream=True)
        except httpx.HTTPError as error:
            raise Refused("unreachable", f"{name} does not answer: {type(error).__name__}") from error
        return StreamingResponse(answer.aiter_raw(), answer.status_code,
                                 {key: answer.headers[key] for key in (*_ANSWERED, "content-encoding")
                                  if key in answer.headers}, background=BackgroundTask(answer.aclose))


async def _content(request: Request) -> AsyncIterator[bytes]:
    async for chunk in request.stream():
        yield chunk
