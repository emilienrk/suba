"""Which devices may talk to the server: pairing with a one-time code, then short-lived tokens for signed requests.

The private key never leaves the iPhone. Only its public key is kept here, and the tokens live in memory."""

import base64
import binascii
import hashlib
import secrets
import time

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
from cryptography.hazmat.primitives.hashes import SHA256

from ..events import Events
from ..service import Refused
from ..store import Device, Store

CODE_S = 300
TOKEN_S = 86400
_CLOCK_MS = 300_000


class WrongClock(Refused):
    """The date of the request is too far from the server's."""

    def __init__(self) -> None:
        super().__init__("clock", "the device's clock is wrong")
        self.now = _now_ms()


class Auth:
    def __init__(self, store: Store, events: Events) -> None:
        self._store = store
        self._events = events
        self._codes: dict[str, tuple[float, Device | None]] = {}  # code -> its end, and who used it
        self._tokens: dict[bytes, tuple[str, float]] = {}  # digest -> device, and its end

    # ── pairing ──

    def new_code(self) -> str:
        """Valid once, for five minutes."""
        now = time.time()
        self._codes = {code: known for code, known in self._codes.items() if known[0] > now}
        code = secrets.token_urlsafe(24)
        self._codes[code] = (now + CODE_S, None)
        return code

    def paired(self, code: str) -> Device | None:
        """The device that used this code. Raises Refused once it is too late."""
        end, device = self._codes.get(code, (0.0, None))
        if device is None and end < time.time():
            raise Refused("expired", "this code has expired")
        return device

    def pair(self, code: str, name: str, public_key: str, signature: str) -> Device:
        """`signature` is the code's, to prove that the device holds the private key."""
        end, used = self._codes.get(code, (0.0, None))
        if used is not None or end < time.time():
            raise Refused("expired", "this code has expired: run `suba pair` again")
        key = _decode(public_key)
        _verify(key, signature, code)
        identifier = secrets.token_hex(8)
        self._store.add_device(identifier, " ".join(name.split())[:60] or "iPhone", key)
        device = self._store.device(identifier)
        assert device is not None
        self._codes[code] = (end, device)
        return device

    # ── tokens ──

    def token(self, device_id: str, at: int, signature: str) -> str:
        """`signature` is of the device and the date, in milliseconds. The same one is never accepted twice."""
        device = self._store.device(device_id)
        if device is None:
            raise Refused("unknown_device", "this device is not paired any more")
        _verify(device.public_key, signature, f"token\n{device_id}\n{at}")
        if abs(at - _now_ms()) > _CLOCK_MS or at <= device.signed_at:
            raise WrongClock
        self._store.signed(device_id, at)
        now = time.time()
        self._tokens = {digest: known for digest, known in self._tokens.items() if known[1] > now}
        token = secrets.token_urlsafe(32)
        self._tokens[_digest(token)] = (device_id, now + TOKEN_S)
        return token

    def device_of(self, token: str) -> str | None:
        device, end = self._tokens.get(_digest(token), ("", 0.0))
        return device if end > time.time() else None

    def remove(self, device_id: str) -> None:
        """Its tokens and its streams end at once."""
        if self._store.device(device_id) is None:
            raise Refused("not_found", "there is no such device")
        self._tokens = {digest: known for digest, known in self._tokens.items() if known[0] != device_id}
        self._store.delete_device(device_id)
        self._events.close(device_id)


def _now_ms() -> int:
    return int(time.time() * 1000)


def _digest(token: str) -> bytes:
    return hashlib.sha256(token.encode()).digest()


def _decode(text: str) -> bytes:
    try:
        return base64.b64decode(text, validate=True)
    except (binascii.Error, ValueError) as error:
        raise Refused("invalid", "not base64") from error


def _verify(public_key: bytes, signature: str, message: str) -> None:
    """CryptoKit's forms: x963Representation for the key, rawRepresentation for the signature."""
    raw = _decode(signature)
    try:
        key = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), public_key)
        if len(raw) != 64:
            raise InvalidSignature
        whole = encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big"))
        key.verify(whole, message.encode(), ec.ECDSA(SHA256()))
    except (InvalidSignature, ValueError) as error:
        raise Refused("signature", "the signature is wrong") from error
