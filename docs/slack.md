# Slack as a second chat (design, not built yet)
Goal: everything Telegram does for devbox today, from Slack. That means a conversation per project,
replies and files, permission prompts, the progress status, `/restart` and friends, and job notices,
with the same security as now.

Status: research and design only. Facts marked *to verify* come from Slack's API docs as of
2026; check them against the docs before building.

## What Telegram support is today
- **Official plugin plus our patch.** `claude-plugins-official/external_plugins/telegram/server.ts`
  (~1050 lines) is an MCP *channel* server. It declares `claude/channel` and
  `claude/channel/permission`, turns chat messages into `notifications/claude/channel`, offers
  `reply`/`react`/`edit_message` tools and relays permission prompts.
- `telegram/scripts/telegram-patch/ours.ts` (~1350 lines) is our version of it, kept across plugin
  updates by `tg-patch.sh`, with the chat-neutral part in `chat-core.ts` (~1150 lines) beside it
  (step 1 below, done). Together they add:
  - topics per project and the daemon client;
  - the status message, turn summary and change list;
  - questions (AskUserQuestion), typed prompts, `/restart` `/new` `/clear` `/resume` `/mcp`;
  - Claude Code commands typed into tmux, copy buttons.
- **One poller.** `tg-daemon.ts` (~400 lines) holds the only `getUpdates` connection, in its own
  container. It opens a topic per project folder and routes it over a unix socket to that
  project's session.
- **Hooks.** `hooks/telegram_bridge.py` (64 lines) POSTs every hook event to the session's plugin.
  It knows nothing about Telegram.
- **devbox:** `devbox tg setup|check|up|…`, the daemon container, pairing, `devbox doctor`, job
  notices (`tg_post`), and `TG_*` settings.

## Research
- **No official Slack plugin.** `claude-plugins-official` (checked 2026-10-31) has channel plugins
  for telegram, discord, imessage and fakechat. fakechat (~300 lines) is the minimal channel
  server. discord (~900 lines, discord.js) is the closest model: a workspace, buttons
  (`ButtonBuilder`) for permission prompts, and the same `access.json` pairing. So Slack needs its
  own channel server, written by us.
- **Socket Mode** (*to verify*):
  - The app opens a websocket (`apps.connections.open` with an app-level `xapp-` token), so no
    public URL is needed and it works behind devbox's firewall or proxy.
  - Events, button clicks (`block_actions`) and slash commands all arrive over that socket.
  - Slack *spreads* events across an app's open connections (up to 10) instead of sending each to
    all of them. Several sessions each connecting would lose messages, the same problem Telegram's
    409s caused. So we need **one daemon** per app, exactly like `tg-daemon.ts`.
- **Web API** (`xoxb-` bot token):
  - `chat.postMessage` (about 1 message/s per channel);
  - `chat.update` for edits (Tier 3, about 50/min, enough for a status edit every 3 s);
  - `reactions.add`;
  - `files.getUploadURLExternal` + `files.completeUploadExternal` (what `files.uploadV2` wraps);
  - `files.info` and authenticated downloads from `files.slack.com`.
- **Formatting:**
  - `mrkdwn` and Block Kit, no HTML;
  - a message holds up to about 40 000 characters, a section block 3000;
  - no collapsible quote and no copy button: long output goes as a file snippet or into the
    thread; code blocks have their own copy on desktop.
- **Status:** bots have no "typing" indicator. Apps of the "Agents & Assistants" kind can set a
  thread status (`assistant.threads.setStatus`, "is thinking…") (*to verify* its scope and
  availability). Otherwise the status is a message edited with `chat.update`, as on Telegram.
- **Slash commands** are registered in the app manifest and are workspace-wide: one command,
  `/claude <restart|new|clear|resume|mcp|compact|cost|context|model|status>`, routed by the
  thread or channel it is typed in.
- **Install:** an app is created from a **manifest** (YAML/JSON: scopes, socket mode, the
  command, events). It's installed per workspace, and company workspaces may need an admin's
  approval.
- **Scopes** (*to verify* the exact set):
  - `chat:write`, `im:history`, `im:read`, `im:write`;
  - `reactions:write`, `files:read`, `files:write`;
  - `commands`, `users:read`;
  - `app_mentions:read` and `channels:history` only if channels are used.
- **Libraries:** `@slack/socket-mode` + `@slack/web-api` (or `@slack/bolt`, which wraps both).
  A new dependency for the plugin, to be agreed; plain `fetch` + `WebSocket` in Bun is the
  no-dependency option.

## Design
**Where a project lives.**
- **Recommended:** one DM with the bot, and a **thread per project session**.
  - The project's first message starts the thread; its `thread_ts` is the route, like a topic's
    `message_thread_id`.
  - A message outside any thread goes to the session started last, like Telegram without topics.
- **Alternative:** a channel per project (`conversations.create`). It's easier to read, but needs
  `channels:manage` and clutters a shared workspace.

**Components** (mirroring Telegram):

| Telegram | Slack |
|---|---|
| `tg-daemon.ts`, container `devbox-tg` | `slack-daemon.ts`, container `devbox-slack`: the one Socket Mode connection, routing by `thread_ts` |
| `server.ts` + `ours.ts` | `slack/server.ts`: our own channel server (no upstream to patch) |
| `telegram_bridge.py` | the same script, renamed `chat_bridge.py`; it only POSTs hook JSON |
| `access.json`, pairing | the same file format; Slack user IDs (`U…`) instead of chat ids |
| `.env`: bot token | `.env`: `SLACK_BOT_TOKEN` (`xoxb-`), `SLACK_APP_TOKEN` (`xapp-`) |
| `topics.json` | `threads.json`: user → project folder → `thread_ts` |

**Shared code first.** About two thirds of `ours.ts` doesn't depend on Telegram:
- the turn/status logic;
- the change list;
- the hook bridge server;
- questions;
- typed prompts and terminal commands;
- `/restart`/`/resume`, sessions and context usage.

They are in a chat-neutral module, `chat-core.ts`, behind a small interface (`send`, `edit`, `delete`,
`sendFile`, `typing`, buttons as rows of label + data), which keeps Slack and Telegram from drifting
apart. `ours.ts` stays a minimal patch (an invariant in AGENTS.md): it imports the module. Still
Telegram-shaped in the module, for step 3: its texts use Telegram's HTML subset (the Slack server
converts them to mrkdwn), chat ids in a `<channel>` tag are taken to be numbers, and the change
list is cut to Telegram's 4096 and 1024 character limits.

**Mapping of features:**

| Feature | Slack |
|---|---|
| Message → Claude | `message.im` event (and `app_mention` in channels) → `notifications/claude/channel` with the thread as `chat_id`/`message_id` attributes |
| `reply` (text, files, `reply_to`) | `chat.postMessage` with `thread_ts`; mrkdwn; files by external upload; over 3000 chars → a snippet file |
| `react`, `edit_message` | `reactions.add`, `chat.update` |
| Permission prompt | a Block Kit message with Allow / Deny / See more buttons → `block_actions` → `notifications/claude/channel/permission`. Same rule as now: not relayed when devbox's `APPROVALS` answers every prompt |
| AskUserQuestion | buttons per option (static select for many), "Other" → a modal or the next message |
| Status message | `chat.update` of one message in the thread (📋 todo, 💬 last line, ⚙️ tool, time); kept as the ✅ Done line |
| Changes (diff) | a snippet file (`.diff`), the header as the message |
| Commands | `/claude <sub>`; terminal commands (`compact`, `cost`, …) typed into tmux as now |
| Job notice | `chat.postMessage` from the host with the bot token into the project's thread (`threads.json`), as `tg_post` does today |

**Security** (same rules as Telegram, plus the workspace):
- Only allowlisted user IDs are heard. In a shared workspace everyone else can see the bot, so
  pairing stays as strict as now.
- The tokens live in `~/.claude/channels/slack/.env` (mode 600) and reach only the daemon and the
  plugin, never job containers.
- Network: `slack.com`, `*.slack.com` (`wss-primary.slack.com`, `files.slack.com`) on the allowlist.
  With `FIREWALL=proxy`, the websocket goes through `CONNECT` like any HTTPS.
- Code, diffs and logs sent to Slack fall under the workspace's retention and export rules.
  Company workspaces should know that.
- `--channels plugin:slack@…` meets the same org policy as Telegram. The typed-prompts fallback
  works unchanged, because it goes through tmux.

## devbox side
- **Setting:** `CHAT=telegram|slack` (machine or project), default `telegram`. A project could use
  both later; not needed at first.
- **Setup:** `devbox slack setup`:
  1. print an **app manifest** to paste at api.slack.com/apps ("From a manifest");
  2. ask for the two tokens and check them (`auth.test`, `apps.connections.open`);
  3. pair the account: DM the bot, confirm in the terminal;
  4. install the hooks, like `devbox tg setup`.
- **Containers:** `devbox-slack` (the daemon, `--restart unless-stopped`); project containers
  connect to its socket.
- **Commands:** `devbox slack setup|check|up|down|restart|status|logs`, `devbox doctor` checks, and
  job notices.
- **Docs:** this page becomes the user guide, `docs/faq.md` gets the symptoms, and the README and
  `devbox --help` list the commands.

## Effort and order
1. **Shared module out of `ours.ts`**, no behavior change; Telegram keeps working (one PR,
   medium). Done: `telegram/scripts/telegram-patch/chat-core.ts`.
2. **`slack-daemon.ts` + `slack/server.ts`**: messages, `reply`/`react`/`edit`, threads, pairing,
   permission buttons (one or two PRs, large).
3. **Status, questions, changes, commands, typed prompts** through the shared module (one PR).
4. **devbox:** `CHAT`, `devbox slack …`, doctor, job notices, manifest, docs (one PR).

## Open questions
- Threads in a DM, or a channel per project?
- A dependency (`@slack/bolt`), or plain `fetch` + `WebSocket` in Bun?
- Is an "Agents & Assistants" app (thread status, suggested prompts) available in the target
  workspace, or a plain bot only?
- Will the workspace admins approve the app's scopes (files, DMs, commands)?
