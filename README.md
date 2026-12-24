# Suba

One iPhone app for the agents that you already pay for: Claude Code, Codex, Antigravity and opencode, on your own server.

<p>
  <img src="docs/images/conversations.jpg" width="24%" alt="The list of conversations, with an agent at work in one of them">
  <img src="docs/images/answer.jpg" width="24%" alt="An answer with a table">
  <img src="docs/images/blocks.jpg" width="24%" alt="A chart, then two buttons to answer with, sent by an agent">
  <img src="docs/images/tasks.jpg" width="24%" alt="The scheduled tasks, in the dark theme">
</p>

- `server/`: the server, in Python. It keeps the conversations, runs the CLIs and talks to the app.
- `ios/`: the app, in Swift. It speaks French.
- [`docs/api.md`](docs/api.md): the contract between the two.

Both are under the MIT license.

## The app

- **Discussions**: every conversation, with search, pins, archives, and a lock that Face ID opens. A message written without
  a network leaves when it comes back. An incognito conversation leaves nothing on the iPhone.
- **A conversation**: the answer as it is written, and the work behind it. An agent can also show a checklist, a form, a
  chart or a few buttons. If you let it use the iPhone, it reads your calendar and your reminders, and asks you before it adds
  anything to them or gets your position. The ring around the agent shows how full its context is: touch it for the engine,
  the quotas and the rest.
- **The voice**: dictate, on the iPhone itself, send a voice note, or have an answer read aloud.
- **Tâches**: what the agents do at a given time, and how the last run went. The runs each have a conversation, or share one.
- **Fichiers**: what you sent and what the agents made, photos, documents and web pages, in folders if you like.
- **Réglages**: the agents and what each one may do, their skills and MCP servers, the quotas of the subscriptions, the
  secrets, the memory, the paired devices, and the updates of the server.
- **Out of the app**: notifications that you answer in place, Live Activities, widgets, the Action button, and the share sheet.

## Try it

This needs no account and no server of your own: fake agents answer from Docker, and the app runs in the simulator. On a Mac
with Xcode 27, from the root of the repository:

```sh
xcrun simctl boot "iPhone 17" && open -a DeviceHub   # the app that shows the simulators since Xcode 27
xcodebuild -project ios/Suba.xcodeproj -scheme Suba -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath ios/DerivedData build
xcrun simctl install booted ios/DerivedData/Build/Products/Release-iphonesimulator/Suba.app

docker run --rm -it --init --network host -v "$PWD/server:/server:ro" -w /server -e UV_PROJECT_ENVIRONMENT=/tmp/venv \
  ghcr.io/astral-sh/uv:python3.14-trixie-slim uv run --frozen python -m tests.trial
```

`--network host` lets the simulator reach the server: OrbStack does it as it is, Docker Desktop has a setting for it. The server
prints a `suba://pair#…` link, which works once, for five minutes. Give it to the app from another terminal, and accept:

```sh
xcrun simctl openurl booted 'suba://pair#…'
```

Then write `SAY hello` to an agent: it answers `hello`. Everything is erased when the server stops.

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
- The general memory closed to an agent is not copied to it. With a terminal it could still open the file: it is only told not to.
  The same goes for the memory that another agent has of its own.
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

### Build the app

It needs Xcode 27, and an iPhone with iOS 27 or a simulator, which takes no signing. For an iPhone, say who signs the app:

```sh
cp ios/Config/Local.example.xcconfig ios/Config/Local.xcconfig   # then write your team and a bundle identifier of your own
open ios/Suba.xcodeproj                                          # choose your iPhone, and run
```

Git ignores `Local.xcconfig`. The notifications need that same bundle identifier in `push.topic`, on the server.

```sh
cd ios/SubaKit && swift test   # everything without a screen, on the Mac, some of it against the real server
```

`UITests` goes through the app against a trial server: give it `TEST_RUNNER_SUBA_TRIAL_PORT`, and in
`TEST_RUNNER_SUBA_TRIAL_FOLDER` the `/private/tmp/suba-…` that `tests.trial` shows. `FluidityTests` measures how smooth the list
is: those numbers only mean something on an iPhone.
