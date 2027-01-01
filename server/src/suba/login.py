"""Signs a CLI in from the app: runs its own login command, and relays its link and its code.

The credentials stay between the CLI and its provider: only the link and a one-time code go through here."""

import asyncio
import re
from collections.abc import Callable
from typing import Any

from .backends import Backend
from .process import ANSI, stop_group, wait_exit

_START_S = 60.0  # for the CLI to print its link
QUIET_S = 1.0  # without output: the CLI now waits for the user
_WAIT_S = 900.0  # for the user to sign in
_FINISH_S = 60.0  # for the CLI to check the code
_LINK = re.compile(r"https://\S+")
_ONE_TIME_CODE = re.compile(r"\b[A-Z0-9]{4}-[A-Z0-9]{4,5}\b")


class Login:
    """One attempt. `view` says where it is: starting, waiting, checking, done, failed or cancelled."""

    def __init__(self, backend: Backend, account: str | None, on_account: Callable[[], None]) -> None:
        """`on_account`: the CLI has the credentials of an account, which may be another one."""
        self._backend = backend
        self._on_account = on_account
        self._arguments = backend.logins[account or next(iter(backend.logins))]
        self._status, self._problem = "starting", ""
        self._link, self._code = "", ""
        self._answer: asyncio.Future[str] = asyncio.get_running_loop().create_future()
        self.waiting = asyncio.Event()  # the link is there, or will never be
        self.task = asyncio.create_task(self._run())

    @property
    def over(self) -> bool:
        return self.task.done()

    def view(self) -> dict[str, Any]:
        """`code` is to enter on the page. With `takes_code`, it is the page that gives one, to send back here."""
        return {"status": self._status, "problem": self._problem, "link": self._link, "code": self._code,
                "takes_code": self._backend.login_takes_code and not self._code}

    def give_code(self, code: str) -> bool:
        if self._status != "waiting" or self._answer.done():
            return False
        self._answer.set_result(code)
        return True

    async def cancel(self) -> None:
        self.task.cancel()
        await asyncio.gather(self.task, return_exceptions=True)

    async def _run(self) -> None:
        try:
            self._problem = await self._sign_in()
            self._status = "failed" if self._problem else "done"
        except asyncio.CancelledError:
            self._status = "cancelled"
            raise
        except OSError as error:
            self._status, self._problem = "failed", str(error)
        finally:
            self.waiting.set()

    async def _sign_in(self) -> str:
        """What went wrong, or ""."""
        if problem := await self._backend.version_problem():
            return problem
        process = await self._backend.start(*self._arguments)
        output = _Output(process)
        try:
            await output.wait_for_link()
            link = _LINK.search(output.text)
            if link is None:
                return output.tail or "its login command gave no link"
            code = _ONE_TIME_CODE.search(_LINK.sub("", output.text))
            self._link, self._code, self._status = link[0], code[0] if code else "", "waiting"
            self.waiting.set()
            ended = asyncio.ensure_future(wait_exit(process, _WAIT_S))
            await asyncio.wait((self._answer, ended), return_when=asyncio.FIRST_COMPLETED)
            if self._answer.done() and process.stdin is not None:
                self._status = "checking"
                output.forget()
                process.stdin.write(f"{self._answer.result()}\n".encode())
                ended.cancel()
                if not await wait_exit(process, _FINISH_S):
                    return f"no answer from its login command. {output.tail}".strip()
            elif not ended.result():
                return "nobody signed in within 15 minutes"
            if process.returncode:
                return output.tail or "the login failed"
            self._on_account()
            return await self._backend.login_problem()
        finally:
            await stop_group(process)
            await output.close()


class _Output:
    """What the CLI prints, read as it comes."""

    def __init__(self, process: asyncio.subprocess.Process) -> None:
        self._process = process
        self._raw = b""
        self._at = asyncio.get_running_loop().time()
        self._reader = asyncio.create_task(self._read())

    @property
    def text(self) -> str:
        return ANSI.sub("", self._raw.decode(errors="replace"))

    @property
    def tail(self) -> str:
        """Its last words, without the decoration that opencode draws."""
        lines = [line.strip("│┌└■●◇ \t\r") for line in self.text.splitlines()]
        return " ".join([line for line in lines if line][-2:])[-300:]

    def forget(self) -> None:
        """Only what comes next matters."""
        self._raw = b""

    async def wait_for_link(self) -> None:
        """Until the link is there and the CLI is silent, or it ended, or it takes too long."""
        loop = asyncio.get_running_loop()
        deadline = loop.time() + _START_S
        while not self._reader.done() and loop.time() < deadline:
            if _LINK.search(self.text) and loop.time() - self._at > QUIET_S:
                return
            await asyncio.sleep(0.05)

    async def _read(self) -> None:
        assert self._process.stdout is not None
        while chunk := await self._process.stdout.read(65536):
            self._raw += chunk
            self._at = asyncio.get_running_loop().time()

    async def close(self) -> None:
        self._reader.cancel()
        await asyncio.gather(self._reader, return_exceptions=True)
