"""Small terminal menus, with a numbered alternative for plain terminals."""

import os
import select
import shutil
import sys
import termios
import tty

_MOVES = {b"\x1b[A": -1, b"\x1bOA": -1, b"k": -1, b"\x1b[B": 1, b"\x1bOB": 1, b"j": 1}


def choose(title: str, options: list[str], *, skip_first: bool = False) -> list[int]:
    """Enter accepts the marked items, or the highlighted row when none are marked."""
    print(f"\n{title}")
    width, height = shutil.get_terminal_size()
    if (not sys.stdout.isatty() or not sys.stdin.isatty() or os.environ.get("TERM") == "dumb"
            or width < 40 or height < len(options) + 4):
        return _numbered(options)
    print("  ↑ ↓ move · Enter selects · Space or numbers for multiple · q to skip")
    entry = sys.stdin.fileno()
    at = len(options) if skip_first else 0
    marked: set[int] = set()
    before = tty.setraw(entry, termios.TCSANOW)
    try:
        while True:
            rows = [f"{i + 1}  [{'x' if i in marked else ' '}] {label}" for i, label in enumerate(options)]
            rows.append("Skip" if not marked else f"Confirm {len(marked)} selected")
            for i, row in enumerate(rows):
                print(f"\r\x1b[2K{'❯' if at == i else ' '} {row}", end="\r\n")
            sys.stdout.flush()
            key = _key(entry)
            if key in (b"", b"\x03", b"\x04"):
                raise KeyboardInterrupt
            if key in (b"q", b"\x1b"):
                return []
            if key in (b"\r", b"\n"):
                return sorted(marked) if marked or at == len(options) else [at]
            if key in _MOVES:
                at = (at + _MOVES[key]) % len(rows)
            elif (key == b" " and at < len(options)) or (key.isdigit() and 1 <= int(key) <= len(options)):
                if key.isdigit():
                    at = int(key) - 1
                marked ^= {at}
                if not marked:
                    at = len(options)  # Enter after unmarking the last item must not select it again
            sys.stdout.write(f"\x1b[{len(rows)}A")
    finally:
        termios.tcsetattr(entry, termios.TCSANOW, before)


def _key(entry: int) -> bytes:
    # SSH can split an arrow across reads, or deliver several keys together.
    key = os.read(entry, 1)
    if key == b"\x1b" and select.select([entry], [], [], 0.2)[0]:
        key += os.read(entry, 1)
        if key in (b"\x1b[", b"\x1bO") and select.select([entry], [], [], 0.2)[0]:
            key += os.read(entry, 1)
    return key


def _numbered(options: list[str]) -> list[int]:
    valid = {str(i + 1) for i in range(len(options))}
    for i, label in enumerate(options, 1):
        print(f"  {i}. {label}")
    while True:
        answer = input("Numbers separated by spaces or commas, Enter to skip: ").strip()
        if answer == "q":
            return []
        numbers = answer.replace(",", " ").split()
        if set(numbers) <= valid:
            return sorted({int(n) - 1 for n in numbers})
        print("Choose numbers from the list.")
