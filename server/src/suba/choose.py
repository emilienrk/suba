"""A list to tick in the terminal."""

import os
import sys
import termios
import tty

_KEYS = {b"\x1b[A": "up", b"\x1bOA": "up", b"k": "up", b"\x1b[B": "down", b"\x1bOB": "down", b"j": "down",
         b" ": "tick", b"\r": "done", b"\n": "done", b"\x03": "stop", b"\x04": "stop", b"": "stop"}


def choose(title: str, options: list[str]) -> list[int]:
    """The places of those that the user ticks. Raises KeyboardInterrupt."""
    entry = sys.stdin.fileno()
    before = termios.tcgetattr(entry)
    ticked: set[int] = set()
    at = 0
    print(f"{title}\n  ↑ ↓ to move, Space to tick, Enter to go on")
    try:
        tty.setraw(entry)
        _show(options, ticked, at)
        while (key := _KEYS.get(os.read(entry, 8))) != "done":
            if key == "stop":
                raise KeyboardInterrupt
            if key == "tick":
                ticked ^= {at}
            elif key:
                at = (at + (1 if key == "down" else -1)) % len(options)
            sys.stdout.write(f"\x1b[{len(options)}A")
            _show(options, ticked, at)
    finally:
        termios.tcsetattr(entry, termios.TCSADRAIN, before)
    return sorted(ticked)


def _show(options: list[str], ticked: set[int], at: int) -> None:
    for place, option in enumerate(options):
        # In raw mode, a new line does not go back to the left by itself.
        sys.stdout.write(f"\r\x1b[2K{'❯' if place == at else ' '} {'◉' if place in ticked else '○'} {option}\r\n")
    sys.stdout.flush()
