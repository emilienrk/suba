# Suba

**One app, on iPhone and on Mac, for the agents that you already pay for: Claude Code, Codex, Antigravity and opencode, on your own
server.**

Suba is a small server and an app. The server runs the official CLIs on your machine, with the accounts that you already have, and
keeps your conversations. The app talks to that server only. No API key is needed.

<p>
  <img src="docs/images/conversations.jpg" width="24%" alt="The list of conversations, with an agent at work in one of them">
  <img src="docs/images/answer.jpg" width="24%" alt="An answer with a table">
  <img src="docs/images/blocks.jpg" width="24%" alt="A chart, then two buttons to answer with, sent by an agent">
  <img src="docs/images/tasks.jpg" width="24%" alt="The scheduled tasks, in the dark theme">
</p>

| | |
|---|---|
| **One app, four CLIs** | Change the model or the CLI in the middle of a conversation: the next one gets what was said. |
| **Agents of your own** | Each one has its instructions, folder, rights, secrets, skills and MCP servers. |
| **More than text** | Files, photos, voice notes, checklists, forms, charts and web pages. |
| **Go back, or branch off** | Return to any message, or continue from it in a new conversation. |
| **An agent that runs the app** | It tidies your conversations and makes other agents for you. What matters waits for your approval. |
| **Sub-agents** | A big job is shared between several, maybe on another CLI. You can open each one and write to it. |
| **Scheduled tasks** | "Every Monday at 9, list my meetings." Ask for it in a conversation. |
| **Memory that you control** | Shared by the agents, or private to one. You see each change, and can undo it. |
| **On your Mac** | The same conversations, tasks, files and settings, in an app made for the keyboard and the mouse. |
| **Out of the app** | On the iPhone: notifications that you answer in place, Live Activities, widgets, the Action button, the share sheet. |

## Requirements

- **For the server**: a Linux machine that stays on, with systemd, git and curl, and a normal user account, not root.
- An https address that leads to it, for example with [a proxy or a tunnel](docs/guide.md#proxy-and-cloudflare-access).
- A subscription to at least one agent: [Claude Code](https://code.claude.com/docs), [Codex](https://github.com/openai/codex),
  [Antigravity](https://antigravity.google) or [opencode](https://opencode.ai) version 2.
- **For the app**: an iPhone with iOS 27, or a Mac with macOS 27, and Xcode 27 to build it. It is not on the App Store.

The app is in French only.

## Install the server

```sh
curl -fsSL https://raw.githubusercontent.com/emilienrk/suba/main/install.sh | bash
```

The installer puts Python and the server in `~/.suba`. Skip optional settings with Enter, or select Cloudflare Access,
notifications or voices. Give the https address, choose the agents and let Suba start now and at every boot.
Use ↑ ↓ and Enter for one item, or mark several with Space or their numbers and press Enter. Press **q** to skip a menu.
For [voice](docs/guide.md#voice), put `SUBA_EXTRAS="tts stt"` before `bash`.

Two things are left:

1. Send the https address to port 8766 of the machine. The proxy must not hold back the stream of events: with Caddy, that is
   `flush_interval -1`. The guide has [the whole block](docs/guide.md#proxy-and-cloudflare-access).
2. `suba doctor` checks everything, the public address included.

### Add an agent later

On the server, run `suba install codex` to add Codex, or `suba install` to choose from a menu.
Check `suba agents`, then sign in from **Réglages › Quotas › Reconnecter** in the app.
Your settings and conversations stay in place.

Once the address is set, `suba setup` opens a menu to change just the settings you choose.
See [all server commands](docs/guide.md#the-server), including `suba update`, `suba status` and `suba logs -f`.

## Install the app

```sh
git clone https://github.com/emilienrk/suba && cd suba
cp apple/Config/Local.example.xcconfig apple/Config/Local.xcconfig   # then write your team and a bundle identifier of your own
open apple/Suba.xcodeproj                                            # the scheme Suba for your iPhone, SubaMac for your Mac, and run
```

## Connect them

1. `suba pair`, on the server, shows a QR code. It works once, for five minutes.
2. Scan it with the iPhone. On a Mac, paste the `suba://` link that is under it.
3. If no agent is signed in, the app says so: touch **Connecter**, then **Reconnecter** under your subscription.

Notifications need [a key from Apple](docs/guide.md#notifications). The rest works without it.

## Try it without an account or a server

Fake agents answer, and the app runs in the simulator. You need a Mac with Xcode 27 and [uv](https://docs.astral.sh/uv/). From the
root of the repository:

```sh
xcrun simctl boot "iPhone 17" && open -a DeviceHub   # the app that shows the simulators since Xcode 27
xcodebuild -project apple/Suba.xcodeproj -scheme Suba -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath apple/DerivedData build
xcrun simctl install booted apple/DerivedData/Build/Products/Release-iphonesimulator/Suba.app
cd server && uv run python -m tests.trial
```

The server prints a `suba://pair#…` link. Give it to the app from another terminal, and accept:

```sh
xcrun simctl openurl booted 'suba://pair#…'
```

Then write `SAY hello` to an agent: it answers `hello`. Everything is erased when the server stops. There is also
[a way with Docker](docs/guide.md#the-trial-server), without uv.

## Going further

The [guide](docs/guide.md) explains the app screen by screen, the memory, the tasks, the voice, backups and updates.
[`config.example.yaml`](server/config.example.yaml) lists every setting, and [`docs/api.md`](docs/api.md) is the contract between the
app and the server.

## Security

**An agent that has its terminal runs without confirmation, with all the rights of your user account. Whoever holds a paired iPhone,
or opens your session on a paired Mac, can use it.** Use a dedicated account if you can. A new device can only be added from the server, and you can remove one at any time.
Read [what the rights do not stop](docs/guide.md#security-and-the-limits-of-the-rights).

## Development

`server/` is in Python, `apple/` in Swift.

```sh
cd server && uv run pytest && uv run mypy && uv run ruff check .
cd apple/SubaKit && swift test   # from the root again: everything without a screen, on the Mac
```

The guide has [the other tests](docs/guide.md#build-and-test).

MIT license, for [the server](server/LICENSE) and for [the app](apple/LICENSE).
