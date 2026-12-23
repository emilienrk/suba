# Suba

One iPhone app for the agents that you already pay for: Claude Code, Codex, Antigravity and opencode, on your own server.

- `server/`: the server, in Python. It keeps the conversations, runs the CLIs and talks to the app. MIT.
- `ios/`: the app, in Swift.
- [`docs/api.md`](docs/api.md): the contract between the two.

## Install the server

On a Linux machine with systemd, as a normal user:

```sh
curl -fsSL https://raw.githubusercontent.com/emilienrk/suba/main/install.sh | bash
```

Add `SUBA_EXTRAS="tts stt"` before `bash` to have answers read aloud, and voice notes written down on the server. Then:

1. Set `api.url` in `~/.suba/config.yaml`, the https address that the iPhone reaches.
   [`config.example.yaml`](server/config.example.yaml) lists every setting.
2. `suba service` starts the server, now and at every boot.
3. `suba doctor` checks everything, the public address included.
4. `suba pair` shows a QR code: scan it with the app.

### Behind a proxy

The app keeps one stream of events open, which nothing may hold back. With Caddy:

```
suba.example.com {
    reverse_proxy 127.0.0.1:8766 {
        flush_interval -1
    }
}
```

Do not add `encode` to that site: it delays the stream. The server sends compressed answers itself. When the proxy is on
another machine, set `api.host` to the address that it uses. With Cloudflare Access, put the two headers of a service
token in `api.headers`: the QR code gives them to the app.

### Notifications

Create a key for Apple's notifications in your developer account, copy it to the server, and fill in `push`:

```yaml
push: {key: ~/.suba/apns.p8, key_id: ABC1234567, team_id: DEF1234567, topic: your.app.bundle.id}
```

### Google's voices

The `tts` extra reads the answers aloud with Microsoft's voices. Google's Chirp 3 HD voices need a key, and no extra:

1. In a project of [Google Cloud](https://console.cloud.google.com) that has billing, enable the Cloud Text-to-Speech API.
2. In *APIs & Services › Credentials*, create an API key. Restrict it to the Cloud Text-to-Speech API, and to the public
   address of your server if that never changes. Or in one line:
   `gcloud services api-keys create --display-name=suba --api-target=service=texttospeech.googleapis.com --allowed-ips=203.0.113.7`
3. Add `GOOGLE_TTS_API_KEY=…` to `~/.suba/.env`: no need to restart. `suba doctor` tries it.

Google gives a million characters a month, then bills. suba counts those that it sends and stops at 900,000: the `tts` extra
then takes over, as it does whenever Google fails. The million is for the whole billing account, and suba only knows its own
part: `google_voice.monthly_characters` lowers the limit. To hear a few voices first, from `server/`:
`uv run python -m tests.voices`.

## Good to know

- Everything is in `~/.suba`. To back it up while the server runs: `sqlite3 ~/.suba/data.db ".backup copy.db"`, or the
  export of the app.
- Secrets stay in `~/.suba/.env`. The app writes them, and nobody reads them back. They are masked in what the agents
  write, but an agent with a terminal runs as you: it could read that file.
- An agent without its terminal can only read the files that you attach. Turning the web off does not stop an agent that
  has a terminal, and Antigravity keeps its web search.
- An answer that you have read aloud goes to Google or to Microsoft. Nothing of an incognito conversation does.
- The CLIs keep their own copy of each conversation. Deleting one here erases it there too.

## Work on it

```sh
cd server
uv run pytest && uv run mypy && uv run ruff check .
uv run python -m tests.trial                  # a server with fake agents, and a pairing code
uv run python -m tests.client 'suba://pair#…'  # a client in the terminal
uv run python -m tests.real claude            # the rights and the erasing, with a real CLI: uses its quota
```

### The app

It needs Xcode 27 and an iPhone with iOS 27. Copy `ios/Config/Local.example.xcconfig` to `Local.xcconfig` with your team and
a bundle identifier of your own, open `ios/Suba.xcodeproj`, and run it.

```sh
cd ios/SubaKit && swift test   # everything without a screen, on the Mac, some of it against the real server
```

`UITests` goes through the app against a trial server: give it `TEST_RUNNER_SUBA_TRIAL_PORT`, and in
`TEST_RUNNER_SUBA_TRIAL_FOLDER` the `/private/tmp/suba-…` that `tests.trial` shows. `FluidityTests` measures how smooth the list
is: those numbers only mean something on an iPhone.
