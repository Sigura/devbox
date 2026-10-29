# Telegram, topic mode

One bot for every session. A single daemon (`scripts/tg-daemon.ts`) polls Telegram, which allows
only one poller per token. It opens one DM topic per project directory and routes each topic to
that project's Claude session. The official plugin's `server.ts` is patched
(`scripts/telegram-patch/ours.ts`, kept across plugin updates by `scripts/tg-patch.sh`) to
connect to the daemon, and the hooks in `hooks/telegram_bridge.py` forward tool events and
questions to Telegram.

## One-time setup
**In @BotFather** (the only part devbox can't do for you)
1. Send `/newbot`, pick a name and a username ending in `bot`, and copy the token.
2. **Turn on topics** in the bot's settings (Threaded Mode / topics in private chats). This is the
   one setting you can't skip: with topics off, no session receives anything. Setup checks it and
   waits for you if it's off.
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
6. Merges [`settings.telegram.json`](settings.telegram.json) into `~/.claude/settings.json`: the
   bridge hooks, the patch-keeping SessionStart hook, and reply permissions. It only adds what's
   missing and keeps a `.bak`.

Every step is skipped when it's already done, so re-running it is safe. `devbox tg check` reports the
token, topics, paired chats, patch and daemon.

Use **one bot per machine**. Telegram allows only one poller per token, so if a colleague's
workstation runs at the same time, it needs its own bot.

## In devbox
- `devbox up` starts the daemon in its own small container (`devbox-tg`) if it isn't running. That
  container sees only `~/.claude/channels/telegram` and the scripts (read-only). It runs with
  `--restart unless-stopped`.
- Project containers run with `TG_DAEMON_EXTERNAL=1`. They connect to the daemon's socket and never
  start a second poller. Host sessions use the same daemon.
- Each project gets its own topic, named after the folder. A second session in the same folder gets
  `name (2)`. `/restart`, `/new` and `/resume` work inside containers through `tg-claude.sh`.
- `TG_BOT=<name>` in `.devbox.conf` gives a project its own bot (`channels/telegram-<name>`, own
  daemon container `devbox-tg-<name>`).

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
- **Hook bridge:** `bridge-*.json` is keyed by `<hostname>-<claude pid>` (`ours.ts`,
  `telegram_bridge.py`). Otherwise a hook in one container posts to another container's
  loopback port.
- **Daemon start:** the daemon also treats a live socket as "another daemon is running"
  (`tg-daemon.ts`). It can't see a daemon in another container through `/proc`, so it would
  start a second poller and both would get 409s.
- **External daemon:** `server.ts` doesn't start a daemon when `TG_DAEMON_EXTERNAL=1`.

`tests/test_telegram.sh` covers the daemon change. It also showed that the original starts a
second poller next to a live daemon in another container.
