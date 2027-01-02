# The API

HTTP and JSON, under `/v1`. Dates are seconds since 1970, sizes are bytes. The ids of conversations, messages and files
are made by the client: letters, digits, `-` and `_`, 64 at most. Sending the same request twice is harmless.

An error is `{"error": {"code": "not_found", "message": "…"}}`. The app shows its own words for each `code`:

| Code | HTTP | Meaning |
|---|---|---|
| `invalid` | 400, 405 | The request is wrong. `message` says where. |
| `clock` | 400 | The device's date is wrong. `now` is the server's, in milliseconds. |
| `unauthorized` | 401 | A new token is needed. |
| `signature`, `expired` | 403 | Pairing: a wrong signature, a code used or too old. |
| `unknown_device` | 403 | This device was removed: pair again. |
| `not_found` | 404 | |
| `conflict` | 409 | Not possible in the present state. |
| `too_large` | 413 | Over 1 MB of JSON, or over the limit of a memory file or of an answer to read aloud. |
| `busy` | 429 | Too many webhooks are waiting. |
| `unavailable` | 501 | An optional part is not installed or configured. |
| `unreachable` | 502 | A relayed service does not answer. |
| `no_space` | 507 | |

## Access

`suba pair` shows `suba://pair#` and a base64url JSON: `{"url", "code", "headers"}`. The app sends these `headers` with
every request.

- `POST /pair` `{"code", "name", "key", "signature"}` → `{"device"}`. `key` is a P-256 public key (`x963Representation`),
  and `signature` is the code's (`rawRepresentation`), both in base64.
- `POST /token` `{"device", "at", "signature"}` → `{"token"}`, for 24 hours. `at` is in milliseconds, always later than
  the last one, and the signature is that of `token\n<device>\n<at>`.

Everything else needs `Authorization: Bearer <token>`, but the parts of files and the webhooks.

- `GET /devices` → `{"devices", "current"}`. `DELETE /devices/{id}` ends its streams at once.
- `PATCH /devices/{id}`: `name`, `push: {"token", "environment": "production" | "development"}`, and `notify`:
  `answers`, `questions`, `failures`, `tasks`, `hide`. A `token` belongs to one device: another that had it loses its `push`.
- `PUT /shown` `{"conversation"}`: what is on the screen of this device, or whose answer a shortcut waits for there. Null for nothing or without
  the user. While its stream is open, nothing rings about that conversation on any device, but what only another iPhone can do. It rings once the
  user has left, if it is still unread or unanswered. When the stream was cut without a null before, the others wait three seconds for it to come back.
  An incognito conversation counts too. It has no `read_through`: an answer that was on a screen never rings.
- `POST /glance` `{"token", "environment"}`: what the widgets of this device show. See [Widgets](#widgets).

## Following

`GET /bootstrap` gives `epoch`, `rev`, `agents`, `conversations`, `tasks`, `devices` and `settings`. Then
`GET /stream?epoch=…&after=<rev>` stays open (`text/event-stream`):

| Event | Data |
|---|---|
| `change` | What a transaction changed, whole, by table: `agents`, `conversations`, `messages`, `tasks`, `devices`, `settings`, and `deleted: [{"kind", "id"}]`. Its `id` is the revision. |
| `live` | An answer being written. No `id`, never sent again. |
| `incognito` | Like `change`, for an incognito conversation. No `id`. |
| `reset` | Start again from `bootstrap`. The stream ends. |

The first `change` holds everything that moved since `after`. A comment (`: ping`) comes at once, then every 20 seconds.

A `live` event is about a `message`:

- `{"step": 3, "add": "The disk"}` continues the text of a step. `{"step": 3, "text": ""}` replaces it.
- `{"step": 2, "action": {…}}`: an action began, or ended. It has the shape of a step.
- `{"steps": […], "step": 3, "text": "…"}`: the whole state, for an app that has just arrived.

What the app has to do:

1. Apply a `change` and keep its `id` in the same transaction. **Apply `deleted` first**: something may have been made
   since with the same id.
2. Keep, for each conversation, an unbroken run of messages up to the last one. Ignore a message older than its beginning.
3. Never store `live` nor `incognito`.
4. After `reset`: delete the conversations that `bootstrap` does not have, and ask again for the last page of a
   conversation when it opens.
5. Show the `text` of a block whose type is unknown.

## Objects

**Conversation**: `id`, `rev`, `agent`, `backend`, `model`, `effort` (null: its agent's), `title`, `origin` (`app`, `task`,
`webhook:<name>`, `agent` for a sub-agent), `task` (the id of the task that it is a run of; null elsewhere), `parent` (the
message that it continues from), `chief` and `launched_by` (of a sub-agent; null elsewhere), `pinned`, `locked`, `archived`,
`created_at`, `active_at`, `read_through` (a position), `preview`, `unread`, `context`.

- `chief` is the conversation that gives this one its missions, and `launched_by` the answer that made it there: see
  [Sub-agents](#sub-agents). It is not to be listed nor counted among the others.

- `context` is `{tokens, limit, estimated}`: how full the session of the present CLI is. `limit` is null when the CLI does
  not say it, and `estimated` is true when the numbers are not exact.
- It is null until the first turn with this CLI ends, and after a `/compact`, until the next turn. Also from a `fresh`
  message until the end of its turn.
- It comes with the `change` that ends each turn. Some CLIs give it later: a second `change` follows, within seconds.

**Message**: `id`, `rev`, `conversation`, `position`, `role` (`user`, `agent`), `kind` (`chat`, `event`, `task`,
`webhook`, `copy`), `status`, `text`, `fresh`, `source`, `created_at`, `files`, `blocks`. Positions only go up: the
running answer moves after the messages that join it, and what still waits moves after the answer.

- `fresh` true: the memory of the agent starts at this message, and it knows nothing of what is above. The app shows a
  separator there. It is on the first message of a run of a task whose `runs` is `together`, from its start, unless it
  is also the first one of the conversation. When that message goes away and others were written under it, the next one
  becomes `fresh`, even one of the user.

- `source`: of a copy made by a branch, the id of the first original, which may be gone. A `chat` message is then a `copy`,
  which cannot be run again nor resumed, and what a block asks of the iPhone there waits for the user, even what is only
  read.

- Of the user: `shared`, `turn` (the answer), `sender`, `held`, `opening`, and a status among `waiting` (for its files), `queued`, `done`, `stopped`.
- `held`: it waits for the end of the answer being written, instead of joining it. What is written after it waits behind it.
- `opening`: the first message of a conversation with a `neutral` agent. Its `text` is always empty: do not show it.
- `sender`: the conversation whose agent wrote this message, null when the user did. With the kind `chat`, it is a mission of the
  `chief`: show it under the name of the agent. With the kind `event`, it is what a sub-agent did, for its chief to read: do not
  show it.
- Of an agent: `backend`, `model`, `started_at`, `ended_at`, `actions`, `failure` (`quota`, `login`, `timeout`, `other`),
  `error` (what the CLI said), `notice` (`new_session`, `fallback`), `retry_at` (when a turn stopped by its quota runs
  again by itself, or null), and a status among `queued`, `running`, `done`,
  `stopped`, `failed`, `interrupted`.

**Step**: `n`, `kind` (`text`, `shell`, `read`, `edit`, `web`, `agent`, `skill`, `tool`), `label`, `detail`, `ok`,
`started_at`, `ended_at`.

**File**: `id`, `kind` (`image`, `video`, `audio`, `voice`, `page`, `document`), `name`, `mime`, `size`, `info`,
`complete`, `created_at`, `folder` (a name, or null). `info` is the app's own, but `transcript`, for a voice note.

**Block**: `id`, `type`, `data`, `state`, `open`, `text`.

| `type` | `data` | Answer |
|---|---|---|
| `checklist` | `title`, `items` | `{"done": [0, 2]}`, at any time |
| `buttons` | `options` | `{"option": 1}` |
| `form` | `title`, `submit`, `fields: [{id, label, type, options, required, value}]` | `{"values": {…}}` |
| `album` | `files` (ids of the message's files), `caption` | |
| `chart` | `title`, `kind`, `unit`, `x`, `series: [{name, values}]` | |
| `secret` | `name`, `why`, `kind` | `{"value": "…"}`, in base64 for the kind `file` |
| `question` | `question`, `options` | `{"option": 1}` or `{"text": "…"}` |
| `phone` | `action`, `title`, `notes`, `list`, `start`, `end`, `place`, `repeat`, `id`, `new_title` | `{"result": {…}}`, `{"refused": true}`, `{"error": "…"}` |
| `reminder` | `title`, `text`, `at` (when it was due), `task` (its id) | |
| `approval` | `action`, `name`, `agent`, `changes: [{field, before, after}]`, `conversations: [{id, title, agent, messages, active_at}]`, `deletes`, `why` | `{"approved": true}`, `{"refused": true}` |

Of a `phone`, `action` is `add_reminder`, `change_reminder`, `complete_reminder`, `delete_reminder`, `list_reminders`,
`add_event`, `list_events` or `location`. `repeat` is `FREQ`, `INTERVAL`, `BYDAY` and `UNTIL` of iCalendar, or `none`. `id` is
that of a reminder, from an earlier `list_reminders`, and `title` is then its present title: check it before doing anything,
since it is what the user reads. Blocks from before these fields do not have them.

A `reminder` is alone in a message of the kind `task`, whose `text` is the same as its own. No agent wrote it: the one of
the conversation hears of it with the user's next message.

An `approval` is something that an agent wants to do to Suba itself. The server writes it from what is true, and does exactly
that, once. Only `why` comes from the agent: show it as its words.

- `action` is `delete_conversations`, `write` (in the conversation `name`), `open` (a new one with the agent `name`),
  `stop`, `resume`, `create_agent`, `change_agent`, `delete_agent`, `change_memory`, `undo_memory` (`name` is the file),
  `add_mcp_server`, `remove_mcp_server`, `delete_secret`, `change_settings` or `update`. For another one, show `text`.
  `deletes`: something is lost for good.
- `field` is a field of the agent, or `model`, `symbol`, `color`, `rights` (a list of their names), `heir`, `to`, `text`,
  `fact`, `agents`, `version`, `archive_after_days`, or `url`, `command`, `env`, `headers` and `backends` of an MCP server.
  `before` is null for something new, and `after` for what goes. `mcp_servers` and `skills` are a list, or `"all"`. Of
  `instructions`, only the lines that differ.
- It is open only while the agent waits, 10 minutes at most. A message of the user, the end of the turn or a restart closes it
  with an empty `state`: that is a no. An answer that comes later gets `conflict`: never keep one to send it later.
- `state` is then `{"refused": true}`, or `{"approved": true}`, followed at once by `"done": true`, or by `"problem"`:
  `changed` (what was shown is not true any more) or `failed`. Nothing was done in either case.

**Task**: `id`, `rev`, `agent` (null: the default one), `conversation`, `name`, `schedule`, `prompt`, `command` or
`text`, `next_run`, `once`, `own`, `over`, `done_at`, `rings`, `builtin`, `runs`, `last: {started_at, backend, result, message}`.

- `schedule` is a cron expression, a date (`once`), or `@ondemand`. Nothing but the user or an agent starts a task
  on demand, and it ignores `paused`. Give it a date or cron to schedule it again. `next_run` is null on demand, while paused, or after a one-off run.
- One of three is not empty. `prompt` wakes an agent. `command` runs a script. `text` is a reminder, sent as it is at its
  time, without any agent.
- `runs` is `apart` (by default, but for a reminder): each run has a conversation of its own, with the task's name as its title, and writing
  there goes on from that run. `conversation` is the latest one, and the runs are the conversations whose `task` is this
  task. They outlive it, and are archived like any other.
- `together` (by default for a reminder): all the runs share `conversation`, and each one starts there with a `fresh` message. Writing there goes on
  from the last run. A run waits for the end of the exchange with the one before.
- `following`: all the runs share `conversation`, and each one is given what was said there lately, from the last `fresh`
  message on.
- With `once`, whatever `runs` says, the answer goes where it was asked for, in `conversation`. With `own`, or when a
  `prompt` is for another agent than the one of that conversation, it goes in a new one with the task's agent, and its
  name as its title: `conversation` is then this one, from the first run on.
- `over`: a task with `once` that ran, and that waits for the user to be done with it. A new `schedule` puts it off. It
  goes by itself when it had nothing to say, and with its conversation.
- `done_at`: when the user was done with it. `over` is then false. It goes 30 days later, and its conversation stays.
  A task with a `text` is then read, unless something before it is not.
- A run with nothing to say leaves no message and no conversation: `last.message` is then null. It may also be the id of
  a message that was deleted since.

**Agent**: `id`, `rev`, `position`, `name`, `description`, `avatar`, `backend`, `models`, `effort`, `folder`, `voice`,
`terminal`, `web`, `memory`, `memory_write`, `own_memory`, `phone`, `autonomous`, `suba`, `delegate`, `secrets`, `mcp_servers`
(null: all), `skills` (null: all), `neutral`, `suba_tools`. The first one is the default: the neutral ones
always come last, whatever `position` was asked for.

- `memory`: it reads the general memory. `memory_write`: what it learns goes there, which needs `memory`. A change of `memory`
  without `memory_write` sets both.
- `own_memory`: what it learns goes in a memory that no other agent has, unless `memory_write` is on. With neither, it keeps
  nothing.
- `suba`: it acts on Suba itself, with the tools `conversations`, `files`, `agents`, `memory` and `server`. False for all at
  first, and `mcp_servers: null` does not give it.
- `delegate`: it gives missions to sub-agents, with the tool of this name. False for all at first.
- `neutral`: it is given nothing of Suba. It is chosen in `POST /agents`, for good: `conflict` for a change. Its `instructions` are the
  first message of each of its conversations, as it is and of any length: `invalid` without them. Of its rights, only `terminal` and
  `web` count, and it has no secret, skill nor MCP server. `suba_tools` gives it `show`, `ask_user`, and `send` with its terminal. One
  agent at least is not neutral: `conflict` for the deletion of the last one. It has no incognito conversation, and is not given one
  that another agent began: a task that goes to it, or leaves it, gets a new one. Each run of its tasks begins with its first message, in an `opening` one. A webhook never goes
  to it.

### Sub-agents

An agent with `delegate` gives missions to itself, each one in a conversation of its own, with another CLI if the user wants it. That
conversation is like any other, and takes the same routes.

- 4 at most are on a mission at once for one chief. They have none of their own, and never take the last place of `parallel`.
- The chief does not wait. Each result reaches its conversation in the transaction that ends the answer, as an `event` whose status
  is `waiting`. When no sub-agent is on a mission any more, they are all `queued`, and start one turn. A message of the user takes
  those that are there with it.
- A mission that fails is a result too. One that is stopped, or cut by a restart, only leaves a note: a `done` event. `resume`,
  `retry`, the return of a quota and the answer to a block go on with the mission, and its result comes then.
- What the user writes there joins the mission. After it, the chief gets a note of the exchange, with its next message.
- `stop` on the chief stops them all, even when its own answer is over. They are deleted, locked, archived and given to another agent
  with it. Changing the `agent` of one alone is `invalid`.
- The end of a mission sends no notification. Its questions do, and so does an answer to the user.

## Conversations and messages

| Route | |
|---|---|
| `POST /conversations/{id}/messages` | `{"id", "text", "shared", "files", "attach"}`. The first one creates the conversation, with `agent`, `backend`, `model` and `effort`. `{"id", "agent", "opening": true}`, without anything else, begins one with a `neutral` agent. Before any other first message, the server adds the opening one itself. With `?hold=1`, the message is `held`, but for a command of the CLI, in a sub-agent, or when the agent waits for the user: it then joins the answer, with those that were held. |
| `GET /conversations/{id}/messages` | The last 40, or those `before` a position, or `around` it. |
| `POST /conversations/{id}/read` | `{"position"}` |
| `POST /conversations/{id}/stop` | Returns once the turn is over, and those of its sub-agents. Also cancels every `retry_at`. |
| `PATCH /conversations` | `{"ids", …}` with `title`, `pinned`, `locked`, `archived`, `agent`, `backend`, `model`, `effort`. From the next turn on. Another `backend` forgets the `model`, and another `agent` all three. |
| `POST /conversations/delete` | `{"ids"}` |
| `GET /search?q=` | `{"found"}`: titles, then messages. `agent`, and `before`, the `n` of the last one found. |
| `GET /messages/{id}/steps` | |
| `POST /messages/{id}/retry` | A failed turn. `{"backend"}` changes the CLI of the conversation. |
| `POST /messages/{id}/resume` | The last turn, stopped or interrupted, if nothing `fresh` came since. Returns the new answer. |
| `POST /messages/{id}/join` | A `held` message joins the answer being written, with those held before it. If that answer has just ended, they open the next turn. Returns the message. Does nothing for one that is not held any more. |
| `DELETE /messages/{id}` | A message that no agent has had yet. Never an `opening` one: `conflict`. |
| `DELETE /messages/{id}?through={last}` | This message and what follows, up to the last one shown, but for the `opening` one that what is left began with. `conflict`: more has come since. |
| `POST /messages/{id}/branch` | `{"conversation"}`: a new conversation with copies of all the messages up to this answer, their blocks as they were at its end. Returns the last 40, which are also those of the `change`: the others come by pages. |
| `GET /messages/{id}/speech` | An MP3 of the whole answer. `too_large`: over 50,000 characters. `not_found` for an incognito one. |
| `PUT /messages/{id}/activity` | `{"token"}` of a Live Activity, on the user's message or on the answer. |
| `POST /blocks/{id}` | See above. Returns the message. |
| `GET /commands?backend=` | `{"commands": [{name, description, skill}]}`, for `agent` if it is given. |

## Files

A message with `files: [{id, name, size, kind, mime, info}]` waits for them. The answer gives `uploads: [{id, part_size,
parts, missing, key}]`. Then, for each part, from 0: `PUT /files/{id}/parts/{n}` with the header `Upload-Key`, and no
token. In any order, and as often as needed, for 7 days. `attach` gives files again that are already on the server.

`GET /files/{id}/parts` says what is missing. `GET /files/{id}` accepts `Range`. `GET` and `PUT /files/{id}/preview` are
for a JPEG or a PNG. `GET /files` lists them all: `q`, `kind`, `folder`, and `before`, a date.

`PATCH /files` `{"ids", "folder"}` puts files in a folder, and null takes them out. The name has 60 characters at most, and
several spaces become one. A folder exists as long as a file is in it: `GET /files` also gives them all, `folders: [{name,
files}]`, where `files` is a count. To rename a folder, put its files in another one. A file that changes comes with its
message, in a `change`. A copy from `attach` begins without a folder. A file and its copies from branches share theirs, and
`GET /files` lists only one of them, as `GET /search` does for messages, with their `source`.

`POST /files/delete` `{"ids"}` erases the content of files, and their previews. Their messages stay, and come in a `change`:
such a file is still in them, with its name and `deleted: true`, but `GET /files` does not list it, and the other routes answer
`not_found`. A copy of it, from `attach` or from a branch, keeps the content until it is deleted too: that of a branch is then
listed in its place. Nothing happens for an id that is unknown or already deleted. `conflict`: a file is still coming.

## Incognito

`POST /incognito` `{"id", "agent"}`, then the routes above with that id. Send its messages with `&incognito=1`: `not_found` when it is over,
instead of beginning a conversation that stays. `POST /incognito/{id}/keep` makes it a
conversation like the others. `DELETE /incognito/{id}` forgets it, as do 15 minutes without a stream of a device
that opened it.

## Agents and server

| Route | |
|---|---|
| `POST /agents`, `GET`, `PATCH`, `DELETE /agents/{id}` | The fields above, and `instructions`. `position` is a place, from 0. |
| `GET /backends` | The CLIs: `installed`, `version`, `problem` (`not_installed`, `outdated`, `login`: signed out, or signed in with an API key), `detail` in words, `models`, `efforts`, `withholds` (the rights that it can be deprived of), `accounts`, `providers`: it also works with the keys of several providers, and has the routes below. Of each model, `id` and `label`, and only when the CLI says it: `name`, `provider`, which is a name too, and `payment`: `free`, `key`, `subscription`, or `account` when nothing says whether it is a subscription. |
| `POST /backends/{name}/login` | `{"account"}` → `{status, link, code, takes_code, problem}`. `GET` to follow it, `DELETE` to give up. |
| `POST /backends/{name}/login/code` | `{"code"}`, when it `takes_code`. |
| `GET /backends/{name}/providers` | `{"connected": [{id, provider, name, kind, label, active}], "available": [{id, name, fields: [{key, title, placeholder}]}], "added": [{id, name, url, models, has_key}]}`. `kind`: `key`, `account`, or `server`, which is set there and has no `id`. Of one provider, the `active` one comes first, then the one that takes its place. Keys never come back. |
| `PUT /backends/{name}/providers/{id}/key` | `{"key", "answers", "replaces"}` → `{"replaced"}`. It serves at once. `answers` has the `fields`, and `replaces` is the `id` of a former key: `replaced` is false when it is still there. `not_found`: an unknown provider. `unavailable`: the CLI did not answer. |
| `POST /backends/{name}/providers`, `PUT`, `DELETE …/providers/{id}` | One of `added`, with an address compatible with the API of OpenAI: `{"name", "url", "models", "key"}` → `{"id"}`, and `{"replaced"}` for `PUT`, where a `key` that is left out stays. `conflict`: another address for one that has a key. Without `models`, they are those that the address lists, or `unreachable`. `too_large`: too many of them. All of it is done, or nothing. |
| `DELETE /backends/{name}/connections/{id}` | Removes a key, or signs out of an account. |
| `GET /mcp-servers` | `{"servers": [{name, backends}]}`, those of `config.yaml` and those that an agent added: the names that an agent's `mcp_servers` accepts, and the CLIs that each one is given to, installed or not. |
| `GET /skills` | `{"skills": [{name, description}]}`: the names that an agent's `skills` accepts. |
| `GET /secrets`, `PUT`, `DELETE /secrets/{name}` | `{"value", "kind", "agents"}`. `kind`: `variable` (a single line, the default), `text` (32 KiB at most) or `file` (base64, 512 KiB at most). It cannot change afterwards. Values never come back. |
| `PATCH`, `DELETE /tasks/{id}`, `POST /tasks/{id}/run` | `paused`, `ring`, `runs`, `own`, `name`, `schedule`, `prompt`, `command`, `text`, `agent`. |
| `POST`, `DELETE /tasks/{id}/done` | The user is done with a task that is `over`, or takes that back. Its conversation gets an `event` of the user, which its agent hears of with the next message. `{"wake": true}`: at once, to bring up to date what it keeps, and `conflict` for a `command`. Nothing is left of an event that no agent has heard. |
| `GET /memory` | `{"files", "changes", "agents": [{"id", "files", "changes"}]}`: the general one, then that of each agent that writes in its own. `changes` holds all that the server did, the latest first: `before` has one line for each fact that was replaced, `after` is empty when they were removed. |
| `PATCH /memory` | `{"file", "text"}`, and `agent` for its own memory. |
| `POST /memory/changes/{id}/undo` | For both kinds. `conflict`: the fact has changed since. `too_large`: no room for what it would give back. |
| `GET /usage` | The last statement of each quota. `at` is the date of its oldest window. `refreshing`: a new one is on its way, ask again every few seconds until this is false. |
| `GET /usage/history?days=30` | The tokens that the agents consumed on these last days, 366 at most: `{"today", "rows": [{"day", "agent", "backend", "model", "input", "output", "cache_read", "cache_write", "estimated"}]}`. Days are `2026-01-31`, in the server's time zone. A row is there when something was consumed, and none of its counts holds another one. `estimated`: at least this, as the CLI did not tell it all. `agent` is empty for those that were deleted, `model` for the one that the CLI chose. Nothing comes from incognito conversations. |
| `GET /voices` | `{"voices": [{id, name, language}]}`, of Google and of Microsoft, as the server has them. An agent without a `voice` has the server's. |
| `GET /status` | Version, room used, `update`: `running`, `results`, and `steps` with the present `step` (`waiting` for the agents and `restarting` come last; empty when nothing is under way). `at` is the date of the last one. `?checks=1` adds the checks of `suba doctor`. |
| `PATCH /settings` | `archive_after_days`, or null, and `model_choices`, whole: by CLI, `{"pinned": [model], "hidden": [model], "effort", "efforts": {model: effort}}`. An effort that neither the conversation nor its agent says is that of the model, then that of the CLI. `{}`: nothing was ever chosen. Returns all the settings, even for no change. |
| `POST /update`, `GET /export` | |
| `/relay/{name}/{path}` | Any method, to a service of `api.relay`. |
| `POST /webhook/{name}` | With `X-Webhook-Secret`, and no token. The body goes to an agent. |

**Skills.** All the skills are in one place, for all the agents and all the CLIs. An agent with `skills: null` has them
all, and those to come. With a list, it only has these, in its instructions and in `GET /commands?agent=`.

- `POST` and `PATCH /agents` refuse an unknown name (`invalid`). A skill that is deleted later stays in the list, and has no
  effect: send only names that `GET /skills` gives.
- An agent with a list can make a skill. When its turn ends, the skill goes with the others, and its name is added to the
  list of this agent (a `change`). If the name is taken, it gets a number: `backup-2`. The other agents with a list do not
  have it.
- An agent without `terminal` has no skill at all.
- This choice keeps things tidy, and protects nothing: an agent with a terminal can read every file of the account.

## Notifications

`aps.category` is `ANSWER`, `FAILURE`, `QUESTION`, `PHONE`, `APPROVAL` or `HIDDEN`. Next to `aps`: `type` (`done`, `failed`,
`question`, `phone`, `approval`, `task`), `conversation`, `message`, `agent`, and `block` with its `options`, `failure` or `phone`.
Without words of its own, the alert has a `loc-key` for the app to translate: the category, or `HIDDEN_<category>`. That of an
approval never says what it is about: it can be refused from there, and approved only where it is read whole. But for an incognito
conversation, `rev` is the revision of the server then, and `position` that of the message: an app that is as recent, has the
messages from before this place and not this one knows that it was deleted. `block` is there even when the content is hidden.

What is read, answered, archived or deleted leaves the other devices, unless their stream is open. Neither of these is kept for an
iPhone that is off, where it would take the place of a notification that rings:

- `{"aps": {"badge": 1}}`, when the number falls.
- `{"aps": {"content-available": 1}, "rev": 42}`, when a notification that was sent has nothing left to say. The app follows the
  stream up to this revision, then takes away what it can. iOS allows a few of these an hour.

Apple refuses more than 4096 bytes, so every text may be cut, and then ends with `…`: an option at 80 characters, a text of
`phone` at 200, and shorter still when that is not enough. All the options are there, in order. Before acting on a block,
read it whole with its message.

A Live Activity gets `content-state`: `status`, `actions`, `started_at`, `message`, `hidden`, `question: {block, text,
options}` while one is open, and otherwise `said`, the last thing that the agent said before it went on working (200
characters, without its Markdown, and not when the content is hidden). It ends with the turn and leaves the lock screen
at once, or after 15 minutes when the turn was `stopped`. That of a message that is deleted ends at once.

## Widgets

`POST /glance` answers what waits for the user: `questions`, `work` and `unread`, each with a `count` and the `first` eight, the
latest first. Each of these has `conversation`, `title` and `agent`.

- `questions` are the open blocks of the types `question`, `phone` and `approval`, with `message`, `block` and `type`. They wait as
  long as nobody answers, and the agent gets no other message of the user. Only a `question` has its `text` (300 characters) and
  its `options` (120 each): the others have to be read whole, with their message. That of a sub-agent is there too, in its own
  conversation.
- `work` has the conversations whose agent works, or a sub-agent of theirs, since `at`. One that waits for an answer does not count.
- `unread` counts like the badge. `at` is the date of the last thing that came.

A locked conversation only counts, as they all do with `hide`. An incognito one does not even count.

`token` is Apple's for the widgets (`WidgetPushHandler`), which is not that of `push`, and `environment` is the same as there. The
server then sends `{"aps": {"content-changed": true}}`, of the type `widgets`, when what this device was last given is not true any
more, unless its stream is open: three seconds after the change, and five minutes at least after the one before, but for a question
or for what has just been hidden. iOS promises nothing: the widget also asks from time to time. Without a `token`, or after a week
without a request, the server forgets the one that it had.
