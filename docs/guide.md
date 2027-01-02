# Guide

- [The server](#the-server)
- [Proxy and Cloudflare Access](#proxy-and-cloudflare-access)
- [The app, screen by screen](#the-app-screen-by-screen)
- [Agents](#agents)
- [Memory](#memory)
- [Scheduled tasks](#scheduled-tasks)
- [Notifications](#notifications)
- [Voice](#voice)
- [MCP servers, skills and webhooks](#mcp-servers-skills-and-webhooks)
- [Backup](#backup)
- [Updates](#updates)
- [Security and the limits of the rights](#security-and-the-limits-of-the-rights)
- [When something is wrong](#when-something-is-wrong)
- [Uninstall](#uninstall)
- [The trial server](#the-trial-server)
- [Build and test](#build-and-test)

The app is in French. Its own words are in **bold** here.

## The server

Everything is in `~/.suba`, or in `SUBA_HOME` if you set it for the installer and for the `suba` command. The installer refuses to
run as root. It installs [uv](https://docs.astral.sh/uv/) if it is missing, and puts the `suba` command in `~/.local/bin`.

| | |
|---|---|
| `suba setup` | Guides the first install. Once the address is set, choose just the sections to change. |
| `suba agents` | Lists the agents, whether they are signed in, and how to fix missing installations. |
| `suba install` | Opens the agent menu. Give names to skip the menu, e.g. `suba install codex claude`. |
| `suba status` | Checks whether the local server responds. |
| `suba logs` | Shows the last 50 service log entries. Add `-f` to follow new entries. |
| `suba update` | Asks the running server to [update the agents and itself](#updates). |
| `suba --version` | Shows the installed version of the command. |
| `suba service` | Runs the server with systemd, now and at every boot. Run it again to restart. |
| `suba pair` | Shows the QR code that pairs an iPhone, and the link that pairs a Mac. |
| `suba doctor` | Checks the installation. |
| `suba run` | Runs the server in the foreground. |
| `suba uninstall` | Removes suba, and your data if you want. |

Move with ↑ ↓ and press Enter to choose one item. For several, mark each with Space or its number, then press Enter.
Use **q** to skip. In a plain terminal, type numbers separated by spaces or commas, or press Enter to skip.

`suba install` accepts `claude`, `agy` (Antigravity), `opencode` and `codex`. It skips working installations, even when
signed out. In that case, open **Réglages › Quotas** in the app and use **Reconnecter**. If you have disabled an agent
or set a custom path, check its entry in `config.yaml` before installing it.

For the other settings, write only what you change in `~/.suba/config.yaml`, then restart with `suba service`.
[`config.example.yaml`](../server/config.example.yaml) lists every setting with its default value. An unknown setting is an error.
Secrets go in **Réglages › Secrets**, or by hand in `~/.suba/.env`, and need no restart.

### The providers of opencode

opencode also works with the API keys of some 340 providers. Open **Réglages › Quotas › Fournisseurs**, under opencode, to add, replace
or remove one, and to sign out of an account. Suba hands the key to opencode, which keeps it in its own database, and has no copy of it.
So it is for every agent that uses opencode, [neutral ones](#neutral-agents) included.

- **Each answer is billed** by the provider, apart from any subscription. Its limits are not in **Quotas**.
- **With a key and an account** for the same provider, the last one that you added serves, and the other one waits. Remove the one that
  serves, and the other takes its place.
- **Nothing checks a key when you add it.** If the provider refuses it, the first answer says so.
- **Each model shows where it comes from, and how it is paid**: **Clé API**, **Abonnement**, **Compte** or **Gratuit**. It is what opencode
  says of the prices and of what is connected. Without a word, it does not say. An older opencode only gives the providers.
- **Réglé sur le serveur** is a provider that the configuration of opencode itself sets. Change it there.
- A key in the **Secrets** still works, for the agents that have it, when opencode has none of its own for this provider.

**Ajouter une adresse** is for any other service that is compatible with the API of OpenAI, such as Ollama or LM Studio on one of your
machines: a name, an address that often ends with `/v1`, and a key if it asks for one. It needs opencode 2.3 or later.

- **The models** are those that the address lists when you save. Suba does not ask again: empty the field to read them again, or write
  them yourself, one per line, when it gives no list.
- **`http://`** sends your key and your conversations in clear. The app warns you when the address is not on your network.
- **Your `opencode.json` is not touched.** Suba gives the name, the address and the models to each opencode that it starts, so they are
  not in the one that you start yourself.
- Changing the name keeps what your agents chose. A provider with a key cannot change its address: remove it and add it again. Removing the provider erases its key too, and the agents that use its
  models cannot answer any more.

## Proxy and Cloudflare Access

The app keeps one stream of events open, which nothing may hold back. With Caddy:

```
suba.example.com {
    reverse_proxy 127.0.0.1:8766 {
        flush_interval -1
    }
}
```

Do not add `encode` to that site: it delays the stream. The server sends compressed answers itself. When the proxy is on another
machine, set `api.host` to the address that it uses.

With Cloudflare Access, protect the address with a rule whose action is **Service Auth**, for a service token. The app cannot pass a
login page. `suba setup` asks for the two values of the token, keeps them in `.env`, and writes this. The QR code gives them to the
app, which sends them with every request:

```yaml
api:
  url: https://suba.example.com
  headers:
    CF-Access-Client-Id: ${SUBA_ACCESS_ID}
    CF-Access-Client-Secret: ${SUBA_ACCESS_SECRET}
```

`suba doctor` takes the same way as the app: the public address, a pairing, then the stream.

## The app, screen by screen

### Discussions

Every conversation, with search, pins and archives. The ones that come from a task or a webhook are under **Automatiques**.

- A message written without a network leaves when it comes back.
- A locked conversation opens with Face ID, or with the code of the iPhone. Search and notifications never show its content.
- An incognito conversation leaves nothing on the iPhone. Its agent reads files and the web, changes nothing, and has neither memory,
  secrets nor MCP servers. The server erases it when you leave, or after 15 minutes without the app. **Garder cette discussion** makes
  it one like the others.
- A conversation without a message for 30 days is archived, unless it is pinned. **Réglages › Rangement** changes that delay.

### A conversation

The answer shows as it is written, with the work behind it. A message that you send meanwhile joins the work.

- **What an agent can show**: a checklist, a form, a chart, an album, a few buttons, or a field for a secret, whose value it never
  sees in the conversation.
- **What it can ask**: when it needs a decision, you get a question. Without an answer after ten minutes, it must not go on with
  what it was asking about.
- **The iPhone**: if you let an agent use it, it reads your calendar and your reminders. It asks you before it adds or changes
  anything there, or gets your position. In Apple's Reminders, it can add one, even one that repeats, change it, check it and delete it.
  A reminder that repeats or has no time goes there, unless you say otherwise. One with a time is a [task](#scheduled-tasks) of Suba.
- **The ring around the agent** shows how full its context is. Touch it for the CLI, the model, the effort, the quotas, and to hand
  the conversation over to another agent.
- **The model** is also above the field. Another CLI gets the exchanges that it missed. When they are too long, it gets the latest
  ones and a file with the whole conversation.
- **What you write while the agent works** waits for the end of its answer, then leaves, all at once if there are several messages.
  **Envoyer maintenant**, under a message, gives it to the agent now, with those above it. Press the message for a while to change it
  or to delete it. When the agent waits for your answer, and in a sub-agent, a message always leaves at once. **Arrêter** starts none of
  them: the agent gets them with your next message.
- **When a quota runs out**, continue with another CLI, or wait: if the CLI says when the quota returns, and that is within a day,
  the message runs again by itself.
- **`/` at the beginning of the field** lists the commands: `/new`, `/stop`, `/btw` for a question aside, the skills, and those of
  the CLI, such as `/compact`.

### Sub-agents

Ask an agent for sub-agents, and give it a big job: "review this project with two sub-agents, one for security, one for the tests". Turn
**Lancer des sous-agents** on first, on its page.

- Each one is the same agent, in a conversation of its own, with the CLI and the model of the first. "One of them with Codex" gives it
  another CLI. It only knows the mission that it was given.
- While they work, there is a bar for each above the field, with what it does. Touch it to read the conversation and to write there: your
  message joins the work. The arrow at the top leads back.
- The first agent goes on once they have all finished, with their results. Under the answer that started them, **2 agents** still leads
  to them.
- You can write to one after its mission: it knows all that it did. The first agent hears of it with your next message.
- The CLIs have sub-agents of their own, which the app cannot show. They are closed while **Lancer des sous-agents** is on, except to the
  commands that are made of them, such as `/swarm`. While it is off, those are what an agent starts when you ask for sub-agents.
- They work in the same folder, four at most at once. Stopping the first agent stops them all, and deleting it deletes them.

### Go back, or continue elsewhere

Press one of your messages for a while, or touch **…** under an answer, whose text a long press selects:

- **Revenir à ce message** erases what follows, on the server and on all your devices, files included. From one of your questions, the
  question goes too, and its text comes back in the field. Nothing brings the rest back. What the agent did, such as a changed file,
  stays done.
- **Continuer dans une nouvelle discussion** copies the whole conversation up to that message, its files and its cards included. The
  first one does not change, and each one then has its own life. From one of your questions, the copy ends at the answer before it,
  and your question waits in the field.

What the agent then remembers depends on its CLI. Claude Code goes on from a copy of its own session, which ends at that message, in both
cases. Codex and opencode can only copy a whole session: they do it for a new discussion from the last answer, as long as the first one
has not gone on before you write in the new one. Otherwise, and always with Antigravity, the agent starts a new session and gets the
exchanges in words. Neither action is there in an incognito conversation.

### Tâches

What the agents do at a given time or on demand, and how the last run went. See [Scheduled tasks](#scheduled-tasks).

### Fichiers

What you sent and what the agents made: photos, documents and web pages, in folders if you like. Deleted, a file
leaves your server and all your devices, and its message stays. A web page opens in the app. It reaches neither the iPhone nor
your server. It can suggest an answer, which only you can send.

### Réglages

| | |
|---|---|
| **Agents** | [Each agent](#agents), and what it may do. The first one answers when you choose none. |
| **Application** | Theme, vibrations, the last message in the list, language of the dictation, speed of the reading, photos in full size. |
| **Modèles** | For each CLI, the models to pin or to hide, and the usual effort. |
| **Notifications**, **Autorisations** | What this iPhone rings for, and what iOS lets the app do. |
| **Quotas** | What is left of each subscription, and the button that signs a CLI in. **Fournisseurs**, under opencode, has [its keys and its accounts](#the-providers-of-opencode). **Historique** shows the tokens that your agents consumed each day. `≈` means at least this: a CLI does not tell everything, such as what its own agents consume. |
| **Secrets** | Their names, and the agents that have each one: a variable, a text of several lines, or a file. |
| **Outils** | The skills and the MCP servers, and who uses them. First of them, [Suba itself](#an-agent-that-runs-suba). |
| **Mémoire** | [Each fact](#memory), and the history of the changes. |
| **Rangement** | Archives, room used on the server, and the export. |
| **Appareils** | The paired devices. You can remove one at once. |
| **Serveur** | The address, the update, the checks of `suba doctor`, and the end of the pairing. |

The models of opencode are in groups, by provider and by how each one is paid: the free ones come last. Beyond 30, the menu only has the pinned
ones and the one in use, and **Tous les modèles…** opens the others, with a search.

Pinned models come first wherever you choose one. Hidden ones are only in **Modèles**, except the one in use. A new model shows until
you hide it. An effort is that of the conversation, else of its agent, of the model (touch its name), of the CLI. The server keeps these choices
for all your devices.

### On a Mac

The same pages, in a window: the conversations on the left, with **À venir**, **Récurrent** and **Fichiers** above them. The settings have
their own, with ⌘,. Return sends, Shift and Return goes to the next line. In an empty field, ↑ brings back what you sent. A right click opens the menus of a long press. Paste or drop files and pictures
on a conversation. The app stays connected while its window is closed.

- It has no notifications: those of the iPhone go on. While a conversation is on the screen of one device, nothing rings about it on the other.
  On a Mac, that is while its window shows, even next to the app that you are using. There, it only counts as read once you come back to it.
  If you have not, the iPhone rings when you hide the window, lock the Mac, or touch neither the keyboard nor the mouse for 2 minutes.
- What you read, answer, archive or delete on the Mac leaves the iPhone too: the number on the icon at once, the notifications when iOS
  lets the app work for a moment. It does not once you have closed the app from the app switcher: they go when you open it.
- The reminders, the calendar and the position are those of the iPhone, and only it answers for them.
- A locked conversation opens with Touch ID, or with your password. It locks again when you leave it, and with the Mac.

### Out of the app

On the iPhone only:


- Notifications that you answer in place, and Live Activities that follow an answer on the lock screen, with what the agent says between two actions.
- A widget, **Ce qui t’attend**: the questions of your agents, which you answer from there, those that work, and what is new. It is also on
  the lock screen. An agent waits ten minutes for an answer, and its question stays there until you give one or write in the conversation.
- Widgets, controls and Siri shortcuts to start a conversation, dictate or send a photo. The Action button can run them.
- The **Quotas** widget, on the home screen and on the lock screen: what is left of a subscription, and when it starts again. The limit
  with the least left comes first. It shows the subscription of your default agent, or the one that you choose with a long press. It asks
  the server every hour or so, and gives the date of what it shows when that is more than three hours old, or when the server is silent.
- The share sheet, to send something from another app.
- Actions for the app Raccourcis, which do not open the app:

| | |
|---|---|
| **Demander à un agent** | Sends a request, with a text or files to read if you want, in a new conversation or in one that you choose. |
| **Lancer une tâche** | Runs one of your [tasks](#scheduled-tasks) now. |
| **Dernière réponse** | Of a task, an agent or a conversation. It stays unread. |

Each one gives the text of the answer, without its Markdown, to the next action. For example, in an automation: when CarPlay connects, **Lancer une
tâche** "My mails", then **Énoncer le texte**. Keep the work in the task: an agent can change it, and the shortcut stays as it is.

- **With Attendre la réponse**, which is on at first, the next action has what it needs. What the shortcut gets counts as read, and the iPhone does not
  ring for it. Turn it off to only give something to an agent.
- **When there is no answer**, the shortcut stops and says why: the agent asks you something, it failed, or iOS did not leave it enough time. The agent
  goes on then, even if you stop the shortcut, and a notification tells you the rest.
- **They work with the iPhone locked**, so that an automation can read an answer to you. They never show it themselves, but whoever says the name of
  your shortcut to Siri hears what it reads. **Autoriser l’exécution en mode verrouillé**, in the details of the shortcut, turns that off.
- A locked conversation cannot be chosen. One that you lock later gives nothing once your iPhone has heard of it, but Raccourcis keeps its title
  in your shortcut.

## Agents

An agent has a name, instructions, a CLI, a model, an effort, a folder of the server where it works, and a voice. Its rights:

| | |
|---|---|
| **Terminal et fichiers** | Commands and files, with all the rights of your user account. |
| **Web** | Search and pages. |
| **Lire ma mémoire**, **Modifier ma mémoire**, **Sa propre mémoire** | See [Memory](#memory). |
| **Mon iPhone** | Reminders, calendar, position. |
| **Agir sans me demander** | It no longer asks before something that cannot be undone. |
| **Lancer des sous-agents** | See [Sub-agents](#sub-agents). They have the same rights as the agent. |

The agent that the server creates has its terminal. One that you create in the app does not, until you turn it on. Then come the
secrets, the skills and the MCP servers that it has. An agent without its terminal has no skill.

### Neutral agents

Turn **Agent neutre** on when you create an agent, for conversations where the CLI only knows your prompt. An agent is neutral or not
for good. What you write under **Premier message** opens each conversation with this agent, whatever its length. It leaves as soon as
you choose the agent, and the conversation only shows the answer.

- **It is given nothing of Suba**: no rules, no memory, no skills, no secrets, no MCP servers, and not even the date. If it needs
  something, say it in the prompt.
- **It keeps the tools of its CLI**, with **Terminal et fichiers** and **Web**, which are on at first. But with opencode, it cannot ask
  you a question: **Outils de Suba** does that.
- **Outils de Suba** lets it show cards, ask you a question and send you a file. It is off at first.
- **Suba only adds words of its own to hand over work that was cut, or that goes on elsewhere**: after a stop, an error or a change of
  CLI, when your message joins an answer, or when you branch from a conversation at work. They say what was said and done, so that nothing
  is done twice. What you attach, share or dictate also comes with a line that says what it is.
- **A command of the CLI**, such as `/goal`, goes as a text to a session that does not have your prompt yet, after it.
- **With Antigravity**, a message that begins with `/` comes after the date, or the CLI could take it for one of its commands.
- **What its CLI adds** stays: its own system prompt, and what you wrote for that CLI yourself, such as an `AGENTS.md` for all your
  projects. With opencode, both are taken out.
- A new prompt counts for the next conversations. Those that began keep theirs, even with another CLI, or after
  **Revenir à ce message**.

Neutral agents are apart in the lists, after the others. Another agent cannot write to them, and a webhook that names one goes to the
default agent. They have no incognito conversation. One agent at least is not neutral: it answers when you choose none.

- **In a scheduled task**, each run gets the prompt, then the words of the task, and not even what a task is. With **Qui se suivent**,
  what was said lately comes in between. Nobody tells the agent how to say nothing: its answer always comes. To give it a task, use
  **Changer d’agent** in the menu of the task, or ask for it where you ask for the task. A task that goes from a neutral agent to
  another one, or the other way, gets a new conversation.
- **Once a task is done**, it hears of it only with **Fait, et préviens l’agent**, in the words of Suba.

### An agent that runs Suba

**Réglages › Outils › Suba** lets an agent use the app in your place: "archive the conversations about the move", "make me an agent for
cooking". It is off for every agent until you turn it on there, or on the page of the agent. No agent can give it, to itself or to
another.

| | |
|---|---|
| **By itself** | List, rename, pin, archive and hand over your conversations. Put the files in folders. Read the settings of the agents, the names of the secrets and of the tools, the quotas, the voices, and how the server is doing. |
| **If you agree, each time** | Create, change or delete an agent. Delete conversations. Write in another one, open one with another agent, stop or resume its work. Change a fact of the memory, or undo a change. Add or remove an MCP server. Delete a secret. Change the settings of the server, or update it. |
| **Never** | See or touch a locked or incognito conversation, or lock one. Read a secret. Add or remove a device. Sign a CLI in. Export your data. |

When it needs you, a card says exactly what will be done, and the server does that or nothing: if something changed meanwhile, it does
not. The words are the server's, and what the agent adds is quoted as such. Only the button counts, never a message. After ten minutes,
it is no. **Agir sans me demander** does not change this, nor does a task or a webhook.

An agent that does not read the general memory only sees its own conversations and their files there too.

## Memory

There are two kinds. Each line is one fact.

| | | |
|---|---|---|
| **General**, shared | `~/.suba/workspace/USER.md` | Who you are, 2,000 characters |
| | `~/.suba/workspace/MEMORY.md` | Everything else, 4,000 characters |
| **An agent's own** | `OWN_MEMORY.md`, in its folder of `~/.suba/agents` | What helps in its subject, 8,000 characters |

For each agent, choose if it reads the general memory, and if it writes in it. When it does not write there, it can have a memory of
its own. So what an agent learns goes to one place at most. With neither, it keeps nothing.

- **After each conversation**: once it has been quiet for 45 minutes, the agent's CLI reads what you wrote or said in it, voice notes
  included, and notes the lasting facts. Most of the time there are none in the general memory. Each fact must quote your exact words.
  Locked and incognito conversations, sub-agents, tasks and webhooks are left out.
- **At night**, after 3:00, it merges the facts that say the same thing, shortens them, and removes what is over. It never adds any.
- **At any time**, tell an agent that has its terminal to remember or forget something. You can also change a fact yourself in
  **Réglages › Mémoire**.

**Historique**, on that page, shows each change with your words, and undoes them one by one. These readings use a little of your quota,
with a light model first. `memory_review: false` turns off both the notes and the nightly tidying.

An agent that reads the general memory can also search your past conversations, whoever they were with. One that only has its own
memory searches its own. Locked ones stay out of reach of that search.

## Scheduled tasks

Ask in your own words, in a conversation: "every Monday at 9, list my meetings". The task then shows in **Tâches**, where you can run
it, pause it, change its schedule or its agent, and delete it. **Récurrent** has what repeats, and **À venir** what happens once.

For a task without a schedule, ask for one **À la demande**, or choose it in **Changer l’horaire**. Run it from
**Récurrent** with ▶︎. To run it when your car connects, for instance, make an automation yourself in **Raccourcis** on
your iPhone and choose **Lancer une tâche**. Ask the agent to change what it does in Suba and the shortcut stays the same.

A reminder is a task that only tells you something: "tomorrow at 6 pm, remind me to call Paul". It comes at its time, word for word,
without waking an agent, as a card in the conversation where you asked for it. Answer there, and the agent knows what it is about.

What happens once stays under **À traiter** after its time, until you touch **Fait**. The tab shows how many are waiting. What it said
stays in its conversation, which also keeps a line that it is done: its agent knows it at your next message. **Fait, et préviens
l’agent**, in the menu of a long press, wakes it at once, to bring its files or its notes up to date. What is done goes to
**Historique** for 30 days, where **Annuler** takes it back, and the agent hears of that too. A reminder is then read too,
and not what an agent said. A task that had nothing to say goes by itself. To put one off, use **Changer l’horaire**, or ask.

What happens once answers in the conversation where you asked for it. With **Sa propre discussion**, in the menu of a long press, it
gets a new one, with its agent and its name. That is always so for a task that you give to another agent. To change several at once,
ask an agent: "give each of my Stage tasks its own conversation".

What repeats has three ways to keep its conversations:

| **Discussions** | |
|---|---|
| **Une par exécution** | Each run has its own conversation. This is the default. |
| **Toutes ensemble** | One conversation, but each run knows nothing of the ones before. This is the default of a reminder. |
| **Qui se suivent** | One conversation, and each run gets what was said there lately, your replies included. |

- A task missed while the server was off runs once when it is back. A run cut by a restart does not start again by itself.
- When no judgment is needed, ask for a script. It runs without an agent and uses no quota. You get what it prints, nothing when it
  prints nothing, and its error when it fails. It has 10 minutes at most. Only an agent with its terminal can make one.
- The answer of a recurring task arrives without ringing. Reminders, scripts, tasks that run once and failures ring. **Sonner** and
  **Ne plus sonner** change it.
- `fallback` in `config.yaml` names the CLI and the model that take over when the chosen one has no quota left or does not answer.
  It is only for tasks and webhooks. It stays aside when it cannot be kept from something that the agent has no right to, such as
  Antigravity from searching the web: the failure then says so.

## Notifications

Create a key for Apple's notifications in your developer account, and copy it to the server. `suba setup` asks for the file and the rest,
and writes this:

```yaml
push: {key: ~/.suba/apns.p8, key_id: ABC1234567, team_id: DEF1234567, topic: your.app.bundle.id}
```

`topic` is the bundle identifier that you [chose for the app](#build-and-test). The server sends the notifications straight to Apple.
**Masquer le contenu**, in **Réglages › Notifications**, keeps their words on your server, and those of the widget. A locked conversation
always does.

## Voice

- **Dictate**: touch the microphone. The iPhone writes the words itself.
- **Send a voice note**: hold the microphone. The iPhone writes it down when it knows the language. Otherwise the server does, with
  the `stt` extra.
- **Have an answer read aloud**: the server needs the `tts` extra, which uses Microsoft's voices, or a key for Google's.

To add the extras, run the installer again, then `suba service`:

```sh
curl -fsSL https://raw.githubusercontent.com/emilienrk/suba/main/install.sh | SUBA_EXTRAS="tts stt" bash
```

### Google's voices

Google's Chirp 3 HD voices need a key, and no extra:

1. In a project of [Google Cloud](https://console.cloud.google.com) that has billing, enable the Cloud Text-to-Speech API.
2. In *APIs & Services › Credentials*, create an API key. Restrict it to the Cloud Text-to-Speech API, and to the public address of
   your server if that never changes. Or in one line:
   `gcloud services api-keys create --display-name=suba --api-target=service=texttospeech.googleapis.com --allowed-ips=203.0.113.7`
3. Give it to `suba setup`, which writes `GOOGLE_TTS_API_KEY=…` in `~/.suba/.env`: no need to restart. `suba doctor` tries it.

Google gives a million characters a month, then bills. suba counts those that it sends and stops at 900,000: the `tts` extra then
takes over, as it does whenever Google fails. The million is for the whole billing account, and suba only knows its own part:
`google_voice.monthly_characters` lowers the limit. `google_voice.voice` and `google_voice.speed` choose the voice and its speed.

To hear a few voices first, from `server/`: `uv run python -m tests.voices`.

## MCP servers, skills and webhooks

Declare an MCP server once, and every CLI gets it. The app then chooses which agents have it:

```yaml
mcp_servers:
  mail:
    url: https://mail.example/mcp
    headers: {Authorization: "Bearer ${MAIL_TOKEN}"}   # MAIL_TOKEN is a secret of the kind variable
```

Or ask [an agent that runs Suba](#an-agent-that-runs-suba) to add it. You approve its address, or its whole command, and no restart is
needed. These servers go in `~/.suba/mcp.json`: `config.yaml` stays yours, and wins when both have the same name. An agent can only
remove those that were added this way.

Skills are folders of `~/.suba/workspace/skills`, each with its `SKILL.md`. An agent makes one when you ask for it.

Other programs can wake an agent, and you get its answer. Set a `WEBHOOK_SECRET` of at least 16 characters in `.env`, then:

```sh
curl -H "X-Webhook-Secret: $WEBHOOK_SECRET" -d '{"status": "down"}' http://127.0.0.1:8766/v1/webhook/monitoring
```

`webhooks` in `config.yaml` says what to do with each name, and which agent does it.

## Backup

- **Réglages › Rangement › Tout exporter** gives an archive with the conversations, the files, the memory, the skills, the
  instructions of the agents, `config.yaml` and `mcp.json`. The secrets are not in it.
- `sqlite3 ~/.suba/data.db ".backup copy.db"` copies the conversations, the tasks and the settings of the agents while the server
  runs. The files, the memory and the secrets are next to it, in `~/.suba`.

## Updates

The CLIs update every night at 4:00, and each new version is tried with a real message. `updates` in `config.yaml` changes the time, or
turns this off.

Run `suba update` on the server or choose **Réglages › Serveur › Mettre à jour** in the app.
Both update the CLIs, then the server. Ctrl+C stops watching in the terminal and the update continues.
Under systemd the server waits for agents to finish before restarting if needed. If you use `suba run`, restart it yourself.
The new version first starts on a copy of the database, in `~/.suba/.trial`, which is then erased. It does no work there, and runs no
CLI. If it does not start, the former version is put back, and the result says why. This takes free room: twice the size of the
database when the new version changes it.

Before a version that changes the database, the server copies it to `~/.suba/data.db.before-update`: an older version can only open
that one. To go back, stop the server, put it in place of `data.db`, and delete `data.db-wal` and `data.db-shm`. The copy goes after
7 days, for it holds what you delete. The app does not update itself: pull the repository, and build it again.

## Security and the limits of the rights

- **Nothing that an agent with its terminal does is blocked or confirmed.** It is told to ask you before something destructive, paid or
  visible from outside, but it decides. It runs as your user account. [The approvals of Suba](#an-agent-that-runs-suba) hold what goes
  through its tools: with a terminal, a hostile agent could go around them, straight to the files of `~/.suba`.
- **Devices.** The key of a device stays on it. Only the server can make a pairing code: nobody can add a device from a stolen iPhone.
- **Secrets** from the app are encrypted in `~/.suba/vault.enc`, and nobody reads them back. Its key is next to it, in `vault.key`: this
  protects a copy of the vault alone, not one of the whole folder. Without the key, the vault is lost: back up both. Those that you
  wrote in `.env` stay there in clear, until you replace them from the app.
- **A key never replaces a subscription.** A secret with one of these names is kept from the CLI that would work with it, and from the
  scripts that it runs: `ANTHROPIC_API_KEY` and `ANTHROPIC_AUTH_TOKEN` for Claude, `CODEX_API_KEY` for Codex, and those that send them
  elsewhere, such as `ANTHROPIC_BASE_URL`. `suba doctor` lists yours. For a script, give the secret another name. The other keys go
  through, and opencode gets them all: it can work with the key of a provider.
- **The keys of opencode** are in clear in its database, in `~/.local/share/opencode`, as opencode itself leaves them. An agent with a
  terminal can read and change them, and Suba cannot mask them. The tools of Suba give no access to them, and without its terminal an
  agent does not open these files. An incognito agent still searches in all the files, and could find a key there.
- **A secret file** is written for the time of a turn, readable by your account only, and the agent's variable holds its path. It is
  deleted at the end of the turn, or when the server starts again after a crash.
- **An agent with a terminal** can read the secrets that you give it, and could open the vault as well. They are masked in what the
  agents write, except files that are binary or over 32 KiB.
- **Without its terminal**, an agent can only read the files that you attach, and the text of the conversation itself. It still
  has its MCP servers: choose those too.
- **Turning the web off** does not stop an agent that has a terminal, and Antigravity keeps its web search.
- **The general memory closed to an agent** is not copied to it. With a terminal it could still open the file: it is only told not to.
  The same goes for the memory that another agent has of its own, and for the skills that you did not give it.
- **An answer that you have read aloud** goes to Google or to Microsoft. Nothing of an incognito conversation does.
- **The CLIs keep their own copy** of each conversation. Suba asks the CLI to delete it and retries every hour if needed.
  Codex can keep the original session while a branch still depends on it. After deletion, Suba compacts the local Codex history
  and state databases to remove text left in unused pages. This can take time on a large history.

## When something is wrong

`suba doctor` on the server, or **Réglages › Serveur › Lancer le diagnostic**, checks the installation. The logs:

```sh
suba logs -f
```

## Uninstall

`suba uninstall` removes the service, the command and the code. It asks whether to keep your data or to delete everything. The agents
and their logins stay.

## The trial server

`tests.trial` is a server with fake agents, to [try the app](../README.md#try-it-without-an-account-or-a-server) or to work on it. With
Docker and without uv, from the root of the repository:

```sh
docker run --rm -it --init --network host -v "$PWD/server:/server:ro" -w /server -e UV_PROJECT_ENVIRONMENT=/tmp/venv \
  ghcr.io/astral-sh/uv:python3.14-trixie-slim uv run --frozen python -m tests.trial
```

`--network host` lets the simulator reach the server: OrbStack does it as it is, Docker Desktop has a setting for it.

The link that it prints works once, for five minutes. Besides `SAY some text`, `HOLD name` makes an agent work until the file
`name.released` exists in the folder of the fake agents, and `TOOL delegate {"action": "start", "title": "…", "text": "HOLD a"}` starts a
sub-agent, when the agent has the right to. Each line is done in turn.

## Build and test

### The server

From `server/`, with [uv](https://docs.astral.sh/uv/):

```sh
uv run pytest && uv run mypy && uv run ruff check .
uv run python -m tests.trial                   # a server with fake agents, and a pairing code
uv run python -m tests.client 'suba://pair#…'  # a client in the terminal
uv run python -m tests.real claude             # the rights and the erasing, with a real CLI: uses its quota
uv run python -m tests.real codex              # also checks resume and fork with the terminal disabled
```

### The app

It needs Xcode 27. The iPhone app runs on an iPhone with iOS 27, or in a simulator, which takes no signing. The Mac app needs macOS 27.
For a device, the Mac included, say who signs the app:

```sh
cp apple/Config/Local.example.xcconfig apple/Config/Local.xcconfig   # then write your team and a bundle identifier of your own
open apple/Suba.xcodeproj                                            # the scheme Suba for your iPhone, SubaMac for your Mac, and run
```

Git ignores `Local.xcconfig`. The notifications need that same bundle identifier in `push.topic`, on the server.

```sh
cd apple/SubaKit && swift test   # everything without a screen, on the Mac, some of it against the real server, with uv
```

`UITests` goes through the app against a trial server that runs on the Mac without Docker. Give it the port in
`TEST_RUNNER_SUBA_TRIAL_PORT`, and in `TEST_RUNNER_SUBA_TRIAL_FOLDER` the `/private/tmp/suba-…` that `tests.trial` shows, without the
last `/suba`. `FluidityTests` measures how smooth the list is: those numbers only mean something on an iPhone.

The Mac app tries itself, in a debug build, without taking the mouse nor the screen: `SUBA_TRIAL` names a scenario of `apple/Mac/Trial`.
Give this build another identifier than your own app's, whose data it would share otherwise:

```sh
xcodebuild build -project apple/Suba.xcodeproj -scheme SubaMac -configuration Debug -derivedDataPath apple/DerivedData \
  SUBA_BUNDLE_ID=com.example.suba.trial SUBA_LINK_SCHEME=suba-trial DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS=
mkdir -p /tmp/suba-mac/Library
SUBA_TRIAL=pairing,write SUBA_TRIAL_LINK='suba://pair#…' SUBA_TRIAL_HOME=/tmp/suba-mac CFFIXED_USER_HOME=/tmp/suba-mac \
  apple/DerivedData/Build/Products/Debug/Suba.app/Contents/MacOS/Suba
```

`SUBA_TRIAL=list` needs no server: it scrolls through 2,000 messages, and says how long each frame took. Those numbers only mean something with
`SWIFT_OPTIMIZATION_LEVEL=-O`.
