# shellcheck shell=bash
# Telegram: the topic daemon container, devbox tg setup and check. Sourced by devbox.

# --- Telegram topic daemon -----------------------------------------------------------------
TG_STATE="$HOME/.claude/channels/telegram${TG_BOT:+-$TG_BOT}"
TG_NAME="devbox-tg${TG_BOT:+-$TG_BOT}"
TG_DAEMON_TS="$HOME/.claude/scripts/tg-daemon.ts"
tg_wanted() { [ "$TG_DAEMON" != off ] && [ -f "$TG_DAEMON_TS" ] && [ -f "$TG_STATE/.env" ]; }
tg_running() { [ "$(docker inspect -f '{{.State.Running}}' "$TG_NAME" 2>/dev/null)" = true ]; }
# TG_POLISH_MODELS: /po's engine runs in the daemon's container (telegram/scripts/tg-polish.sh). Its env
# is kept in TG_POLISH_HOME on the host, made by the container's first start.
TG_POLISH_HOME="$HOME/.devbox/tg-polish"
tg_polish_dir() { local d="${TG_POLISH_MODELS/#\~/$HOME}"; [ -n "$d" ] && [ -d "$d" ] && readlink -f "$d"; }
# tg up|restart --polish on|off: saved as devbox up --polish saves it, and used by this run.
tg_polish_opt() {  # tg_polish_opt up|restart [--polish on|off]
  [ $# -gt 1 ] || return 0
  { [ "$2" = --polish ] && [ $# -le 3 ]; } || die "tg $1 [--polish on|off]"
  local v; v="$(pick_word "$2" "${3:-}" on=on off=off)" || exit 1
  [ "$v" = "$TG_POLISH" ] || { conf_put TG_POLISH "TG_POLISH=$v"; exec "$SELF" tg "$1"; }
}

# The single getUpdates poller for this bot. It only needs the bot's state dir (socket, topics,
# access, token) and the daemon script; it reaches nothing but the network allowlist.
tg_up() {
  [ -f "$TG_DAEMON_TS" ] || die "tg: $TG_DAEMON_TS missing — devbox tg setup"
  [ -f "$TG_STATE/.env" ] || die "tg: $TG_STATE/.env missing — devbox tg setup"
  local models gpus; models="$(tg_polish_dir || true)"
  [ -z "$TG_POLISH_MODELS" ] || [ -n "$models" ] || echo "devbox: TG_POLISH_MODELS: no folder $TG_POLISH_MODELS, so /po has no engine" >&2
  if docker inspect "$TG_NAME" >/dev/null 2>&1; then
    [ "$(label "$TG_NAME" devbox.tg.polish)" = "$models" ] \
      || echo "devbox: $TG_NAME was made with other /po settings (TG_POLISH_MODELS): devbox tg restart applies them" >&2
    tg_running || docker start "$TG_NAME" >/dev/null; return 0
  fi
  need_image
  local a=(run -d --init --name "$TG_NAME" --hostname "$TG_NAME" --restart unless-stopped
    --label devbox.tg=1 --label devbox.tg.state="$TG_STATE" --label devbox.tg.polish="$models"
    --security-opt no-new-privileges --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL
    -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)"
    -e TELEGRAM_STATE_DIR="$TG_STATE"
    -v "$TG_STATE:$TG_STATE" -v "$HOME/.claude/scripts:$HOME/.claude/scripts:ro")
  # With the engine the container holds a model: no 512 MB limit (a CPU tier loads it into RAM), the GPUs.
  if [ -n "$models" ]; then
    gpus="$(gpus_value TG_POLISH_GPUS "$TG_POLISH_GPUS")" || exit 1
    mkdir -p "$TG_POLISH_HOME"; chmod 700 "$TG_POLISH_HOME"
    a+=(--pids-limit 1024 -e TG_POLISH_MODELS="$models" -e TG_POLISH_HOME="$TG_POLISH_HOME"
      -v "$models:$models:ro" -v "$TG_POLISH_HOME:$TG_POLISH_HOME")
    [ "$gpus" = none ] || a+=(--gpus "$gpus" -e NVIDIA_DRIVER_CAPABILITIES=compute,utility)
  else rm -f "$TG_STATE/polish.sock"; a+=(--memory 512m --pids-limit 256); fi
  # The Telegram containers keep the IP allowlist in proxy mode too (they only need api.telegram.org).
  [ "$FIREWALL" != 0 ] && a+=(--cap-add NET_ADMIN --cap-add NET_RAW -e DEVBOX_FIREWALL=1)
  # The daemon exits after 10 idle minutes; the restart policy brings it back.
  # The engine starts before the bot's token is in the environment, and its failure leaves the daemon running.
  docker "${a[@]}" "$IMAGE" bash -c '[ -z "${TG_POLISH_HOME:-}" ] || bash "$HOME/.claude/scripts/tg-polish.sh" & set -a; . "$TELEGRAM_STATE_DIR/.env"; set +a; exec bun "$HOME/.claude/scripts/tg-daemon.ts"' >/dev/null
  echo "devbox: started $TG_NAME (Telegram daemon for $TG_STATE)"
}

# Copies telegram/scripts and telegram/hooks into ~/.claude (a changed file of yours is kept as .bak).
tg_copy() {
  local src="$DEVBOX_DIR/telegram" f dst unmerged
  if unmerged="$(grep -rlE '^(<<<<<<<|>>>>>>>) ' "$src/scripts" "$src/hooks")"; then
    die "tg: merge conflict markers in $(echo "$unmerged" | paste -sd' ' -): nothing was copied. Resolve them, then: devbox tg install"
  fi
  mkdir -p "$HOME/.claude/scripts/telegram-patch" "$HOME/.claude/hooks"
  while read -r f; do
    dst="$HOME/.claude/${f#"$src"/}"
    [ -f "$dst" ] && cmp -s "$f" "$dst" && continue
    if [ -f "$dst" ]; then cp -p "$dst" "$dst.bak" && echo "devbox: tg: kept your $dst as .bak"; fi
    mkdir -p "$(dirname "$dst")"; cp -p "$f" "$dst"
  done < <(find "$src/scripts" "$src/hooks" -type f)
  chmod +x "$HOME/.claude/scripts/tg-claude.sh" "$HOME/.claude/scripts/tg-patch.sh"
}

# After a pull: the new scripts and hooks in ~/.claude, and the new patch in the plugin (containers
# copy the plugin when they are made). Nothing to do without Telegram set up.
tg_update() {
  [ -f "$HOME/.claude/scripts/tg-patch.sh" ] || return 0
  tg_copy
  bash "$HOME/.claude/scripts/tg-patch.sh" apply || echo "devbox: the Telegram patch didn't apply: devbox tg setup" >&2
}
# The Telegram code is behind this checkout: not copied to ~/.claude yet, or not applied to the plugin.
tg_behind() {
  [ -f "$HOME/.claude/scripts/tg-patch.sh" ] && command -v python3 >/dev/null || return 1
  ! cmp -s "$DEVBOX_DIR/telegram/scripts/telegram-patch/ours.ts" "$HOME/.claude/scripts/telegram-patch/ours.ts" \
    || ! cmp -s "$DEVBOX_DIR/telegram/scripts/telegram-patch/chat-core.ts" "$HOME/.claude/scripts/telegram-patch/chat-core.ts" \
    || ! cmp -s "$DEVBOX_DIR/telegram/scripts/telegram-patch/opencode.ts" "$HOME/.claude/scripts/telegram-patch/opencode.ts" \
    || ! bash "$HOME/.claude/scripts/tg-patch.sh" check 2>/dev/null
}

# First run: everything that needs claude, jq or the network runs in a one-off container with
# ~/.claude writable (telegram/tg-setup.sh). The bot must have no other poller meanwhile.
tg_setup() {
  tg_copy
  need_image
  docker rm -f "$TG_NAME" >/dev/null 2>&1 || true
  local a=(run --rm -i --init --name "$TG_NAME-setup" --hostname "$(hostname)"
    --security-opt no-new-privileges --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL
    -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)"
    -e CLAUDE_CONFIG_DIR="$HOME/.claude" -e TELEGRAM_STATE_DIR="$TG_STATE" -e TERM=xterm-256color
    -v "$HOME/.claude:$HOME/.claude")
  [ -t 0 ] && [ -t 1 ] && a+=(-t)
  [ "$FIREWALL" != 0 ] && a+=(--cap-add NET_ADMIN --cap-add NET_RAW -e DEVBOX_FIREWALL=1)
  docker "${a[@]}" "$IMAGE" tg-setup.sh || die "tg: setup did not finish; re-run: devbox tg setup"
  [ "$TG_DAEMON" = off ] || tg_up
}

# installPath of an installed plugin, from ~/.claude/plugins/installed_plugins.json
plugin_path() {
  local f="$HOME/.claude/plugins/installed_plugins.json"
  [ -f "$f" ] || return 0
  if command -v jq >/dev/null; then jq -r --arg id "$1" '.plugins[$id][0].installPath // empty' "$f"
  else python3 -c 'import json,sys; print((json.load(open(sys.argv[1]))["plugins"].get(sys.argv[2]) or [{}])[0].get("installPath",""))' "$f" "$1"
  fi
}

# /po's engine (TG_POLISH_MODELS): the folder, the container made with it, the env and the socket.
tg_polish_check() {
  [ -n "$TG_POLISH_MODELS" ] || return 0
  local models env="$DEVBOX_DIR/telegram/scripts/polish/environment.yml"
  models="$(tg_polish_dir || true)"
  [ -n "$models" ] || { d_fail "/po: TG_POLISH_MODELS: no folder $TG_POLISH_MODELS, so the Telegram container starts without the engine"; return 0; }
  if tg_running && [ "$(label "$TG_NAME" devbox.tg.polish)" != "$models" ]; then
    d_note "/po: $TG_NAME was made with other /po settings: devbox tg restart applies TG_POLISH_MODELS"
  elif [ -S "$TG_STATE/polish.sock" ]; then d_ok "/po: the engine runs in $TG_NAME (models: $models; loaded on the first /po, freed after an idle hour)"
  elif [ ! -f "$TG_POLISH_HOME/.devbox/conda-env.sha256" ]; then
    d_note "/po: the engine's env isn't in $TG_POLISH_HOME yet: the Telegram container installs it when it starts (about 1 GB; devbox tg logs shows it, or why it failed)"
  else d_note "/po: the engine isn't running in $TG_NAME: devbox tg logs says why (lines of tg-polish); devbox tg restart starts it again"; fi
  [ ! -f "$TG_POLISH_HOME/environment.yml" ] || cmp -s "$env" "$TG_POLISH_HOME/environment.yml" \
    || d_note "/po: the engine's env in $TG_POLISH_HOME was made from an older environment.yml: rm -rf $TG_POLISH_HOME, then devbox tg restart makes it again"
}

tg_check() {
  local rc=0 token me n
  echo "Telegram ${TG_BOT:+(TG_BOT=$TG_BOT) }in $TG_STATE:"
  token="$(sed -n 's/^TELEGRAM_BOT_TOKEN=//p' "$TG_STATE/.env" 2>/dev/null | tr -d '"'"'" )"
  if [ -z "$token" ]; then d_fail "token: none in $TG_STATE/.env (devbox tg setup)"; rc=1
  else
    me="$(curl -fsS -m 10 "https://api.telegram.org/bot$token/getMe" 2>/dev/null || true)"
    if [ -z "$me" ]; then d_fail "bot: getMe failed (token or network)"; rc=1
    elif grep -q '"has_topics_enabled":true' <<<"$me"; then d_ok "bot @$(sed -n 's/.*"username":"\([^"]*\)".*/\1/p' <<<"$me"), topics on"
    else d_note "topics are off: the chat goes to the session started last, one conversation. A topic per project: @BotFather → bot settings → enable topics (Threaded Mode)"; fi
  fi
  n="$(tr -d ' \n' < "$TG_STATE/access.json" 2>/dev/null | grep -o '"allowFrom":\[[^]]*\]' | grep -o '"[0-9-]*"' | wc -l)"
  if [ "$n" -gt 0 ]; then d_ok "$n paired chat(s)"; else d_fail "no paired chat: devbox tg setup"; rc=1; fi
  if bash "$HOME/.claude/scripts/tg-patch.sh" check 2>/dev/null; then d_ok "plugin patched"
  else d_fail "plugin not patched: devbox upgrade (or devbox tg setup)"; rc=1; fi
  local f v off=""
  for f in "$HOME/.claude/settings.json" "$PROJECT/.claude/settings.json" "$PROJECT/.claude/settings.local.json"; do
    v="$(json_query '.enabledPlugins["telegram@claude-plugins-official"] | tostring' 2>/dev/null < "$f" || true)"
    [ "$v" != false ] || off="$f"
  done
  if [ -n "$off" ]; then d_fail "plugin turned off in $off (enabledPlugins): set it to true there, then devbox restart"; rc=1
  else d_ok "plugin turned on"; fi
  case "$PROJECT" in "$HOME"|/) ;; *)
    f="$(claude_home)/.claude.json"
    # /mcp's switch-off: "plugin:telegram:telegram" in the project's disabledMcpServers (session.sh undoes it).
    n="$(json_query --arg p "$PROJECT" '[.projects[$p].disabledMcpServers // [] | .[] | select(. == "plugin:telegram:telegram")] | length' 2>/dev/null < "$f" || echo 0)"
    [ "${n:-0}" = 0 ] || d_note "Telegram is switched off for this project in /mcp ($f): the container switches it back on when it starts: devbox restart"
    # Claude Code can refuse --channels for the account's organization: the plugin still connects to
    # the daemon (the session and its topic look fine), and types each message into Claude's terminal
    # as a prompt instead (telegram/README.md). Only Claude's startup lines say so.
    if running && ux "$NAME" tmux capture-pane -p -t claude -S -3000 2>/dev/null | grep -q -- '--channels blocked by org policy'; then
      d_note "channels blocked by your organization's policy for the account in $NAME (Claude: \"--channels blocked by org policy\"): Telegram messages are typed into Claude's terminal as prompts instead, and permission prompts are answered there (devbox attach). For channels proper, an Owner of the account's claude.ai organization enables Organization settings → Claude Code → Channels (channelsEnabled); /status in devbox attach shows Channels: Configured but not active (blocked by org policy), and the account"
    fi
  esac
  if tg_running; then d_ok "daemon container $TG_NAME running"
    # 409s in the daemon's first minute or two are the previous daemon's getUpdates still open at
    # Telegram; past 2 minutes, recent ones mean a second reader of the same bot.
    local up c409
    up=$(( $(date +%s) - $(date -d "$(docker inspect -f '{{.State.StartedAt}}' "$TG_NAME" 2>/dev/null)" +%s 2>/dev/null || date +%s) ))
    c409="$(docker logs --since 5m "$TG_NAME" 2>&1 | grep -c 'getUpdates 409' || true)"
    [ "$up" -le 120 ] || [ "${c409:-0}" = 0 ] \
      || d_note "$c409 getUpdates 409s in the last 5 min, daemon up $((up / 60)) min: another program reads this bot (a host Claude with --channels, another machine, another TG_BOT's daemon): docs/faq.md: getUpdates 409"
  else d_note "daemon container not running (devbox up starts it; or devbox tg up)"; fi
  tg_polish_check
  [ $rc -eq 0 ] || echo "Fix: devbox tg setup (re-running is safe, done steps are skipped); more in $DEVBOX_DIR/telegram/README.md#troubleshooting"
  return $rc
}
