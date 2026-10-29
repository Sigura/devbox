# Telegram, topic mode

One bot for every session. A single daemon (`scripts/tg-daemon.ts`) polls Telegram, which allows
only one poller per token. It opens one DM topic per project directory and routes each topic to
that project's Claude session. The official plugin's `server.ts` is patched
(`scripts/telegram-patch/ours.ts`, kept across plugin updates by `scripts/tg-patch.sh`) to
connect to the daemon, and the hooks in `hooks/telegram_bridge.py` forward tool events and
questions to Telegram.

## One-time setup
**In @BotFather**
1. Send `/newbot`, pick a name and a username ending in `bot`, and copy the token.
2. **Turn on topics** in the bot's settings (Threaded Mode / topics in private chats). This is the
   one setting you can't skip. With topics off, the daemon answers "Topics are off for this bot…"
   and no session receives anything.
   Check: `curl -s https://api.telegram.org/bot<TOKEN>/getMe` shows `"has_topics_enabled": true`.
- You can leave the command menu alone, because the server sets it at start. Privacy mode and group
  settings don't matter, because this is DM only.

**On the host** (not in a container)
1. In claude: `/plugin install telegram@claude-plugins-official`, then `/telegram:configure <token>`.
   This writes `~/.claude/channels/telegram/.env`.
2. `devbox tg install` copies `scripts/` and `hooks/` into `~/.claude` and patches the plugin.
3. Merge [`settings.telegram.json`](settings.telegram.json) into `~/.claude/settings.json`. It
   holds the bridge hooks, the patch-keeping SessionStart hook and the reply permissions.
4. Run `~/.claude/scripts/tg-claude.sh` once, message the bot from your Telegram account, and approve
   the pairing with `/telegram:access`. Only allowlisted DMs get topics.
5. `devbox tg check` checks the token, topics, paired chats, the patch and the daemon.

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
