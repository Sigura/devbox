# Telegram, topic mode

One bot for every session. A single daemon (`scripts/tg-daemon.ts`) polls Telegram, which allows
only one poller per token. It opens one DM topic per project directory and routes each topic to
that project's Claude session. The official plugin's `server.ts` is patched
(`scripts/telegram-patch/ours.ts`, kept across plugin updates by `scripts/tg-patch.sh`) to
connect to the daemon, and the hooks in `hooks/telegram_bridge.py` forward tool events and
questions to Telegram.

The patch is two files and a module of each (`rich.ts` beside `ours.ts`: rich messages and reply context; `opencode.ts` beside `chat-core.ts`, [OpenCode's server](#what-ourts-changes)). `ours.ts` replaces `server.ts` and holds what is Telegram's: access, topics,
the daemon client, the tools, the permission relay and the bot commands. `chat-core.ts` is installed
beside it and holds what doesn't depend on the chat: the hook bridge, the status message, the change
list, questions, typed prompts, terminal commands, `/restart` and `/resume`, sessions and context
usage. It reaches the chat only through the `send`/`edit`/`delete`/`sendFile`/`typing` functions
`ours.ts` gives it (`init`), so a second chat ([Slack](../docs/slack.md)) can use the same code.
`tg-patch.sh` merges `ours.ts` with upstream changes and copies the modules as they are.

## One-time setup
**In @BotFather** (the only part devbox can't do for you; setup prints these steps too)
1. Open https://t.me/BotFather and send `/newbot`. Send a display name (anything, e.g. "Claude
   workstation"), then a username ending in `bot` (e.g. `claude_<you>_bot`); BotFather says when one
   is taken. Copy the token from its reply: digits, a colon and ~35 characters
   (`123456789:AAE…`). Setup accepts it with stray quotes or spaces.
2. **Turn on topics** in the bot's settings (Threaded Mode / topics in private chats), so each
   project gets its own topic. Setup checks it and waits for you if it's off; you can skip it
   (`s`): then the bot works without topics, as [one conversation](#without-topics).
- Leave the command menu, privacy mode and group settings alone. The server sets the menu itself,
  and the bot is DM only.

**Then run `devbox tg setup`** (the first `devbox up` offers it). It runs
[`tg-setup.sh`](tg-setup.sh) in a one-off container, so the host needs only Docker:
1. Installs the official plugin. It adds the `anthropics/claude-plugins-official` marketplace if
   needed, then runs `claude plugin install telegram@claude-plugins-official`.
2. Copies `scripts/` and `hooks/` into `~/.claude` and applies the patch (`tg-patch.sh apply`).
3. Asks for the token (hidden) and checks it with `getMe`. It saves the token to
   `~/.claude/channels/telegram/.env` (mode 600).
4. Checks that topics are on.
5. **Pairing:** asks you to message the bot, shows who wrote (name, @username, id) and pairs that
   account only after you confirm in the terminal. Then it sets the policy to "paired accounts only".
   This does the same as the plugin's `/telegram:access pair` without a Claude session. No other
   poller may run meanwhile, so setup stops the daemon container and starts it again afterwards.
   For a second bot (`TG_BOT=name`) it first offers the accounts paired with your other bots, so
   there's nothing to confirm. You still press Start in the new bot's chat (a bot can't write to you
   before that), and setup sends each account a test message to check.
6. Merges [`settings.telegram.json`](settings.telegram.json) into `~/.claude/settings.json`: the
   bridge hooks, the patch-keeping SessionStart hook, and reply permissions. It only adds what's
   missing and keeps a `.bak`.

Every step is skipped when it's already done, so re-running it is safe. `devbox tg check` reports the
token, topics, paired chats, patch and daemon.

Use **one bot per machine**. Telegram allows only one poller per token, so if a colleague's
workstation runs at the same time, it needs its own bot.

## Troubleshooting
Start with `devbox tg check` (`TG_BOT=name` in `.devbox.conf` checks that bot). `devbox tg setup`
fixes most things, and re-running it is safe: done steps are skipped.

| You see | Why, and what to do |
|---|---|
| `Telegram rejected that token (Unauthorized)` | The token is wrong or was revoked. BotFather: `/mybots` → your bot → API Token, copy it again. |
| `Topics are off` (setup, `tg check`, ⚠️ on each session start) | The bot works [without topics](#without-topics), as one conversation. For a topic per project: BotFather: `/mybots` → your bot → Bot Settings → topics (Threaded Mode), then `/restart` in the chat. Not there? Update Telegram, or use BotFather's mini app. |
| `message thread not found` | The project's topic is gone: deleted, or made by another bot (a new token with an old `topics.json`). The session resends to the plain chat and reconnects; the daemon makes a new topic. |
| Setup waits, your message never shows | You wrote to another chat (BotFather, a group). Open `https://t.me/<your bot>` and press Start. |
| `Another program is reading @bot's messages` (409) | One reader per token. Quit a host Claude session started with Telegram, stop a `devbox-tg-*` from another `TG_BOT` (`devbox tg status`, `devbox tg down`), or give the other workstation its own bot. |
| No topic for a project | Topics appear when its Claude starts: `devbox up`, then `devbox attach` to see it's running. `devbox tg status` shows the daemon; `devbox tg logs` its log. |
| `TG_BOT=name isn't set up yet` on `devbox up` | That project uses its own bot: `devbox tg setup` in the project. |
| The bot doesn't answer you | Your account isn't paired (`devbox tg check` counts paired chats; `devbox tg setup` → n to "Keep them as they are"), or that project's container isn't running (`devbox ls`). |
| A colleague wants Telegram on their workstation | Their own bot (one reader per token) and their own `devbox tg setup`. |
| Token leaked | BotFather: `/mybots` → your bot → API Token → Revoke, then `devbox tg setup`: the old token fails, so it asks for the new one. |

## Without topics
A bot with topics off still works, as one conversation in its plain chat:
- Each session start posts its *Session started* line with a note: ⚠️ topics are off, 💬 which
  session the chat goes to now, 🧵 how to turn topics on.
- The chat goes to the session started last. When that one ends, it goes back to the previous one,
  and the chat says so (💬 *… ended; this chat now goes to …*).
- Turn topics on in @BotFather, then `/restart` in the chat: the restarted session gets a topic.
  The daemon checks again on every session start.

## In devbox
- `devbox up` starts the daemon in its own small container (`devbox-tg`) if it isn't running. That
  container sees only `~/.claude/channels/telegram` and the scripts (read-only). It runs with
  `--restart unless-stopped`.
- Project containers run with `TG_DAEMON_EXTERNAL=1`. They connect to the daemon's socket and never
  start a second poller. Host sessions use the same daemon.
- With `PROTECT_HOST=1` (the default) project containers get the bot's `.env` and `access.json`
  read-only: the daemon routes every project's messages by that allowlist, so no container may
  change it. Pair accounts with `devbox tg setup`, not from Telegram, and `devbox restart` running
  projects afterwards.
- Each project gets its own topic, named after the folder. A second session in the same folder gets
  `name (2)`. `/restart`, `/new` and `/resume` work inside containers through `tg-claude.sh`.
- `TG_BOT=<name>` in `.devbox.conf` gives a project its own bot (`channels/telegram-<name>`, own
  daemon container `devbox-tg-<name>`). Run `devbox tg setup` in that project for its token; until
  then `devbox up` says the project has no Telegram.

## `/po`'s engine in the daemon's container (`TG_POLISH_MODELS`)
`scripts/polish/` is burnish's engine, copied: `engine.py` and `selector.py` as they were (imports
aside) until voice: `engine.py` now also holds `WhisperEngine`, on a base class shared with
`LlamaEngine`, and `selector.py` passes over tiers whose model isn't in the folder and leaves room
for Whisper; `config.py`, `models.py` and `default_config.toml` cut down to what the engine reads (no
downloads, no LanguageTool, no DeepSeek). `server.py` is ours: the chat-completions call of `/po` on a
Unix socket, `polish.sock` in the bot's state folder, which every session's container already mounts.
No port, no firewall opening, and nothing of burnish or another project runs.

```bash
# ~/.config/devbox/default.conf
TG_POLISH=on                                     # in the project's .devbox.conf (devbox up --polish on); off by default
TG_POLISH_MODELS=~/.local/share/burnish/models   # the GGUF files, in burnish's layout
TG_POLISH_GPUS=device=0                          # default: all
```
then `devbox tg restart` (the daemon's container is shared by all projects and made once).

- **Weights:** `MODELS/NAME/FILE.gguf`, `NAME` and `FILE` as in `scripts/polish/default_config.toml`
  (`gemma4:26b-a4b-imat` → `gemma4-26b-a4b-imat/gu-q4_0_dn-q4_0.gguf`). The folder is mounted
  read-only; devbox downloads no model into it (with `TG_VOICE=on` and no `TG_POLISH_MODELS` it
  downloads one into its own folder: [voice](#voice-messages-as-text-tg_voice)). Other models, tiers or `keep_alive_seconds`: a `polish.toml`
  in the bot's state folder (`~/.claude/channels/telegram/`), same keys; tables merge, lists replace.
- **Which model:** the GPU with the most free VRAM (from `nvidia-smi`) gets the highest tier it has
  room for; a GPU that already holds the model keeps it. This differs from burnish, which takes the
  first GPU with room; `[selection] gpus` in `polish.toml` gives a fixed order instead. When no GPU
  has room, the CPU tier's model runs and `/po`'s answer starts with a ⚠️ line saying so. It loads on the first `/po` and is freed after an idle hour
  (`keep_alive_seconds = 3600`; burnish's default is 600). After the first load the engine keeps a
  CUDA context of a few hundred MB on each GPU it sees: `TG_POLISH_GPUS` narrows that.
- **llama.cpp:** a conda env with conda-forge's CUDA 12 build and `llama-cpp-python`
  (`scripts/polish/environment.yml`; nothing compiles). The container's first start makes it in
  `~/.devbox/tg-polish` on the host, 3.4 GB on disk that `devbox tg logs` shows, and every
  later start uses that copy. It is never remade unasked: when `environment.yml` changes,
  `devbox doctor` says so; `rm -rf ~/.devbox/tg-polish` and `devbox tg restart` make it again.
- **The container** then has the GPUs and no 512 MB memory limit; without `TG_POLISH_MODELS` it is
  as small as before. An NVIDIA GPU with a CUDA 12 driver is assumed.
- `devbox doctor` (and `devbox tg check`) says whether the engine runs, is still being installed,
  or the container was made with other settings.

## Voice messages as text (`TG_VOICE`)
A voice message, an audio file or a video note becomes text before Claude sees it: the plugin
downloads it from Telegram (`ours.ts`) and posts it to `/v1/audio/transcriptions` at `polish.sock`
(`chat-core.ts`), where the engine above runs [faster-whisper](https://github.com/SYSTRAN/faster-whisper)
(`WhisperEngine` in `scripts/polish/engine.py`). English only. Nothing of burnish or text2audio runs.

```bash
devbox up --voice on           # or TG_VOICE=on in .devbox.conf; off by default
devbox tg restart              # downloads the weights, starts the engine
```

- **In the chat:** the text goes to Claude as your message, and comes back to you as
  `🎙 Heard, sent to Claude:` with 📋 Copy (up to 256 characters; a longer text copies on a tap), to
  paste, edit and send yourself. A caption stays in front of it. With `TG_POLISH=on` nothing is sent
  yet: the text is polished and shown as `/po` shows it, with ✅ Send, ↩️ Original (as heard),
  ✖️ Cancel and 📋 Copy; when the polish fails, the text as heard gets the buttons. Silence sends
  nothing. A file over 20 MB (more than a bot may download) or a stopped engine is said in the chat,
  and Claude gets the attachment as without `TG_VOICE`.
- **Weights:** `devbox tg up` (so `devbox up` too, when it starts the daemon) downloads them with
  `curl` on the host into `~/.devbox/tg-models`, from huggingface.co at the commits pinned in
  `scripts/polish/weights.tsv`, and checks each file's SHA-256 before it gets its name; a file of
  the manifest's size isn't downloaded or hashed again. The machine gets what its largest GPU (of
  `TG_POLISH_GPUS`) holds: `distil-large-v3` (1.5 GB) with a GPU, `small.en` (0.5 GB) without one.
- **`/po`'s model too**, when `TG_POLISH=on` names neither `TG_POLISH_MODELS` nor `TG_POLISH_URL`:

  | largest GPU | `/po`'s model | download | VRAM after a `/po` | with Whisper beside it |
  |---|---|---|---|---|
  | 24 GB | `gemma4:26b-a4b` (Google's QAT q4_0) | 14.4 GB | 14596 MiB | 16865 MiB |
  | 12 or 16 GB | `gemma4:12b` (Google's QAT q4_0) | 7.0 GB | 7542 MiB | 9811 MiB |
  | smaller, or none | `gemma3:4b` (Q4_K_M) | 2.5 GB | 3120 MiB | 5389 MiB (on a GPU of 8 GB) |

  (measured on an RTX 3090 Ti, `n_ctx` 8192; distil-large-v3 alone takes 2269 MiB). The tiers'
  `min_free_vram_mb` in `default_config.toml` are these plus about 1 GiB, since other processes on
  a card grow after they start.
  The engine then reads its models from `~/.devbox/tg-models`, and a tier whose model isn't there
  is passed over.
- **Which GPU:** Whisper goes on the GPU with the most free VRAM that has `[voice] min_free_vram_mb`
  free, else on the CPU (`⚠️ … ran on the CPU` before the text). A `/po` tier needs its own
  `min_free_vram_mb` and Whisper's together, so both fit one card. Both are freed after an idle hour.
- **The env** gets faster-whisper and CTranslate2 from PyPI and cuDNN from conda-forge
  (the env is then 3.4 GB on disk). An env made before voice has none of them: `devbox doctor` says it is older, and how
  to remake it.

## Projects from Telegram (`/projects`, `/devbox NAME`)
In the bot's own chat (outside topics), the admin lists the devbox projects and starts one's session:
`/projects` shows the folders under `PROJECTS_ROOT` (default `~`, two levels deep) that have a
`.devbox.conf`, ▶ for those with a running session; `/devbox NAME` runs `devbox up` there when none
runs (NAME as `/projects` shows it, or the folder's name when only one has it), `/devbox NAME restart`
`devbox restart` (Claude continues), `/devbox NAME stop` `devbox stop`. Below the list, `/projects`
gives up to four of these commands for the real projects, tap to copy: restart and stop for a running
one, `/devbox NAME` for a stopped one.
- **Who:** `TG_ADMIN` (a Telegram user id, in `~/.config/devbox/default.conf`); empty, the first id
  in `access.json`'s `allowFrom`. Everyone else gets a refusal. `devbox tg restart` applies a change.
- **How:** the daemon's container has no docker, so `tg-daemon.ts` calls devbox-projects, a host
  process (`gh-mcp.py serve-projects`, started by `devbox tg up`, stopped by `tg down`) on a socket in
  `~/.devbox/projects/devbox-tg`. That folder is mounted into the daemon's container only, never
  `TG_STATE`, which every project's container can write. Its only tools are the list and `devbox up`,
  `restart` and `stop` in a listed folder. Log: `~/.devbox/projects/devbox-tg.log`; `devbox up`'s own:
  `<project>/.devbox/logs/projects-up.log`.
- The same tools for Claude in a project with `PROJECTS_MCP=on`; `PROJECTS_MCP_PROJECTS` limits which ones (docs/jobs.md).

## Job notices (posting from outside Claude)
When a `devbox job` ends, `devbox` posts its exit code, run time and last log lines to the
project's topic. Neither route that Claude sessions use works from outside Claude: the daemon's
socket only takes a session's `hello`, which opens a topic (a second one, `name (2)`, if the
project's session is connected), and the hook bridge is a port on each Claude's own loopback.
Instead, `devbox` calls `sendMessage` on the Bot API itself. Telegram allows only one
`getUpdates` poller per token, but sending doesn't count, so this doesn't clash with the daemon.
- **Where:** `topics.json` maps chat → project folder → thread id. The folder's key (no `#n`) is
  the topic of its first session, the one `devbox up` starts. With no entry, or a deleted topic,
  the message goes to the chat itself.
- **Who:** every chat in `access.json`'s `allowFrom`, with the token from `.env`. It runs on the host
  (`devbox _job-notify`, started detached by `devbox job`), so the token never enters the job
  container.
- No change to `ours.ts` or `tg-daemon.ts`. `JOB_NOTIFY=off` in `.devbox.conf` turns it off.

## Channels blocked: typed prompts
Claude Code can refuse `--channels` for the logged-in account (`--channels blocked by org policy`,
or `Channels are not currently available`). It still starts the plugin, which connects to the
daemon and gets the hook events, but drops every message the plugin hands it. The plugin then
types each message into Claude's own tmux pane instead, as an ordinary prompt:
- **When:** only once Claude's pane (`$TMUX_PANE`) shows one of those refusals, or Claude's log of
  this MCP server says `Channel notifications skipped` (Claude Code 2.1.316 folds the refusal into
  `1 more notice hidden`). The log is the newest file started before the server in
  `~/.cache/claude-cli-nodejs/<project>/mcp-logs-plugin-telegram-telegram/`. With channels
  working nothing changes. Outside tmux (a host session started without it) there's no fallback.
- **What is typed:** `<channel source="plugin:telegram:telegram" chat_id=… user=… ts=…>text</channel>`,
  the same tag a channel message has, so Claude replies with the `reply` tool and the status message,
  turn summary and change list work as usual. It goes in as one bracketed paste (newlines stay in the
  prompt), then Enter. Control characters are dropped (an `ESC` could end the paste and type keys of
  its own) and `</channel` in the text is escaped.
- **Permission prompts** can't go to Telegram (Claude doesn't send them to the plugin without
  channels). The topic gets a notice; answer it in the terminal (`devbox attach`). While a dialog is
  open, messages wait: an Enter would answer it.
- Text half-typed in Claude's prompt box ends up in front of the message. A message that arrives
  while Claude works waits in Claude's queue, as a typed prompt does.

## Read-only plugins and `bun install`
The plugin starts with `bun install`, which fails in a read-only directory even when nothing needs
installing. Containers mount `~/.claude/plugins` read-only, because the host runs that code. Each
container therefore gets its own copy of the Telegram plugin, refreshed on every `devbox up` and
mounted writable over the plugin's path (`PLUGINS_RW`). Nothing a container writes reaches the
host's plugin.

## Changes against the original patch (for containers)
Containers share `~/.claude` but each has its own pid namespace and loopback:
- **Restart files:** `restart-*` / `restarted-*` are keyed by `<hostname>-<pid>`, because wrapper
  pids repeat in every container (`tg-claude.sh`).
- **Hook bridge:** `bridge-*.json` is keyed by `<hostname>-<claude pid>` (`chat-core.ts`,
  `telegram_bridge.py`). Otherwise a hook in one container posts to another container's
  loopback port.
- **Daemon start:** the daemon also treats a live socket as "another daemon is running"
  (`tg-daemon.ts`). It can't see a daemon in another container through `/proc`, so it would
  start a second poller and both would get 409s.
- **External daemon:** `server.ts` doesn't start a daemon when `TG_DAEMON_EXTERNAL=1`.
- **Typed prompts:** with channels refused, messages are typed into
  Claude's tmux pane instead of sent as `notifications/claude/channel` ([above](#channels-blocked-typed-prompts)).
- **OpenCode as the parent** (`chat-core.ts`): the CLI among the ancestors may be `opencode`, which
  starts this server as an ordinary MCP server (devbox `AGENT=opencode`). It has no channels, so the
  session registers without the `--channels` check. With its server (`DEVBOX_OPENCODE_URL`, which
  devbox sets for `opencode --port`), messages are posted to its session and `/restart`, `/new`,
  `/resume`, `/compact`, `/model`, `/cost`, `/context` and `/mcp` are calls of its API, and its
  event stream comes in as hook events for the status message, and its permission requests as
  messages with Allow / Deny buttons (on the questions' `ask:` button data): that is
  `opencode.ts`, a module beside `chat-core.ts` which only it imports and `tg-patch.sh` installs
  with it. Without the server its messages are typed prompts,
  `/new`, `/clear` and `/compact` type OpenCode's own `/new` and `/compact`; `/restart`, `/mcp`,
  `/resume`, `/model`, `/cost`, `/context` and the terminal-only ones answer that they aren't
  supported with OpenCode yet and what to do instead; `/help` lists what works (`ours.ts`: `/new`
  goes through `newSession`, `/help` and the terminal-only answer ask `chat-core.ts` first,
  `/context` and `/mcp` pass their name so the answer names the command that was sent).
- **Without topics:** the daemon accepts sessions for a bot with topics off and routes its plain
  chat to the session started last (`tg-daemon.ts`, [above](#without-topics)); before, it refused them.
- **Lost topic:** a send that fails with `message thread not found` is resent to the plain chat, and
  the session reconnects, so the daemon makes a new topic (`ours.ts`).
- **Stale pid file:** a daemon killed in its container leaves `daemon.pid`, and the next daemon in
  a fresh container usually gets the same pid. It treats its own pid there as stale; before, it took
  itself for a running daemon and exited, again and again under `--restart`.
- **Read-only `.env` and `access.json`** (`ours.ts`): the token loads even when `chmod` of `.env`
  fails, and an `access.json` on a read-only mount is read but never written, with `pairing`
  treated as `allowlist` (as in static mode). Both are read-only in project containers.
- **Status message** (`chat-core.ts`): it shows progress as well as the current tool: `📋 3/7 · Writing
  tests` from Claude's todo list (`TodoWrite`) and `💬` the last sentence Claude wrote this turn,
  read from the last 256 KB of the transcript. Work that a prompt Claude Code makes itself starts
  (a background task ending, a subagent report) gets a status message too, when the conversation
  came from Telegram. It ends on the one-line `✅ Done in …` without the "No reply was sent"
  summary. A turn is dropped after 4 h without a Stop, instead of 1 h, so long tasks keep their
  status.
- **`/clear`** (`ours.ts`): the same as `/new`, a fresh session, under the name Claude Code uses
  in the terminal.
- **Claude Code commands** (`chat-core.ts`): `/compact [instructions]` and `/model NAME` are typed into
  Claude's tmux pane (as typed prompts are), and the lines the screen shows after the command come
  back as an expandable quote ~4 s later. Refused while a dialog is open in the terminal (Enter would
  answer it), and outside tmux. `/model` needs a name: without one it opens a picker. `/cost` and
  `/context` open dialogs in the terminal that wait for a key and would leave Claude stuck, so they
  answer from the transcript instead (tokens and context %, no dollars). Interactive ones
  (`/config`, `/permissions`, `/login`, `/logout`, `/doctor`, `/agents`, `/hooks`, `/memory`,
  `/usage`) get "run it in the terminal" instead of reaching Claude as text.
- **`/mcp`** (`ours.ts`): restarts Claude Code keeping the conversation (as `/restart continue`), so
  every MCP server connects again; for one that came up before `/login` with channels off, say.
- **Permission prompts in devbox** (`ours.ts`): with `APPROVALS` allow or deny (`DEVBOX_APPROVALS` in
  the container), devbox's `PermissionRequest` hook answers every prompt, so the plugin doesn't relay
  them; before, each one left an "Allow / Deny" message in the chat that nobody needed to press.
- **Context warning** (`chat-core.ts`): once a session, at 85% of the window or at 300k tokens, since on a
  1M window 85% comes very late. A `/clear` or a compaction in the terminal arms it again.
- **Context in the start notice** (`chat-core.ts`: `withContext`; `ours.ts` passes the hello's notice
  through it): *Session started*, *Session restarted* and *Reconnected* say how full the context is, or
  that the conversation is fresh, since a `--continue` or `--resume` session looks new in the chat.
  `/context` and `/cost` find the session the same way before Claude's first hook event.
  `SessionStart` with `clear` or `compact` goes to the hook bridge too: a `/clear` in the terminal and
  the end of a compaction are posted to the chat that wrote last.
- **Numeric `chat_id`** (`ours.ts`): a tool call's `chat_id` sent as a number (OpenCode's models do)
  becomes a string, so `reply` (files too), `react` and `edit_message` pass the allowlist.
- **📋 Copy button** (`ours.ts`): `reply` takes `copy`, a text of at most 256 characters (Telegram's
  `copy_text` limit) for a Copy button under the message. An html reply with exactly one short
  `<blockquote>` gets one for that quote's text without it. Longer texts rely on tapping the quote,
  whose text is already sent as `<code>` (tap to copy).
- **`/po TEXT`** (`chat-core.ts`; the command and its buttons in `ours.ts`): a model polishes the text
  before it goes to Claude. Also as a reply to a message, to polish that one. The answer comes back
  as a quote with ✅ Send (the polished text goes to Claude as a message of yours), ↩️ Original,
  ✖️ Cancel and, up to 256 characters, 📋 Copy (to paste, edit and send yourself; a longer text
  copies on a tap). The prompt, the masking of code, links and paths, and the checks on the answer
  (placeholders, list lines, markdown markers, output limit) are those of
  [burnish](https://github.com/Sigura/burnish)'s polish step, without its drift ratio, since you
  read the result before it is sent. `/po` waits up to 5 minutes for a model that loads on the
  first request and says after 10 s that it is loading. Buttons of `chat-core.ts` can carry `copy`,
  which `ours.ts` sends as Telegram's `copy_text`. The model is one of:
  - **The engine in the Telegram daemon's container** (`TG_POLISH_MODELS`, for the machine's
    `~/.config/devbox/default.conf`): nothing else to run. See
    [its section](#pos-engine-in-the-daemons-container-tg_polish_models).
  - **Any OpenAI-compatible server:** `TG_POLISH_URL` (e.g. `http://llm-local:8080/v1`, a server
    published with `devbox serve --shared`) and `TG_POLISH_MODEL` in `.devbox.conf`, or in the
    environment outside devbox. It wins over the engine. Loading the weights is then the server's
    (llama-server: `--sleep-idle-seconds 3600`).

  Both need `TG_POLISH=on` in the project's `.devbox.conf`: `devbox up --polish on` writes it (on
  the first start too), `devbox tg restart --polish on` does for the daemon's container alone. It
  is off by default: the Telegram container then starts without the engine, so its env isn't
  downloaded and no model is loaded, and `/po` says it has no model.
- **Voice messages as text** (`TG_VOICE`; `chat-core.ts`: `transcribe`, `voicePreview`, and
  `polishPreview` taking a transcript; `ours.ts`: `hear`, passed to `handleInbound` by the voice,
  audio and video-note handlers and run after the gate, as `readText` is). See
  [its section](#voice-messages-as-text-tg_voice).

- **`/projects` and `/devbox NAME`** (`tg-daemon.ts`: `projectsCommand`, before the plain chat's
  session gets the message, and `ADMIN_COMMANDS`; `ours.ts`: the line in `/help`, whose line
  shows `/devbox NAME restart` as an example and says `/projects` gives ready commands). See
  [its section](#projects-from-telegram-projects-devbox-name).

- **Edited messages** (`tg-daemon.ts`: `edited_message` in `allowed_updates`, routed like a message
  but never answered with the session list or an orphan topic's note; `chat-core.ts`:
  `rememberInbound`, `editInbound`; `ours.ts`: `handleInbound` remembers what it delivers, through
  `deliver`, the `edited_message` handler, and one paragraph in the instructions). A message still
  waiting in the typed queue (a permission dialog is open) is replaced there: 👌. One Claude already
  has goes again with `edited="true"`, and the instructions say it replaces the earlier one: ✍.
  An edit of a message that never went as a prompt (a permission reply, an answer to a question, a
  command), one older than an hour or from before a restart gets 🤷 and goes nowhere; an unchanged
  text gets nothing.

- **Rich messages** (Bot API 10.1; `rich.ts`; `ours.ts`: `call`, the `markdown` format of `reply` and
  `edit_message`, their schemas and the instructions). `format: "markdown"` sends `sendRichMessage`
  with `rich_message.markdown`, or edits with `editMessageText`'s `rich_message`: Telegram renders
  headings, lists, tables, code and `<details>` itself. A reply over 32,000 UTF-8 bytes (the docs say
  32,768 "UTF-8 characters" and don't say whether markup counts) is split on paragraphs, never inside
  a code block or a `<details>`; a code block too big for one message closes and reopens its fence.
  A markdown reply's only short code block gets the 📋 Copy button. grammy 1.41's types predate these
  methods, so they go through `bot.api.raw` (`call`), past the same topic transformer.
- **Reply context** (`rich.ts`: `earlier`, `messageText`, `richToText`; `ours.ts`: `handleInbound`,
  `/po`, one paragraph in the instructions). A message that replies to or quotes another ends with
  `<replying_to message_id="…" author="…">` and the quote's text, else the replied-to message's
  (a rich message's blocks as text), at most 1,500 characters; `author="you"` is the bot's own. The
  meta gets `reply_to_message_id`. A topic's creation message, which every message in a topic replies
  to, is skipped. It comes after the text, so an edit of the message keeps it.
- **The status as a draft** (`chat-core.ts`: `ChatIO.draftable`/`draft`, `stopTurn`; `ours.ts`: both
  through `sendMessageDraft`, and the `stopped_message_generation` middleware; `tg-daemon.ts`: that
  update in `allowed_updates`, routed by chat and topic). In a private chat the status is a draft
  under one random `draft_id` per turn, refreshed at least every 15 s (a draft lasts 30 s), so no
  status message is left behind; the turn's last line ("✅ Done in …") comes as a silent message,
  or in the summary when Claude didn't reply. Drafts are off (`DRAFT_STATUS` in `chat-core.ts`): while one
  streams, Telegram puts "•••" in the send button's place in every topic, so the user can't send; the status
  is then an edited message, as in groups. With drafts on and Claude Code in tmux the draft has ⏹ (`can_stop`),
  except in a chat with topics, where Telegram shows it in every topic (`ours.ts`: `draft`). It sends
  Esc to Claude's pane, which skips the Stop hook, so the turn ends there with "⏹ Stopped after …".
  Groups keep the edited status message. `TG_STATUS_DELAY_MS` (tests) shortens the 8 s before the first status.
- **Command menu and topic links** (`tg-daemon.ts`: `setCommands`, `topicLink`, `startLink`;
  `ours.ts`: `COMMANDS`, sent in the hello). The daemon sets the menu, not each session: once per
  change, for all private chats, and for the admin's chat with `/projects` and `/devbox`, which
  others no longer see. The session list and `/projects` give each topic's link
  (`https://t.me/<bot>/<thread>`, Bot API 10.4), and `/start NAME` outside topics (what the deep link
  `https://t.me/<bot>?start=NAME` sends; letters, digits, `_` and `-`) answers with the link to that
  project's topic.

`tests/test_telegram.sh` covers the daemon change. It also showed that the original starts a
second poller next to a live daemon in another container.
