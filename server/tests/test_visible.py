"""What is shown of a text while it is being written."""

import random

import pytest

from suba.visible import HIDDEN, Mask, Visible, split_media, split_title


def shown(pieces: list[str], *secrets: str) -> str:
    visible = Visible(Mask(secrets))
    return "".join(visible.add(piece) for piece in pieces)


@pytest.mark.parametrize(("text", "expected"), [
    ("It is up", "It is up"), ("It is up.\n\n", "It is up."), ("It is up.\nTIT", "It is up."),
    ("It is up.\n\n**TITLE: Server", "It is up."), ("It is up.\n\nThe disk", "It is up.\n\nThe disk"), ("TI", ""),
    ("It is up.\nTITLE: a\n", "It is up."), ("TITLE: a\nmore text", "TITLE: a\nmore text"), ("Title", "Title"), ("- one\n- ", "- one"),
    ("Here:\nMEDIA:/a/b.png\n\nDone", "Here:\n\n\nDone"), ("Here:\nMEDIA:/a/b", "Here:"), ("MED", ""), ("MEDal", "MEDal")])
def test_lines_for_the_server_are_never_shown(text: str, expected: str) -> None:
    assert shown([text]) == shown(list(text)) == expected


def test_secrets_of_the_final_text() -> None:
    mask = Mask(["password-1", "password-12", "short"])
    assert mask("a password-12, b password-1 short") == f"a {HIDDEN}, b {HIDDEN} short"
    assert Mask([])("text") == "text"


@pytest.mark.parametrize("seed", range(40))
def test_no_secret_goes_through_whatever_the_pieces(seed: int) -> None:
    dice = random.Random(seed)
    alphabet = "ab1"  # so that secrets look like each other, and like the text around them
    secrets = ["".join(dice.choices(alphabet, k=dice.randint(8, 11))) for _ in range(4)]
    secrets.append(secrets[0] + "ab")  # one that begins with another
    mask = Mask(secrets)
    for _ in range(60):
        text = "".join(dice.choice([*secrets, dice.choice(secrets)[:dice.randint(1, 8)], " ", "\n", "b"]) for _ in range(9))
        visible, at = Visible(mask), 0
        whole = ""
        while at < len(text):
            size = dice.randint(1, 6)
            whole += visible.add(text[at:at + size])
            at += size
            assert not any(secret in whole for secret in secrets)
        # What was shown is the beginning of the final text, blank lines aside.
        final = "".join(mask(text).split())
        assert final.startswith("".join(whole.split()))
        rest = visible.add("\nx")
        assert "".join((whole + rest).split()) == final + "x"


def test_files_and_title() -> None:
    assert split_media("Here:\n- `MEDIA:/a/b c.png`\nMEDIA: /d.pdf\n\nDone") == ("Here:\n\nDone", ["/a/b c.png", "/d.pdf"])
    assert split_media("No media: here") == ("No media: here", [])
    assert split_title("It is up.\n\n**TITLE: Server status**") == ("It is up.", "Server status")
    assert split_title("TITLE: a\nmore") == ("TITLE: a\nmore", "")
