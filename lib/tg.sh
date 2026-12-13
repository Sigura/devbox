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
# TG_VOICE: the weights devbox downloads itself (telegram/scripts/polish/weights.tsv): Whisper, and /po's
# model too when TG_POLISH is on and names neither a folder nor an endpoint.
TG_MODELS_HOME="$HOME/.devbox/tg-models"
tg_own_polish() { [ "$TG_VOICE" = on ] && [ "$TG_POLISH" = on ] && [ -z "$TG_POLISH_MODELS$TG_POLISH_URL" ]; }
tg_polish_dir() {
  if tg_own_polish; then echo "$TG_MODELS_HOME"; return 0; fi
  local d="${TG_POLISH_MODELS/#\~/$HOME}"; [ -n "$d" ] && [ -d "$d" ] && readlink -f "$d"
}
# tg up|restart --polish on|off --voice on|off: saved as devbox up saves them, and used by this run.
tg_opts() {  # tg_opts up|restart [--polish on|off] [--voice on|off]
  local cmd="$1" key v saved=0; shift
  while [ $# -gt 0 ]; do
    case "$1" in --polish) key=TG_POLISH ;; --voice) key=TG_VOICE ;; *) die "tg $cmd [--polish on|off] [--voice on|off]" ;; esac
    v="$(pick_word "$1" "${2:-}" on=on off=off)" || exit 1
    [ "$v" = "${!key}" ] || { conf_put "$key" "$key=$v"; saved=1; }
    shift; [ $# -eq 0 ] || shift
  done
  [ "$saved" = 0 ] || exec "$SELF" tg "$cmd"
}

# Whether the daemon's container was made with this TG_VOICE (one from before the setting has no label).
tg_voice_made() { local l; l="$(label "$TG_NAME" devbox.tg.voice)"; [ "$([ "$l" = on ] && echo on || echo off)" = "$TG_VOICE" ]; }
# The largest card, in MiB, among the GPUs the engine gets (TG_POLISH_GPUS as docker takes it); 0 without one.
tg_card_mb() {
  local cards
  { [ "$1" != none ] && cards="$(nvidia-smi --query-gpu=index,memory.total --format=csv,noheader,nounits 2>/dev/null)"; } || { echo 0; return 0; }
  awk -F'[, ]+' -v pick="$1" '
    BEGIN { gsub(/"/, "", pick); if (sub(/^device=/, "", pick)) { n = split(pick, p, ","); for (i = 1; i <= n; i++) want[p[i]] = 1 } }
    { if ($2 > all) all = $2; if (($1 in want) && $2 > mine) mine = $2 }
    END { print (mine ? mine : all) + 0 }' <<<"$cards"
}
tg_manifest() { echo "${DEVBOX_TG_WEIGHTS:-$DEVBOX_DIR/telegram/scripts/polish/weights.tsv}"; }
tg_weights_name() { awk -v k="$1" -v mb="$2" '$1 == k && $3 <= mb && $3 >= best { best = $3; n = $2 } END { print n }' "$(tg_manifest)"; }
# tg_weights KIND MB: KIND's weights for a machine whose largest card has MB, from the manifest into
# TG_MODELS_HOME. A file of the manifest's size is taken as checked: its SHA-256 was, before it got its name.
tg_weights() {
  local man name kind n repo rev file sum bytes f try
  man="$(tg_manifest)"; name="$(tg_weights_name "$1" "$2")"
  [ -n "$name" ] || die "tg: no $1 weights for this machine in $man"
  while read -r kind n _ repo rev file sum bytes; do
    [ "$kind" = "$1" ] && [ "$n" = "$name" ] || continue
    f="$TG_MODELS_HOME/$name/$file"
    [ ! -f "$f" ] || [ "$(stat -c %s "$f")" != "$bytes" ] || continue
    mkdir -p "$TG_MODELS_HOME/$name"
    [ "$(df -B1 --output=avail "$TG_MODELS_HOME" | tail -1)" -gt "$bytes" ] || die "tg: $name/$file needs $(( (bytes + 1048575) / 1048576 )) MB, more than is free in $TG_MODELS_HOME"
    echo "devbox: tg: downloading $name/$file ($(( (bytes + 1048575) / 1048576 )) MB) from huggingface.co/$repo" >&2
    # Each try is a curl of its own that continues the file: curl's --retry starts a stalled download over.
    for try in 1 2 3 4 5 6; do
      [ ! -f "$f.part" ] || [ "$(stat -c %s "$f.part")" != "$bytes" ] || break
      [ "$try" != 6 ] || die "tg: $name/$file didn't download; devbox tg up continues it"
      [ ! -f "$f.part" ] || [ "$(stat -c %s "$f.part")" -lt "$bytes" ] || rm -f "$f.part"
      curl -fL --speed-limit 10240 --speed-time 30 -C - --progress-bar -o "$f.part" "https://huggingface.co/$repo/resolve/$rev/$file" >&2 || sleep 2
    done
    echo "$sum  $f.part" | sha256sum -c --status - \
      || { rm -f "$f.part"; die "tg: $name/$file: its SHA-256 isn't the one in $man, so it is deleted; devbox tg up downloads it again"; }
    mv "$f.part" "$f"
  done < "$man"
}

# --- devbox-projects: the projects under PROJECTS_ROOT, and devbox up for one -----------------------
# A detached host process (gh-mcp.py serve-projects) per socket folder: one for the daemon (Telegram's
# /projects and /devbox), one per container with PROJECTS_MCP=on. Each folder is mounted into its
# container only, never TG_STATE: every project's container can write there.
projects_dir() { echo "$HOME/.devbox/projects/$1"; }
# PROJECTS_MCP=on, and PROJECTS_MCP_PROJECTS empty or naming this project.
projmcp_on() {
  [ "$PROJECTS_MCP" = on ] || return 1
  [ ${#PROJECTS_MCP_PROJECTS[@]} -gt 0 ] || return 0
  local p; for p in "${PROJECTS_MCP_PROJECTS[@]}"; do [ "$(readlink -f "${p/#\~/$HOME}")" != "$(readlink -f "$PROJECT")" ] || return 0; done
  return 1
}
projects_running() { command -v python3 >/dev/null && python3 -I "$DEVBOX_DIR/gh-mcp.py" ping "$(projects_dir "$1")/sock"; }
projects_up() {  # projects_up NAME [OWN_PROJECT]
  local d root; d="$(projects_dir "$1")"; root="${PROJECTS_ROOT/#\~/$HOME}"
  # Made first: docker would make a missing mount source itself, as root.
  mkdir -p "$d"; chmod 700 "$d"
  command -v python3 >/dev/null || { echo "devbox: devbox-projects needs python3 on the host, so $1 can't list or start projects" >&2; return 0; }
  [ -d "$root" ] || { echo "devbox: PROJECTS_ROOT: no folder $PROJECTS_ROOT, so $1 has no projects to list or start" >&2; return 0; }
  projects_running "$1" && return 0
  # The watchdog and its server end when projects_stop removes the socket's folder.
  (cd "$root" || exit; setsid bash -c 'while [ -d "${1%/*}" ]; do python3 -I "$0" serve-projects --root "$PWD" --sock "$1" --devbox "$2" --own "$3"
    echo "$(date -Is) devbox-projects exited ($?), starting it again"; sleep 2; done' \
    "$DEVBOX_DIR/gh-mcp.py" "$d/sock" "$SELF" "${2:-}" </dev/null >>"$d.log" 2>&1 & echo $! > "$d.pid")
  local _; for _ in $(seq 20); do projects_running "$1" && return 0; sleep 0.1; done
  echo "devbox: devbox-projects didn't start: $d.log" >&2
}
projects_stop() {
  local d p; d="$(projects_dir "$1")"
  p=""; [ ! -f "$d.pid" ] || p="$(cat "$d.pid")"
  if [ -n "$p" ] && grep -qs gh-mcp.py "/proc/$p/cmdline"; then kill -- "-$p"; fi
  rm -rf "$d" "$d.pid"
}

# The single getUpdates poller for this bot. It only needs the bot's state dir (socket, topics,
# access, token) and the daemon script; it reaches nothing but the network allowlist.
tg_up() {
  [ -f "$TG_DAEMON_TS" ] || die "tg: $TG_DAEMON_TS missing — devbox tg setup"
  [ -f "$TG_STATE/.env" ] || die "tg: $TG_STATE/.env missing — devbox tg setup"
  local models gpus mb voice=""; models="$(tg_polish_dir || true)"
  [ "$TG_VOICE" != on ] || voice="$TG_MODELS_HOME"
  [ -z "$TG_POLISH_MODELS" ] || [ -n "$models" ] || echo "devbox: TG_POLISH_MODELS: no folder $TG_POLISH_MODELS, so /po has no engine" >&2
  projects_up "$TG_NAME"
  if docker inspect "$TG_NAME" >/dev/null 2>&1; then
    [ "$(label "$TG_NAME" devbox.tg.admin)" = "$TG_ADMIN" ] && [ -n "$(label "$TG_NAME" devbox.tg.projects)" ] \
      || echo "devbox: $TG_NAME was made before /projects or with another TG_ADMIN: devbox tg restart applies them" >&2
    [ "$(label "$TG_NAME" devbox.tg.polish)" = "$models" ] \
      || echo "devbox: $TG_NAME was made with other /po settings (TG_POLISH_MODELS): devbox tg restart applies them" >&2
    tg_voice_made || echo "devbox: $TG_NAME was made with another TG_VOICE: devbox tg restart applies TG_VOICE=$TG_VOICE" >&2
    [ -z "$models$voice" ] || [ "$(label "$TG_NAME" devbox.tg.cache)" = "$PACKAGE_CACHE" ] \
      || echo "devbox: $TG_NAME was made with another PACKAGE_CACHE: devbox tg restart applies it" >&2
    tg_running || docker start "$TG_NAME" >/dev/null; return 0
  fi
  need_image
  local a=(run -d --init --name "$TG_NAME" --hostname "$TG_NAME" --restart unless-stopped
    --label devbox.tg=1 --label devbox.tg.state="$TG_STATE" --label devbox.tg.polish="$models" --label devbox.tg.voice="$TG_VOICE"
    --security-opt no-new-privileges --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL
    -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)"
    -e TELEGRAM_STATE_DIR="$TG_STATE" -e DEVBOX_HOST="$(hostname)"
    -v "$TG_STATE:$TG_STATE" -v "$HOME/.claude/scripts:$HOME/.claude/scripts:ro"
    --label devbox.tg.cache="$PACKAGE_CACHE"
    --label devbox.tg.admin="$TG_ADMIN" --label devbox.tg.projects=1 -e TG_ADMIN="$TG_ADMIN"
    -e DEVBOX_PROJECTS_SOCK="$(projects_dir "$TG_NAME")/sock" -v "$(projects_dir "$TG_NAME"):$(projects_dir "$TG_NAME")")
  # With the engine the container holds a model: no 512 MB limit (a CPU tier loads it into RAM), the GPUs.
  if [ -n "$models$voice" ]; then
    gpus="$(gpus_value TG_POLISH_GPUS "$TG_POLISH_GPUS")" || exit 1
    if [ -n "$voice" ]; then
      mb="$(tg_card_mb "$gpus")"
      tg_weights voice "$mb"
      ! tg_own_polish || tg_weights polish "$mb"
    fi
    mkdir -p "$TG_POLISH_HOME"; chmod 700 "$TG_POLISH_HOME"
    a+=(--pids-limit 1024)
    [ -z "$models" ] || a+=(-e TG_POLISH_MODELS="$models")
    a+=(-e TG_POLISH_HOME="$TG_POLISH_HOME")
    [ -z "$models" ] || a+=(-v "$models:$models:ro")
    a+=(-v "$TG_POLISH_HOME:$TG_POLISH_HOME")
    [ -z "$voice" ] || a+=(-e TG_VOICE_MODELS="$voice")
    [ -z "$voice" ] || [ "$voice" = "$models" ] || a+=(-v "$voice:$voice:ro")
    cache_args tg
    [ "$gpus" = none ] || a+=(--gpus "$gpus" -e NVIDIA_DRIVER_CAPABILITIES=compute,utility)
  else rm -f "$TG_STATE/polish.sock"; a+=(--memory 512m --pids-limit 256); fi
  # The Telegram containers keep the IP allowlist in proxy mode too (they only need api.telegram.org).
  [ "$FIREWALL" != 0 ] && a+=(--cap-add NET_ADMIN --cap-add NET_RAW -e DEVBOX_FIREWALL=1)
  # The daemon exits after 10 idle minutes; the restart policy brings it back.
  # The engine starts before the bot's token is in the environment, and its failure leaves the daemon running.
  docker "${a[@]}" "$IMAGE" bash -c '[ -z "${TG_POLISH_HOME:-}" ] || bash "$HOME/.claude/scripts/tg-polish.sh" & set -a; . "$TELEGRAM_STATE_DIR/.env"; set +a; exec bun "$HOME/.claude/scripts/tg-daemon.ts"' >/dev/null
  echo "devbox: started $TG_NAME (Telegram daemon for $TG_STATE)"
}
# The engine's env made ahead of the Telegram container's first start (devbox deps install), as tg-polish.sh makes it.
tg_engine_env() {
  need_image
  mkdir -p "$TG_POLISH_HOME"; chmod 700 "$TG_POLISH_HOME"
  [ -f "$TG_POLISH_HOME/environment.yml" ] || cp "$DEVBOX_DIR/telegram/scripts/polish/environment.yml" "$TG_POLISH_HOME/environment.yml"
  local a=(run --rm --init --security-opt no-new-privileges --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL
    -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)"
    -e DEVBOX_CONDA_ROOT="$TG_POLISH_HOME/conda" -e DEVBOX_CONDA_ENV="$TG_POLISH_HOME/env" -e DEVBOX_PROJECT="$TG_POLISH_HOME"
    -v "$TG_POLISH_HOME:$TG_POLISH_HOME")
  cache_args tg
  [ "$FIREWALL" != 0 ] && a+=(--cap-add NET_ADMIN --cap-add NET_RAW -e DEVBOX_FIREWALL=1)
  docker "${a[@]}" "$IMAGE" devbox-conda install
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
    || ! cmp -s "$DEVBOX_DIR/telegram/scripts/telegram-patch/rich.ts" "$HOME/.claude/scripts/telegram-patch/rich.ts" \
    || ! bash "$HOME/.claude/scripts/tg-patch.sh" check 2>/dev/null
}
# A container's private copy of the plugin ($1) gets this checkout's patch when the host's plugin has
# an earlier one of the same plugin version; another version needs the merge of devbox tg install.
tg_patch_copy() {
  local dst="$1" p="$DEVBOX_DIR/telegram/scripts/telegram-patch" v f
  [ -f "$dst/chat-core.ts" ] && tg_behind || return 0
  v="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["plugins"]["telegram@claude-plugins-official"][0]["version"])' \
    "$HOME/.claude/plugins/installed_plugins.json")" || return 0
  [ "$v" = "$(cat "$p/base.version")" ] || return 0
  cp "$p/ours.ts" "$dst/server.ts"
  for f in chat-core.ts opencode.ts rich.ts; do cp "$p/$f" "$dst/$f"; done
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

# `devbox plugin [--global] ARGS`: `claude plugin ARGS` in a one-off container, as tg_setup installs the
# Telegram plugin, since Claude's containers see plugins read-only and the host has no claude. --global
# writes ~/.claude (every container, and the host's Claude); without it the project's own Claude config,
# which only this project's container loads (session.sh). Containers get no ~/.ssh, so GitHub ssh
# sources go over https with the host's gh login, given to this command only.
plugin_cmd() {
  local cfg="$PROJECT/.devbox/claude-plugins"
  [ "${1:-}" != --global ] || { cfg="$HOME/.claude"; shift; }
  need_image; mkdir -p "$cfg"
  local tok="" a=(run --rm -i --init --hostname "$(hostname)"
    --security-opt no-new-privileges --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL
    -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)"
    -e CLAUDE_CONFIG_DIR="$cfg" -e TERM=xterm-256color -v "$cfg:$cfg" -w "$cfg")
  [ -t 0 ] && [ -t 1 ] && a+=(-t)
  [ "$FIREWALL" != 0 ] && a+=(--cap-add NET_ADMIN --cap-add NET_RAW -e DEVBOX_FIREWALL=1)
  if command -v gh >/dev/null && tok="$(gh auth token 2>/dev/null)" && [ -n "$tok" ]; then
    a+=(-e GH_TOKEN -e GIT_CONFIG_COUNT=3
      -e GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf -e GIT_CONFIG_VALUE_0=git@github.com:
      -e GIT_CONFIG_KEY_1=url.https://github.com/.insteadOf -e GIT_CONFIG_VALUE_1=ssh://git@github.com/
      -e GIT_CONFIG_KEY_2=credential.https://github.com.helper
      -e 'GIT_CONFIG_VALUE_2=!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f')
  else
    echo "devbox: plugin: no gh login on the host (gh auth login), so only public GitHub sources over https clone" >&2
  fi
  GH_TOKEN="$tok" docker "${a[@]}" "$IMAGE" claude plugin "$@"
}

# installPath of an installed plugin, from ~/.claude/plugins/installed_plugins.json
plugin_path() {
  local f="$HOME/.claude/plugins/installed_plugins.json"
  [ -f "$f" ] || return 0
  if command -v jq >/dev/null; then jq -r --arg id "$1" '.plugins[$id][0].installPath // empty' "$f"
  else python3 -c 'import json,sys; print((json.load(open(sys.argv[1]))["plugins"].get(sys.argv[2]) or [{}])[0].get("installPath",""))' "$f" "$1"
  fi
}

# /po's engine (TG_POLISH_MODELS) and voice's (TG_VOICE), one process: the folder, the container made with
# the settings, the env and the socket.
tg_polish_check() {
  [ -n "$TG_POLISH_MODELS" ] || [ "$TG_VOICE" = on ] || return 0
  local models what=/po
  models="$(tg_polish_dir || true)"
  [ -z "$TG_POLISH_MODELS" ] || [ -n "$models" ] || { d_fail "/po: TG_POLISH_MODELS: no folder $TG_POLISH_MODELS, so the Telegram container starts without the engine"; [ "$TG_VOICE" = on ] || return 0; }
  [ "$TG_VOICE" != on ] || { what=voice; models="$TG_MODELS_HOME"; }
  if tg_running && [ "$what" = voice ] && ! tg_voice_made; then
    d_note "voice: $TG_NAME was made without it: devbox tg restart downloads the weights and starts the engine with TG_VOICE=on"
  elif tg_running && [ "$what" = /po ] && [ "$(label "$TG_NAME" devbox.tg.polish)" != "$models" ]; then
    d_note "/po: $TG_NAME was made with other /po settings: devbox tg restart applies TG_POLISH_MODELS"
  elif [ -S "$TG_STATE/polish.sock" ]; then d_ok "$what: the engine runs in $TG_NAME (models: $models; loaded on the first ${what/voice/voice message}, freed after an idle hour)"
  elif [ ! -f "$TG_POLISH_HOME/.devbox/conda-env.sha256" ]; then
    d_note "$what: the engine's env isn't in $TG_POLISH_HOME yet: the Telegram container installs it when it starts (3.4 GB on disk; devbox tg logs shows it, or why it failed)"
  elif [ -z "$(tg_env_failed)" ]; then d_note "$what: the engine isn't running in $TG_NAME: devbox tg logs says why (lines of tg-polish); devbox tg restart starts it again"; fi
  tg_env_issues
}
# The files of the engine's env that didn't install: devbox-conda writes their hash as zeros, and its
# install never tries them again while the stamp is there.
tg_env_failed() { sed -n 's/^0\{64\}  //p' "$TG_POLISH_HOME/.devbox/conda-env.sha256" 2>/dev/null | paste -sd' ' -; }
# The engine's env, from files only (devbox up/attach count these): a broken install, an older environment.yml.
tg_env_issues() {
  [ -n "$TG_POLISH_MODELS" ] || [ "$TG_VOICE" = on ] || return 0
  local what=/po failed h; h="$(printf %q "$TG_POLISH_HOME")"
  [ "$TG_VOICE" != on ] || what=voice
  failed="$(tg_env_failed)"
  [ -z "$failed" ] || d_issue fail "$what: the engine's env in $TG_POLISH_HOME didn't install ($failed failed; devbox tg logs shows why), and its install doesn't try again: rm $TG_POLISH_HOME/.devbox/conda-env.sha256, then devbox tg restart makes it again" \
    "rm -f $h/.devbox/conda-env.sha256 && $(printf %q "$SELF") tg restart"
  [ ! -f "$TG_POLISH_HOME/environment.yml" ] || cmp -s "$DEVBOX_DIR/telegram/scripts/polish/environment.yml" "$TG_POLISH_HOME/environment.yml" \
    || d_issue note "$what: the engine's env in $TG_POLISH_HOME was made from an older environment.yml: rm -rf $TG_POLISH_HOME, then devbox tg restart makes it again" \
      "rm -rf $h && $(printf %q "$SELF") tg restart"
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
  # With OpenCode the plugin's server is one of its MCP servers (opencode-config.sh): Claude's switches and channels don't apply.
  if [ "$AGENT" != opencode ]; then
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
    # as a prompt instead (telegram/README.md). Claude's startup lines say so (2.1.316 folds them into
    # "N more notices hidden"), and so does its log of the plugin's MCP server, newest file last.
    if running && { ux "$NAME" tmux capture-pane -p -t claude -S -3000 2>/dev/null | grep -q -- '--channels blocked by org policy' \
      || ux "$NAME" bash -c 'f="$(ls -1 "$1"/*.jsonl 2>/dev/null | tail -1)"; [ -n "$f" ] && grep -q "Channel notifications skipped" "$f"' \
        sh "$HOME/.cache/claude-cli-nodejs/${PROJECT//[^a-zA-Z0-9]/-}/mcp-logs-plugin-telegram-telegram" 2>/dev/null; }; then
      d_note "channels blocked by your organization's policy for the account in $NAME (Claude: \"--channels blocked by org policy\"): Telegram messages are typed into Claude's terminal as prompts instead, and permission prompts are answered there (devbox attach). For channels proper, an Owner of the account's claude.ai organization enables Organization settings → Claude Code → Channels (channelsEnabled), then devbox restart (docs/faq.md: Channels blocked by org policy)"
    fi
  esac
  fi
  if tg_running; then d_ok "daemon container $TG_NAME running"
    # 409s in the daemon's first minute or two are the previous daemon's getUpdates still open at
    # Telegram; past 2 minutes, recent ones mean a second reader of the same bot.
    local up c409 started
    started="$(date -d "$(docker inspect -f '{{.State.StartedAt}}' "$TG_NAME" 2>/dev/null)" +%s 2>/dev/null || date +%s)"
    up=$(( $(date +%s) - started ))
    c409="$(docker logs --since 5m "$TG_NAME" 2>&1 | grep -c 'getUpdates 409' || true)"
    [ "$up" -le 120 ] || [ "${c409:-0}" = 0 ] \
      || d_note "$c409 getUpdates 409s in the last 5 min, daemon up $((up / 60)) min: another program reads this bot (a host Claude with --channels, another machine, another TG_BOT's daemon): docs/faq.md: getUpdates 409"
  else d_note "daemon container not running (devbox up starts it; or devbox tg up)"; fi
  tg_polish_check
  [ $rc -eq 0 ] || echo "Fix: devbox tg setup (re-running is safe, done steps are skipped); more in $DEVBOX_DIR/telegram/README.md#troubleshooting"
  return $rc
}
