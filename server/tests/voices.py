"""Listen to Google's voices, to choose one. It asks for the key, keeps it nowhere, and sends Google about 900 characters:

    uv run python -m tests.voices [fr-FR-Chirp3-HD-Kore …]"""

import asyncio
import getpass
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace

from suba.config import GoogleVoiceConfig
from suba.google_voice import Google, GoogleProblem
from suba.spoken import join, pieces

VOICES = [f"fr-FR-Chirp3-HD-{name}" for name in ("Kore", "Charon", "Aoede")]
TEXT = """J'ai fait le merge de la pull request, et le build est vert. Par contre, le rate limit de l'API bloque encore le \
deployment. Tu veux que je lance un rollback tout de suite, ou qu'on attende la prochaine release ?"""


async def main() -> None:
    key = os.environ.get("GOOGLE_TTS_API_KEY") or getpass.getpass("The key of Google (not shown): ")
    google = Google(GoogleVoiceConfig(), SimpleNamespace(value=lambda name: key.strip()))  # type: ignore[arg-type]
    folder = Path(tempfile.mkdtemp(prefix="suba-voices-"))
    voices = sys.argv[1:] or VOICES
    parts = pieces(TEXT, 130)
    for name, voice, texts in [*((voice, voice, [TEXT]) for voice in voices),
                               (f"{voices[0]}, in {len(parts)} requests: the joins must not be heard", voices[0], parts)]:
        try:
            sound = join([await google.say(text, voice) for text in texts])
        except GoogleProblem as problem:
            sys.exit(f"{voice}: {problem}")
        file = folder / f"{voice}-{len(texts)}.mp3"
        file.write_bytes(sound)
        print(f"{name}\n  {file}")
        if player := shutil.which("afplay") or shutil.which("mpv"):
            subprocess.run([player, file], check=False)


if __name__ == "__main__":
    asyncio.run(main())
