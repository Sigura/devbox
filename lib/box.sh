# shellcheck shell=bash
# The project's container: its docker run arguments, Claude home and login, approvals, dotfiles, up. Sourced by devbox.

exists()  { docker inspect "$NAME" >/dev/null 2>&1; }
running() { [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = true ]; }
# Your home (or /) is never a project: from there, devbox attach would start a container
# with all of ~ mounted read-write. A new VS Code or ssh terminal opens in ~, so this is easy to hit.
in_project() {
  case "$PROJECT" in "$HOME"|/) die "$PROJECT is not a project folder: cd to the project first (cd ~/<project>); devbox ls lists the containers and their folders" ;; esac
}
# Docker can call a container running after its first process is gone: the container is exiting (a
# process in it is slow to die, so docker hasn't recorded the exit yet), or the daemon missed the exit
# (docker or containerd restarted under it). Nothing enters it then: every docker exec prints "OCI
# runtime exec failed: … failed to open /proc/PID/ns/ipc: No such file or directory" (on stdout, exit
# 126), or "cannot exec in a stopped container" once that process is a zombie. Only these count: an
# exec that fails otherwise (the pids limit) leaves a container that is alive.
ghost() {
  running || return 1
  local out; out="$(docker exec "$NAME" true 2>&1)" && return 1
  [[ $out == *"OCI runtime exec failed"*/proc/*/ns/* || $out == *"cannot exec in a stopped"* ]]
}
# up: a ghost gets a moment for docker to record its exit, and is then started as any stopped
# container; one docker still calls running after that is made again (sets up's resume).
# DEVBOX_GHOST_WAIT: tests.
ghost_clear() {
  ghost || return 0
  local i w="${DEVBOX_GHOST_WAIT:-20}"
  echo "devbox: docker calls $NAME running, but its processes are gone (docker exec: OCI runtime exec failed): waiting up to $w s for docker to record that it stopped" >&2
  for ((i = 0; i < w; i++)); do
    sleep 1
    ghost && continue
    running || echo "devbox: $NAME stopped ($(docker inspect -f 'exit code {{.State.ExitCode}}{{if .State.OOMKilled}}, out of memory{{end}}' "$NAME" 2>/dev/null || echo "docker has no record of it")): starting it again" >&2
    return 0
  done
  echo "devbox: docker still calls $NAME running: making it again (Claude continues)" >&2
  docker rm -f "$NAME" >/dev/null \
    || die "docker can't remove $NAME (above): its processes may still be exiting, so try again in a minute; if it stays, sudo systemctl restart docker, then devbox ${SESSION:+-s $SESSION }up"
  resume="${RESUME:---continue}"
}
# sh, run, install and ide sync start a stopped or missing container without its agent: while this file
# is there, session.sh waits in window 0 instead of starting Claude or OpenCode. attach and up remove
# it; restart leaves it, so the new container has the agent only if the old one had.
agent_hold() { echo "$PROJECT/.devbox/agent-hold-$NAME"; }
hold_note() {
  [ ! -e "$(agent_hold)" ] || echo "devbox: $NAME runs without $AGENT (started for sh, run or install): devbox ${SESSION:+-s $SESSION }attach or up starts it" >&2
}
need() {   # attach, sh, run…: a stopped or missing container is started first; attach's options are up's
  in_project
  if [ $# -gt 0 ]; then "$SELF" ${SESSION:+-s "$SESSION"} up "$@" >&2 || exit 1; return 0; fi
  local hold=1   # a ghost made again keeps its agent as it was, like restart
  if running; then ghost || return 0   # up waits for a ghost, or makes it again
  else
    echo "devbox: $NAME is not running; starting it" >&2
    if [ "$cmd" = attach ]; then hold=""; else mkdir -p "$PROJECT/.devbox"; : > "$(agent_hold)"; fi
  fi
  DEVBOX_HOLD="$hold" "$SELF" ${SESSION:+-s "$SESSION"} up >&2 || exit 1
}
# Without a prefix the name can clash (a "postgres" folder, two clones of ml2cv): never touch a
# container that isn't this project's devbox.
mine() {
  exists || return 0
  local owner; owner="$(docker inspect -f '{{index .Config.Labels "devbox.project"}}' "$NAME")"
  [ "$owner" = "$PROJECT" ] || die "container '$NAME' belongs to ${owner:-something that is not a devbox}; set CONTAINER_NAME in $PROJECT/.devbox.conf or use -s NAME"
}

# Where Claude keeps history, sessions and login inside the container.
claude_home() {
  case "$CLAUDE_HOME" in
    host)      echo "$HOME/.claude" ;;
    devbox)    echo "$HOME/.claude-devbox/shared" ;;
    container) echo "$HOME/.claude-devbox/$NAME" ;;
    *) die "CLAUDE_HOME must be devbox, container or host" ;;
  esac
}

# ~/.claude as the project is Claude's home itself: mounted once, as CLAUDE_HOME=host mounts it, so
# PROTECT_HOST keeps settings, hooks, scripts and plugins read-only. Called again before the mounts
# because the first-run menus set CLAUDE_HOME after the settings are read.
claude_project() { [ ! "$PROJECT" -ef "$HOME/.claude" ] || CLAUDE_HOME=host; }

# Appends the ~/.claude mounts to a: the Claude home, plus (outside host mode) what stays shared with
# the host: settings, your CLAUDE.md, hooks, scripts, plugins, agents, commands, skills (read-only
# with PROTECT_HOST, since the host runs them) and the Telegram state (writable, see tg_state_mounts).
claude_mounts() {
  local ch item ro
  claude_project
  ch="$(claude_home)"; mkdir -p "$ch" "$HOME/.claude"
  [ "$ch" = "$PROJECT" ] || a+=(-v "$ch:$HOME/.claude")
  if [ "$CLAUDE_HOME" = host ]; then
    [ "$PROTECT_HOST" = 1 ] || return 0
    tg_state_mounts
    for item in settings.json hooks scripts; do
      [ -e "$HOME/.claude/$item" ] && a+=(-v "$HOME/.claude/$item:$HOME/.claude/$item:ro")
    done
  else
    [ -f "$ch/.claude.json" ] || echo '{"hasCompletedOnboarding": true}' > "$ch/.claude.json"
    mkdir -p "$HOME/.claude/channels"; a+=(-v "$HOME/.claude/channels:$HOME/.claude/channels")
    [ "$PROTECT_HOST" = 1 ] && tg_state_mounts
    for item in settings.json CLAUDE.md hooks scripts agents commands skills output-styles; do
      ro=""; [ "$PROTECT_HOST" = 1 ] && ro=":ro"
      [ -e "$HOME/.claude/$item" ] && a+=(-v "$HOME/.claude/$item:$HOME/.claude/$item$ro")
    done
    if [ -f "$CLAUDE_LOGIN_ENV" ]; then a+=(--env-file "$CLAUDE_LOGIN_ENV"); else claude_seed "$ch"; fi
  fi
  [ -d "$HOME/.claude/plugins" ] || return 0
  if [ "$PROTECT_HOST" = 1 ] && [ "$PROTECT_PLUGINS" = 1 ]; then
    a+=(-v "$HOME/.claude/plugins:$HOME/.claude/plugins:ro")
    # Plugins whose start writes their own dir (`bun install`) get a fresh private copy, so
    # nothing a container writes reaches the plugin code the host runs.
    local id src dst
    for id in $PLUGINS_RW; do
      src="$(plugin_path "$id")"; [ -n "$src" ] && [ -d "$src" ] || continue
      dst="$HOME/.devbox/plugins/$NAME/${id%%@*}"
      rm -rf "$dst"; mkdir -p "$(dirname "$dst")"; cp -a "$src" "$dst"
      [ "$id" != telegram@claude-plugins-official ] || tg_patch_copy "$dst"
      a+=(-v "$dst:$src")
    done
  elif [ "$CLAUDE_HOME" != host ]; then
    a+=(-v "$HOME/.claude/plugins:$HOME/.claude/plugins")
  fi
}

# Each bot's state stays writable (sockets, bridge files, inbox), but its allowlist (access.json,
# which the daemon checks for every project) and token (.env) are read-only, and the folder itself
# is a mount point, so the container can't move it aside and leave a forged one in its place. Pairing
# therefore happens in devbox tg setup, not from Telegram. A missing allowlist is made first, empty.
tg_state_mounts() {
  local d f
  for d in "$HOME"/.claude/channels/telegram*/; do
    d="${d%/}"; [ -f "$d/.env" ] || continue
    [ -e "$d/access.json" ] || (umask 077; echo '{"dmPolicy":"pairing","allowFrom":[],"groups":{},"pending":{}}' > "$d/access.json")
    a+=(-v "$d:$d")
    for f in .env access.json; do a+=(-v "$d/$f:$d/$f:ro"); done
  done
}

# A Claude home without a login starts from a copy of the host's. It only fills a missing file, so a
# /login made in the container later stays. Nothing is written to the host.
claude_seed() {
  local src="$HOME/.claude/.credentials.json"
  [ "$AGENT" = claude ] && [ ! -s "$1/.credentials.json" ] && [ -s "$src" ] || return 0
  install -m 600 "$src" "$1/.credentials.json"
  echo "devbox: copied the host's Claude login into $1; a /login in the container replaces only that copy" >&2
}
claude_login_from_host() {
  local src="$HOME/.claude/.credentials.json" ch
  [ "$CLAUDE_HOME" != host ] || die "login --from-host: CLAUDE_HOME=host already uses ~/.claude"
  [ -s "$src" ] || die "login --from-host: no Claude login on the host ($src): /login in devbox attach instead"
  ch="$(claude_home)"; mkdir -p "$ch"
  install -m 600 "$src" "$ch/.credentials.json"
  echo "devbox: copied the host's Claude login into $ch; running containers use it after devbox restart" >&2
  [ ! -f "$CLAUDE_LOGIN_ENV" ] || echo "devbox: the devbox login token ($CLAUDE_LOGIN_ENV) still wins over it: rm it to use this login" >&2
}

# Signs the containers' Claude home in (what /login in devbox attach does) in a one-off container, so
# the account can differ from the host's and Telegram channels work from the first start (a
# setup-token token keeps them off). claude_seed only fills a missing login, so this one stays.
claude_account_login() {
  local ch
  [ "$CLAUDE_HOME" != host ] || die "login --account: CLAUDE_HOME=host shares ~/.claude: /login on the host"
  need_image
  ch="$(claude_home)"; mkdir -p "$ch"
  [ -f "$ch/.claude.json" ] || echo '{"hasCompletedOnboarding": true}' > "$ch/.claude.json"
  echo "devbox: claude auth login opens a login link: sign in with the account the containers should use (with Telegram, one whose organization allows channels)" >&2
  if docker run --rm -it --init --security-opt no-new-privileges --cap-drop ALL \
      --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL \
      -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)" \
      -e CLAUDE_CONFIG_DIR="$HOME/.claude" -v "$ch:$HOME/.claude" \
      "$IMAGE" bash -c 'claude auth login --claudeai && claude auth status --text'; then
    echo "devbox: logged in $ch; running containers use it after devbox restart" >&2
  else
    echo "devbox: not logged in; /login in devbox attach instead (or devbox login --account again)" >&2
  fi
  [ ! -f "$CLAUDE_LOGIN_ENV" ] || echo "devbox: the devbox login token ($CLAUDE_LOGIN_ENV) still wins over it: rm it to use this login" >&2
}

# Long-lived login for containers (CLAUDE_HOME devbox/container): `claude setup-token` in a one-off
# container, then the token goes to $CLAUDE_LOGIN_ENV (mode 600), passed to every container.
claude_login() {
  need_image
  echo "devbox: claude setup-token opens a login link; copy the token it prints at the end." >&2
  docker run --rm -it --init --security-opt no-new-privileges --cap-drop ALL \
    --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL \
    -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)" \
    "$IMAGE" claude setup-token || true
  local tok; read -r -s -p "  Paste the token (Enter to skip): " tok; echo >&2
  [ -n "$tok" ] || { echo "devbox: no token saved; log in inside the container on first attach" >&2; return 0; }
  mkdir -p "$(dirname "$CLAUDE_LOGIN_ENV")"
  (umask 077; printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "$tok" > "$CLAUDE_LOGIN_ENV")
  echo "devbox: saved $CLAUDE_LOGIN_ENV; containers pick it up on the next devbox up/restart" >&2
}

# After an NVIDIA driver update without a reboot the new libraries meet the old, still loaded kernel
# module: nvidia-smi on the host and every --gpus container start fail with "version mismatch".
# Containers then start without GPUs instead of not at all.
gpu_broken() { [[ $(nvidia-smi -L 2>&1) == *"version mismatch"* ]]; }
gpu_mismatch() {  # gpu_mismatch WHAT_NOW
  local out lib="" mod="" v=/proc/driver/nvidia/version
  out="$(nvidia-smi 2>&1)" || lib="$(sed -n 's/^NVML library version: //p' <<<"$out")"
  [ ! -r $v ] || mod="$(sed -n 's/.*Kernel Module  *\([0-9][0-9.]*\).*/\1/p' $v)"
  echo "NVIDIA driver/library version mismatch (libraries ${lib:-newer}, loaded kernel module ${mod:-older}): the driver was updated and this machine not rebooted since, $1. Reboot this machine (nvidia-smi works again after it); GPUS=none in .devbox.conf stops this warning"
}
# docker run -d of up, job and serve. A container that failed to start is removed (devbox up would
# otherwise only try it again).
# Docker refuses two mounts at one path (Duplicate mount point): a folder named twice in the
# settings, or one that devbox mounts by itself. One -v stays in a, where the first was and with its
# source, and it is writable when any of them was. Paths inside one another are not duplicates.
mounts_once() {
  local -A at=(); local -a out=(); local i dst mode first
  for ((i = 0; i < ${#a[@]}; i++)); do
    if [ "${a[i]}" != -v ] || ((i + 1 == ${#a[@]})); then out+=("${a[i]}"); continue; fi
    i=$((i + 1)); IFS=: read -r _ dst mode <<<"${a[i]}"
    first="${at[$dst]:-}"
    if [ -n "$first" ]; then
      [ "$mode" = ro ] || out[first]="${out[first]%:ro}"
      continue
    fi
    out+=(-v "${a[i]}"); at[$dst]=$((${#out[@]} - 1))
  done
  a=("${out[@]}")
}

run_box() {  # run_box NAME docker-run-args...
  local -a a=("${@:2}"); mounts_once
  local err; err="$(docker "${a[@]}" 2>&1 >/dev/null)" && return 0
  echo "$err" >&2
  ! docker inspect "$1" >/dev/null 2>&1 || docker rm -f "$1" >/dev/null
  [[ $err != *"not a shared or slave mount"* ]] || die "the live mounts (/mnt/devbox) need a shared mount: $PROPAGATION_FIX"
  exit 1
}

# Appends to the caller's a the docker run args every container of this project shares (Claude's,
# jobs, services): your user, the project and data at the same paths, conda, GPU, limits, firewall,
# secrets. $1 = claude | job (conda read-only); $2 = the container's name, which is also its identity
# at the proxy.
# A folder of RO_MOUNTS/RW_MOUNTS that isn't there (a disk that's away): Claude's container starts without it,
# a job or a service stops, since a full run without its data is wasted.
mount_there() {  # mount_there KIND DIR
  [ -e "$2" ] && return 0
  [ "$1" = claude ] || die "missing $2"
  echo "devbox: warning: no $2 (RO_MOUNTS/RW_MOUNTS in .devbox.conf): not mounted; devbox restart once it is there" >&2
  return 1
}
# The live mounts (devbox mount) whose bind under LIVE_DIR is still there, "MODE SRC" each: Claude's container
# gets them at their own path when it is made, so a restart keeps them where devbox mount put them.
live_mounts() {
  local f b mode src
  for f in "$LIVE_DIR"/.*.mount; do
    [ -f "$f" ] || continue
    b="${f##*/.}"; b="${b%.mount}"; read -r mode src < "$f" || continue
    mountpoint -q "$LIVE_DIR/$b" 2>/dev/null && [ -d "$src" ] && printf '%s %s\n' "$mode" "$src"
  done
}
# A folder RO_MOUNTS has that devbox mount made writable: rw in the container made next.
live_rw() { live_mounts | grep -qxF "rw ${1%/}"; }
# Live mounts Claude's container doesn't have at their own path (mounted while it was stopped).
live_missing() {
  local mode src have
  have="$(docker inspect -f '{{range .Mounts}}{{println .Destination}}{{end}}' "$NAME")"
  while read -r mode src; do
    [ "$src" = "$PROJECT" ] || in_mounts "$src" || grep -qxF "$src" <<<"$have" || return 0
  done < <(live_mounts)
  return 1
}
box_args() {
  local kind="$1" m
  a+=(--init --label devbox.project="$PROJECT"
    --security-opt no-new-privileges --cap-drop ALL --pids-limit 8192 --shm-size "$SHM_SIZE"
    -w "$PROJECT" -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)"
    --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL -e TERM=xterm-256color -e TZ="$(cat /etc/timezone 2>/dev/null || echo UTC)"
    -e DEVBOX_PROJECT="$PROJECT"
    -v "$PROJECT:$PROJECT")
  android_args "$kind" "$2"
  home_mount cache "$HOME/.cache"
  [ "$kind" = claude ] && cache_writable || a+=(-e CONDA_PKGS_DIRS="$HOME/.cache/conda/pkgs")
  case "$FIREWALL" in
    1)     a+=(--cap-add NET_ADMIN --cap-add NET_RAW -e DEVBOX_FIREWALL=1 -e DEVBOX_ALLOW_DOMAINS="$ALLOW_DOMAINS") ;;
    proxy) proxy_up; a+=(--cap-add NET_ADMIN --cap-add NET_RAW -e DEVBOX_FIREWALL=proxy); proxy_client "$2" ;;
  esac
  if conda_on; then
    a+=(-e DEVBOX_CONDA_ROOT="$CONDA_ROOT" -e DEVBOX_CONDA_ENV="$(conda_env)" -e DEVBOX_CONDA_VOL="$(conda_vol)")
    if [ "$kind" = claude ]; then vol_make "$(conda_vol)" "$PROJECT"; a+=(-v "$(conda_vol):$CONDA_ROOT")
    else a+=(-v "$(conda_vol):$CONDA_ROOT:ro"); fi
  fi
  if [ "$GPUS" != none ] && gpu_broken; then
    local again="devbox ${SESSION:+-s $SESSION }restart after the reboot gives them"; [ "$1" = claude ] || again="start it again after the reboot for them"
    echo "devbox: warning: GPUs: $(gpu_mismatch "so $2 starts without GPUs ($again)")" >&2
    a+=(--label devbox.gpus-skipped=1)
  elif [ "$GPUS" != none ]; then a+=(--gpus "$GPUS" -e NVIDIA_DRIVER_CAPABILITIES="$NVIDIA_CAPS"); fi
  [ -n "$MEMORY" ] && a+=(--memory "$MEMORY")
  [ -n "$CPUS" ] && a+=(--cpus "$CPUS")
  # Docker gives added capabilities to root only; DEVBOX_CAPS tells the entrypoint to hand them on.
  local c caps=""
  for c in ${CAP_ADD[@]+"${CAP_ADD[@]}"}; do a+=(--cap-add "$c"); caps+="${caps:+,}${c,,}"; done
  [ -z "$caps" ] || a+=(-e DEVBOX_CAPS="$caps")
  [ "$MEMLOCK" != unlimited ] || a+=(--ulimit memlock=-1:-1)
  [ -n "$ENV_FILE" ] && a+=(--env-file "$ENV_FILE")
  # Your git identity (name, email) from either place git reads it.
  for m in "$HOME/.gitconfig" "$HOME/.config/git/config"; do [ -f "$m" ] && a+=(-v "$m:$m:ro"); done
  # Signing keys never enter a container; GIT_SIGNING=off turns signing off there (git's env config).
  [ "$GIT_SIGNING" = off ] && a+=(-e GIT_CONFIG_COUNT=2 -e GIT_CONFIG_KEY_0=commit.gpgsign -e GIT_CONFIG_VALUE_0=false
    -e GIT_CONFIG_KEY_1=tag.gpgSign -e GIT_CONFIG_VALUE_1=false)
  for m in "${RO_MOUNTS[@]}"; do
    if [ "$kind" = claude ] && live_rw "$m"; then a+=(-v "$m:$m"); else mount_there "$kind" "$m" && a+=(-v "$m:$m:ro"); fi
  done
  for m in "${RW_MOUNTS[@]}"; do mount_there "$kind" "$m" && a+=(-v "$m:$m"); done
  if [ "$kind" = claude ]; then
    local mode src
    while read -r mode src; do
      [ "$src" = "$PROJECT" ] || in_mounts "$src" || a+=(-v "$src:$src$([ "$mode" = rw ] || echo :ro)")
    done < <(live_mounts)
  fi
  cache_args "$kind"
  if [ "$PROTECT_HOST" = 1 ]; then
    # Files the container could edit that later execute on the host outside the sandbox. devbox
    # sources .devbox.conf, so it must exist before the mount, or the container could create it.
    [ -e "$PROJECT/.devbox.conf" ] || { echo "# devbox settings for this project: devbox init" > "$PROJECT/.devbox.conf"; conf_exclude; }
    for m in "$PROJECT/.git/hooks" "$PROJECT/.git/config" "$PROJECT/.devbox.conf"; do
      [ -e "$m" ] && a+=(-v "$m:$m:ro")
    done
  fi
  return 0
}

# Bypass mode from CLAUDE_ARGS, and what answers the prompts Claude Code still shows (APPROVALS).
bypass() { [[ " $CLAUDE_ARGS " == *" --dangerously-skip-permissions "* || " $CLAUDE_ARGS " == *bypassPermissions* ]]; }
approvals() {
  if [ "$APPROVALS" != auto ]; then echo "$APPROVALS"; elif bypass; then echo allow; else echo ask; fi
}
# The settings files Claude's container loads, for `devbox approvals`.
claude_settings_files() {
  echo "$HOME/.claude/settings.json"
  echo "$PROJECT/.claude/settings.json"
  echo "$PROJECT/.claude/settings.local.json"
}
# devbox-approve.py with the host's python3, else in the image (read-only mounts of what it reads).
approve_py() {
  if command -v python3 >/dev/null; then
    DEVBOX_PROJECT="$PROJECT" python3 -I "$DEVBOX_DIR/devbox-approve.py" "$@"
  else
    local m=() f; for f in "$HOME/.claude" "$(claude_home)"; do [ -e "$f" ] && m+=(-v "$f:$f:ro"); done
    docker run --rm --entrypoint python3 -e DEVBOX_PROJECT="$PROJECT" -e HOME="$HOME" -v "$PROJECT:$PROJECT:ro" "${m[@]}" "$IMAGE" \
      -I /usr/local/bin/devbox-approve "$@"
  fi
}
# LLM_URL: Claude Code talks to that endpoint instead of Anthropic. Its host is resolved here, on the
# host (proxy-mode containers have no DNS), pinned with --add-host, and the firewall lets that one
# address and port through directly: the proxy only does 80/443, and the endpoint is often plain HTTP.
# AGENT=opencode: what it needs besides the model. Its logins and sessions stay per container, at the
# same path inside and out, wherever anything in the container runs it (XDG_DATA_HOME).
# Containers keep their own login apart from the host's (CLAUDE_HOME): say so before Claude asks.
login_note() {
  [ "$AGENT" = claude ] && [ -z "$LLM_URL" ] && [ "$CLAUDE_HOME" != host ] || return 0
  [ ! -s "$(claude_home)/.credentials.json" ] && [ ! -f "$CLAUDE_LOGIN_ENV" ] || return 0
  ! { [ -n "$ENV_FILE" ] && grep -qs '^ANTHROPIC_API_KEY=.' "$ENV_FILE"; } || return 0
  if [ "$CLAUDE_HOME" = container ]; then
    echo "devbox: Claude will ask for /login: CLAUDE_HOME=container keeps one login per container, apart from the host's. To log in once for all: devbox up --claude-home shared" >&2
  else
    echo "devbox: Claude will ask for /login, once for all containers: they keep their login apart from the host's (--claude-home host shares it)" >&2
  fi
}
agent_of() {
  local v; v="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null | sed -n 's/^DEVBOX_AGENT=//p')"
  echo "${v:-claude}"
}
agent_args() {
  a+=(-e DEVBOX_AGENT="$AGENT")
  [ "$AGENT" = opencode ] || return 0
  local d="$HOME/.devbox/opencode/$NAME"
  mkdir -p "$d"; chmod 700 "$d"
  a+=(-e XDG_DATA_HOME="$d" -v "$d:$d")
}
# Shell history of the project's containers (all its sessions), apart from the host's: session.sh
# links ~/.bash_history, ~/.zsh_history and fish's and atuin's history folders into it.
history_args() {
  local d
  d="$HOME/.devbox/history/$(printf '%s' "${CONTAINER_NAME:-$(basename "$PROJECT")}" | tr -c 'a-zA-Z0-9_.-' '-')"
  mkdir -p "$d"; chmod 700 "$d"
  a+=(-e DEVBOX_HISTORY="$d" -v "$d:$d")
}
net_gateway() { docker network inspect "$1" -f '{{(index .IPAM.Config 0).Gateway}}' 2>/dev/null || true; }
# A hosted API (https on 443 at an internet name, e.g. api.deepseek.com) prints its host: it goes into
# ALLOW_DOMAINS like any other site, so the proxy resolves it per request. A pinned address would break
# when its CDN moves; an address, llm-local or a LAN name (no dot) is pinned by llm_endpoint instead.
llm_hosted() {
  local re='^https://([^/:]+)(:443)?(/.*)?$' h
  [[ $1 =~ $re ]] || return 1
  h="${BASH_REMATCH[1]}"
  [[ $h == *.* ]] && [[ ! $h =~ ^[0-9.]+$ ]] || return 1
  echo "$h"
}
# Before box_args, which hands ALLOW_DOMAINS to the firewall and the proxy.
llm_domains() {
  local u h s
  local urls=("$LLM_URL" "$TG_POLISH_URL")
  [ -z "$LLM_PROVIDER" ] || for s in ${LLM_SERVERS[@]+"${LLM_SERVERS[@]}"}; do read -r _ u _ <<<"$s"; urls+=("$u"); done
  for u in "${urls[@]}"; do
    h="$(llm_hosted "$u")" || continue
    [[ " $ALLOW_DOMAINS " == *" $h "* ]] || ALLOW_DOMAINS+="${ALLOW_DOMAINS:+ }$h"
  done
}
# llm_endpoint URL SETTING: pins the URL's host in the container and adds its address:port to
# llm_args' allow list. llm-local and host.docker.internal are this machine at the gateway of the
# container's own network, where devbox serve --shared publishes. Not Docker's host-gateway: that is
# the bridge's, which the firewall of a container on devbox-net (FIREWALL=proxy) doesn't let through.
llm_endpoint() {
  ! llm_hosted "$1" >/dev/null || return 0
  local re='^(https?)://([^/:]+)(:([0-9]+))?(/.*)?$'   # in a variable: extglob would read ?( as a pattern
  [[ $1 =~ $re ]] || die "$2 must be http(s)://HOST[:PORT][/PATH], got: $1"
  local scheme="${BASH_REMATCH[1]}" host="${BASH_REMATCH[2]}" port="${BASH_REMATCH[4]}" ip pin=""
  port="${port:-$([ "$scheme" = https ] && echo 443 || echo 80)}"
  if [ "$host" = host.docker.internal ] || [ "$host" = llm-local ]; then
    ip="$(net_gateway "$([ "$FIREWALL" = proxy ] && echo "$PROXY_NET" || echo bridge)")"
    pin="$host:$ip"
  elif [[ $host =~ ^[0-9.]+$ ]]; then ip="$host"
  else
    ip="$(getent ahostsv4 "$host" 2>/dev/null | awk 'NR == 1 {print $1}')" || ip=""   # unresolved: said below
    pin="$host:$ip"
  fi
  if [ -z "$ip" ]; then
    offline || die "$2: can't resolve $host on this machine"
    warn "offline: $2: can't resolve $host, so the container can't reach it; devbox restart once the network is back"
    return 0
  fi
  [ -z "$pin" ] || [[ ",$hosts," == *",$host,"* ]] || a+=(--add-host "$pin")
  [[ ",$hosts," == *",$host,"* ]] || hosts+=",$host"
  allow+="${allow:+ }$ip:$port"
}
# LLM_PROVIDER: each server of LLM_SERVERS let through the firewall, its key file mounted read-only
# at its own path (OpenCode reads it there: never in the environment), and the list for
# opencode-config.sh as words "ID|URL|KEYFILE|CTX|OUT" (- for none). Tools and services get each server
# as LLM_SERVER_<ID>_URL and _KEY (the key file's path), ID in capitals with _ for other characters.
llm_servers() {
  local s id url rest kv key ctx out lines="" ids=" " m v vars=" "
  [ ${#LLM_SERVERS[@]} -gt 0 ] || die "LLM_PROVIDER=$LLM_PROVIDER: no LLM_SERVERS in $LLM_DIR/$LLM_PROVIDER.conf"
  for s in "${LLM_SERVERS[@]}"; do
    read -r id url rest <<<"$s"
    [[ $id =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] && [ -n "$url" ] || die "LLM_SERVERS: 'ID URL [key=FILE] [ctx=N] [out=N]', got: $s"
    key=- ctx=- out=-
    for kv in $rest; do
      case "$kv" in
        key=?*) key="${kv#key=}"; key="${key/#\~/$HOME}" ;;
        ctx=+([0-9])) ctx="${kv#ctx=}" ;;
        out=+([0-9])) out="${kv#out=}" ;;
        *) die "LLM_SERVERS ($id): unknown '$kv' (key=FILE ctx=TOKENS out=TOKENS)" ;;
      esac
    done
    if [ "$key" != - ]; then
      [ -f "$key" ] || die "LLM_SERVERS ($id): no key file $key"
      a+=(-v "$key:$key:ro")
    fi
    llm_endpoint "$url" "LLM_SERVERS ($id)"
    [[ "$url$key" != *[\|[:space:]]* ]] || die "LLM_SERVERS ($id): no spaces or | in the URL and the key file's path"
    lines+="${lines:+ }$id|$url|$key|$ctx|$out"; ids+="$id "
    v="${id^^}"; v="LLM_SERVER_${v//[^A-Z0-9]/_}"
    [[ $vars != *" $v "* ]] || die "LLM_SERVERS ($id): another server's ID gives the same variable, ${v}_URL: rename one"
    vars+="$v "; a+=(-e "${v}_URL=$url")
    [ "$key" = - ] || a+=(-e "${v}_KEY=$key")
  done
  for m in "$LLM_MODEL" "$LLM_SMALL_MODEL" "$LLM_REVIEWER" "${LLM_AGENTS[@]#*=}"; do
    [ -z "$m" ] || [[ $ids == *" $m "* ]] || die "LLM_PROVIDER=$LLM_PROVIDER has no server '$m' (LLM_MODEL, LLM_SMALL_MODEL, LLM_REVIEWER, LLM_AGENTS); it has:$ids"
  done
  a+=(-e DEVBOX_LLM_SERVERS="$lines" -e DEVBOX_LLM_AGENTS="${LLM_AGENTS[*]}" --label devbox.llm="$LLM_PROVIDER")
}
# The provider's folders, read-only at their own paths: LLM_CONFIG_DIR is OpenCode's config folder
# (OPENCODE_CONFIG_CONTENT still wins over its opencode.json, key by key), LLM_TOOLS_DIR goes on PATH (profile.sh).
llm_dirs() {
  local k d
  for k in LLM_CONFIG_DIR LLM_TOOLS_DIR; do
    d="${!k/#\~/$HOME}"; [ -n "$d" ] || continue
    [[ $d == /* ]] && [ -d "$d" ] || die "$k ($LLM_DIR/$LLM_PROVIDER.conf): no folder $d"
    [[ $d != *:* ]] || die "$k: no : in the folder's path, got: $d"
    a+=(-v "$d:$d:ro")
    if [ "$k" = LLM_TOOLS_DIR ]; then a+=(-e DEVBOX_LLM_TOOLS="$d"); continue; fi
    ! { [ -n "$ENV_FILE" ] && grep -qs '^OPENCODE_CONFIG_DIR=' "$ENV_FILE"; } \
      || die "LLM_CONFIG_DIR (LLM_PROVIDER=$LLM_PROVIDER) and OPENCODE_CONFIG_DIR in $ENV_FILE are both set: OpenCode reads one config folder; remove one"
    a+=(-e OPENCODE_CONFIG_DIR="$d")
  done
}
llm_args() {
  local allow="" hosts=""
  [ "$AGENT" != opencode ] || a+=(-e DEVBOX_LLM_MODEL="$LLM_MODEL" -e DEVBOX_LLM_SMALL_MODEL="$LLM_SMALL_MODEL"
    -e DEVBOX_OPENCODE_GATE="$OPENCODE_GATE" -e DEVBOX_LLM_REVIEWER="$LLM_REVIEWER")
  [ -z "$LLM_PROVIDER" ] || { llm_servers; llm_dirs; }
  if [ -n "$LLM_URL" ]; then
    llm_endpoint "$LLM_URL" LLM_URL
    if [ "$AGENT" = claude ]; then
      a+=(-e ANTHROPIC_BASE_URL="$LLM_URL")
      [ -z "$LLM_MODEL" ] || a+=(-e ANTHROPIC_MODEL="$LLM_MODEL" -e ANTHROPIC_SMALL_FAST_MODEL="${LLM_SMALL_MODEL:-$LLM_MODEL}")
    else
      a+=(-e DEVBOX_LLM_URL="$LLM_URL")
    fi
  fi
  if [ -n "$TG_POLISH_URL" ]; then
    llm_endpoint "$TG_POLISH_URL" TG_POLISH_URL
    a+=(-e TG_POLISH_URL="$TG_POLISH_URL" -e TG_POLISH_MODEL="$TG_POLISH_MODEL")
  fi
  [ "$TG_VOICE" != on ] || a+=(-e TG_VOICE=on -e TG_VOICE_POLISH="$TG_POLISH")
  llm_allow
}
llm_allow() {
  [ -n "$allow" ] || return 0
  a+=(-e DEVBOX_LLM_ALLOW="$allow")
  [ "$FIREWALL" != proxy ] || a+=(-e NO_PROXY="localhost,127.0.0.1$hosts" -e no_proxy="localhost,127.0.0.1$hosts")
}

# What Claude in this project's container loads: devbox's own part, then the settings, hooks, skills,
# commands, agents, MCP servers and CLAUDE.md files (devbox-approve.py inventory).
inspect() {
  local files=() rules
  mapfile -t files < <(claude_settings_files)
  case "$CLAUDE_RULES" in default) rules="devbox-rules.md, appended to the system prompt" ;; none) rules="none" ;; *) rules="$CLAUDE_RULES, appended" ;; esac
  echo "devbox ($NAME):"
  echo "  Agent: $AGENT"
  echo "  Claude: ${CLAUDE_ARGS:-(default mode)}$(bypass && echo ', bypass: no permission prompts but hook and ask-rule ones')"
  echo "  Approvals: $(approvals) (PermissionRequest hook devbox-approve, --settings: Claude can't change it)"
  echo "  Claude home: CLAUDE_HOME=$CLAUDE_HOME ($(claude_home)); rules: $rules"
  echo "  Command output: ${BASH_MAX_OUTPUT:-the Claude Code default} characters inline (BASH_MAX_OUTPUT)"
  echo "  Network: FIREWALL=$FIREWALL${ALLOW_DOMAINS:+, ALLOW_DOMAINS=$ALLOW_DOMAINS}"
  if gh_on; then echo "  MCP from devbox: devbox-gh (GH_PR=on, pushes to $GH_PUSH_BRANCHES)"
  elif [ "$GH_PR" = on ]; then echo "  MCP from devbox: devbox-gh off: GH_PR=on, but no $(gh_lack) on the host"; fi
  ! projmcp_on || echo "  MCP from devbox: devbox-projects (PROJECTS_MCP=on: Claude lists the projects in $PROJECTS_ROOT and starts their sessions)"
  ! jobmcp_on || echo "  MCP from devbox: devbox-jobs (JOB_MCP=$(jobmcp_mode): Claude $([ "$(jobmcp_mode)" = on ] && echo "starts, restarts" || echo restarts) and stops devbox jobs)"
  if [ -n "$LLM_PROVIDER" ]; then
    echo "  Model: $LLM_MODEL, small: ${LLM_SMALL_MODEL:-$LLM_MODEL}${LLM_AGENTS[*]:+, agents: ${LLM_AGENTS[*]}} (LLM_PROVIDER=$LLM_PROVIDER: devbox llm shows its servers)"
  elif [ "$AGENT" = opencode ]; then echo "  Model: ${LLM_MODEL:-(OpenCode picks: opencode auth login in the container)}${LLM_URL:+ at $LLM_URL}"
  elif [ -n "$LLM_URL" ]; then echo "  Model: ${LLM_MODEL:-(the endpoint default)} at $LLM_URL (LLM_URL), not Anthropic"
  else echo "  Model: Anthropic (Claude Code's default, or --model in CLAUDE_ARGS)"; fi
  echo
  approve_py inventory --plugins "$HOME/.claude/plugins/installed_plugins.json" --project "$PROJECT" \
    --claude-json "$(claude_home)/.claude.json" "${files[@]}"
}
# Settings overview (devbox features; up when it makes a container with settings not shown yet).
# KEY;group;label;what it does;switch while on;switch while off. --flag means devbox up --flag.
FEATURES=(
  "AGENT;Agent;Agent;the coding agent in tmux;AGENT=claude|opencode;AGENT=claude|opencode"
  "CLAUDE_ARGS;Agent;Asks first;Claude asks before acting;--ask commands|always;--ask never"
  "APPROVALS;Agent;Approvals;prompts with nobody to answer;--approvals wait;--approvals approve"
  "CLAUDE_HOME;Agent;Claude home;history, sessions and login;--claude-home shared|container|host;--claude-home shared|container|host"
  "GH_PR;GitHub and tools;PRs;push and open PRs (devbox-gh);GH_PR=off;GH_PR=on"
  "JOB_MCP;GitHub and tools;Jobs MCP;the agent runs devbox jobs;JOB_MCP=restart|off;JOB_MCP=on"
  "PROJECTS_MCP;GitHub and tools;Projects MCP;the agent starts other projects;PROJECTS_MCP=off;PROJECTS_MCP=on (trusted only)"
  "FIREWALL;Network;Firewall;outbound allowlist;--network proxy|open;--network ip"
  "ROLE;Project;Role;ml: conda and a project env;--role ml|web|android|none;--role ml|web|android|none"
  "GPUS;Project;GPUs;GPUs for the containers;--gpus none;--gpus all"
  "SAMPLES;Project;Samples;data samples in $SAMPLES_DEST;SAMPLES=();--samples DIR[:N]"
  "PACKAGE_CACHE;Project;Package cache;downloads shared by projects;PACKAGE_CACHE=;PACKAGE_CACHE=DIR"
  "IDE_AGENT;Editor;IDE chat;devbox tools/rules in VS Code chat;IDE_AGENT=off;IDE_AGENT=on"
  "IDE_EXTENSIONS;Editor;Extensions;VS Code / Cursor extensions;--ide none;--ide project"
  "LOGIN_SHELL;Editor;Shell;your shell in the container;--shell bash|zsh|fish;--shell bash|zsh|fish"
  "DOTFILES;Editor;Dotfiles;your config files, read-only;--dotfiles none;--dotfiles all"
  "TG_DAEMON;Telegram;Topic;a Telegram topic per project;TG_DAEMON=off;devbox tg setup"
  "JOB_NOTIFY;Telegram;Job notices;finished jobs post to the topic;JOB_NOTIFY=off;JOB_NOTIFY=auto"
  "TG_VOICE;Telegram;Voice;voice messages reach it as text;--voice off;--voice on"
  "TG_POLISH;Telegram;Polish;/po polishes a message first;--polish off;--polish on"
)
declare -A FEATURE_DOCS=([Agent]=docs/approvals.md ["GitHub and tools"]="docs/gh.md, docs/jobs.md" [Network]=docs/network.md
  [Project]=docs/roles.md [Editor]=docs/editors.md [Telegram]=telegram/README.md)
# KEY → state;value[;note;fix]: state on, off, warn (set on but can't work: note says why, fix how) or
# skip (doesn't apply here). An empty note keeps the row's text, an empty fix its switch.
feature_state() {
  local m
  case "$1" in
    AGENT) echo "on;$AGENT" ;;
    CLAUDE_ARGS) if [ "$AGENT" != claude ]; then echo skip
                 elif bypass; then echo "on;never"
                 elif [[ $CLAUDE_ARGS == *acceptEdits* ]]; then echo "off;commands"
                 else echo "off;always"; fi ;;
    APPROVALS) case "$(approvals)" in allow) echo "on;approve" ;; deny) echo "on;refuse" ;; *) echo "off;wait" ;; esac ;;
    CLAUDE_HOME) if [ "$AGENT" != claude ]; then echo skip; else echo "on;${CLAUDE_HOME/#devbox/shared}"; fi ;;
    GH_PR) if [ "$GH_PR" != on ]; then echo "off;off"
           elif [ -n "$(gh_lack)" ]; then echo "warn;on;no $(gh_lack) on the host;install it, then devbox restart"
           else echo "on;on"; fi ;;
    JOB_MCP) m="$(jobmcp_mode)"
             if [ "$m" = off ]; then echo "off;off$([ "$JOB_MCP" != auto ] || echo ' (anonymized)')"
             elif ! command -v python3 >/dev/null; then echo "warn;$m;no python3 on the host;install it, then devbox restart"
             else echo "on;$m"; fi ;;
    PROJECTS_MCP) if projmcp_on; then echo "on;on"
                  elif [ "$PROJECTS_MCP" = on ]; then echo "warn;on;PROJECTS_MCP_PROJECTS lacks this project;add it in the machine file"
                  else echo "off;off"; fi ;;
    FIREWALL) case "$FIREWALL" in 0) echo "warn;open;no network limits;--network ip" ;; proxy) echo "on;proxy" ;; *) echo "on;ip" ;; esac ;;
    ROLE) echo "on;$ROLE" ;;
    GPUS) if [ "$GPUS" = none ]; then echo "off;none"; else echo "on;${GPUS//\"/}"; fi ;;
    SAMPLES) if [ ${#SAMPLES[@]} -eq 0 ]; then echo "off;none"; else echo "on;${#SAMPLES[@]} source(s)"; fi ;;
    PACKAGE_CACHE) if [ -z "$PACKAGE_CACHE" ]; then echo "off;off"; else echo "on;on"; fi ;;
    IDE_AGENT) if [ "$IDE_AGENT" = on ]; then echo "on;on"; else echo "off;off"; fi ;;
    IDE_EXTENSIONS) m="$(ide_wanted | wc -l)"; if [ "$m" -eq 0 ]; then echo "off;none"; else echo "on;$m"; fi ;;
    LOGIN_SHELL) echo "on;$LOGIN_SHELL" ;;
    DOTFILES) if [ ${#DOTFILES[@]} -eq 0 ]; then echo "off;none"; else echo "on;${#DOTFILES[@]} file(s)"; fi ;;
    TG_DAEMON) if tg_wanted; then echo "on;on"
               elif [ "$TG_DAEMON" = off ]; then echo "off;off;;TG_DAEMON=auto, then devbox tg setup"
               else echo "off;not set up"; fi ;;
    JOB_NOTIFY|TG_VOICE|TG_POLISH) if ! tg_wanted; then echo skip; elif [ "${!1}" = off ]; then echo "off;off"; else echo "on;${!1}"; fi ;;
  esac
}
# Which file sets KEY: project, machine or nothing (devbox's default).
conf_origin() {
  local re="^[[:space:]]*(export[[:space:]]+)?$1="
  if grep -qE "$re" "$PROJECT/.devbox.conf" 2>/dev/null; then echo project
  elif grep -qE "$re" "$GLOBAL_CONF" 2>/dev/null; then echo machine; fi
}
# Colours on a terminal only, and not with NO_COLOR, decided when it runs: up sends it to stderr.
features() {
  local on="" warn="" dim="" bold="" end="" row key group label desc hon hoff st v note fix hint mark col last=""
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then on=$'\e[32m' warn=$'\e[33m' dim=$'\e[2m' bold=$'\e[1m' end=$'\e[0m'; fi
  echo "${bold}devbox: settings of $NAME${end} ${dim}(devbox features shows them again)${end}"
  for row in "${FEATURES[@]}"; do
    IFS=';' read -r key group label desc hon hoff <<<"$row"
    IFS=';' read -r st v note fix <<<"$(feature_state "$key")"
    [ "$st" != skip ] || continue
    [ "$group" = "$last" ] || { echo " ${bold}$group${end} ${dim}${FEATURE_DOCS[$group]}${end}"; last="$group"; }
    [ "$(conf_origin "$key")" != machine ] || v+=" (machine)"
    case "$st" in
      on)   mark="✓" col="$on" hint="$hon" ;;
      off)  mark="–" col="$dim" hint="$hoff" ;;
      *)    mark="!" col="$warn" hint="$hon" ;;
    esac
    [ -z "$note" ] || desc="$note"; [ -z "$fix" ] || hint="$fix"
    printf '  %s%s %-13s %-16s%s %-31s %s\n' "$col" "$mark" "$label" "$v" "$end" "$desc" "$hint"
  done
  echo "${dim} --flag: devbox up --flag (saves it, remakes the container). KEY=value: in .devbox.conf, or the"
  echo "  machine's ~/.config/devbox/default.conf for (machine), then devbox restart.${end}"
}
# On the first make of a container, and when its settings changed since they were last shown.
features_note() {
  local f="$HOME/.devbox/features/$NAME" sum
  sum="$(conf_sum)"
  [ "$(cat "$f" 2>/dev/null)" != "$sum" ] || return 0
  features >&2
  mkdir -p "${f%/*}"; echo "$sum" > "$f"
}
approvals_audit() {
  local mode files=() rc=0 out
  mode="$(approvals)"; mapfile -t files < <(claude_settings_files)
  echo "Claude: ${CLAUDE_ARGS:-(default mode)}"
  case "$mode" in
    allow) echo "Approvals: allow: devbox approves what Claude Code still asks, logged" ;;
    deny)  echo "Approvals: deny: devbox refuses what Claude Code still asks, logged" ;;
    ask)   echo "Approvals: ask: prompts wait for you (devbox attach / Telegram)" ;;
  esac
  bypass || echo "  not bypass mode: every command${CLAUDE_ARGS:+ outside the allow rules} is a prompt, and writes to .git/.claude too"
  echo "What makes Claude Code ask, in the settings the container loads:"
  out="$(approve_py audit --plugins "$HOME/.claude/plugins/installed_plugins.json" "${files[@]}")" || rc=1
  [ -z "$out" ] || sed 's/^/  /' <<<"$out"
  echo "  (plus Claude Code's own: flagged rm, AskUserQuestion)"
  if [ -f "$PROJECT/.devbox/logs/approvals.log" ]; then
    echo "Last answers (.devbox/logs/approvals.log):"; tail -n 10 "$PROJECT/.devbox/logs/approvals.log" | sed 's/^/  /'
  fi
  [ "$mode" = ask ] && echo "Set APPROVALS=allow (or deny) in .devbox.conf and devbox restart, so nothing waits for you."
  return $rc
}

# DOTFILES: your shell and editor config, read-only at the same path, so the container can't change
# what later runs on the host. Credentials, history and devbox's own state never go in, whatever the
# list (or a symlink in it) says. Missing entries are skipped: one list in default.conf fits every machine.
dotfile_secret() {
  case "${1#"$HOME"/}" in
    ""|"$HOME"|.config|.local|.local/share|.ssh|.ssh/*|.aws|.aws/*|.gnupg|.gnupg/*|.docker|.docker/*|.kube|.kube/*|\
    .netrc|.git-credentials|.pgpass|.config/gh|.config/gh/*|.config/gcloud|.config/gcloud/*|.azure|.azure/*|\
    .config/devbox|.config/devbox/*|.devbox|.devbox/*|.claude|.claude/*|.claude-devbox|.claude-devbox/*|\
    .local/share/keyrings*|.local/share/atuin*|*history*|*histfile*) return 0 ;;
  esac
  return 1
}
dotfile_mounts() {
  local f p
  for f in "${DOTFILES[@]}"; do
    if [[ $f == /* ]]; then p="${f%/}"; else p="$HOME/${f%/}"; fi
    if dotfile_secret "$p" || dotfile_secret "$(readlink -f "$p")"; then
      die "DOTFILES: $f holds credentials, history or devbox state; it stays out of the container"
    fi
    [ -e "$p" ] && a+=(-v "$p:$p:ro")
  done
  # What those rc files source from ~ comes too, read-only (a theme cloned to ~/powerlevel10k),
  # except a sourced file that seems to set a secret: that one belongs in ENV_FILE.
  local rc top ref
  while read -r rc top ref; do
    p="$HOME/$top"
    if dotfile_secret "$(readlink -f "$p")" || dotfile_secret "$(readlink -f "$HOME/$ref")"; then continue; fi
    if [ -f "$HOME/$ref" ] && grep -qsIE "$SECRET_RE" "$HOME/$ref"; then
      echo "devbox: $rc sources ~/$ref, which seems to set a secret: not mounted (secrets go in ENV_FILE)" >&2; continue
    fi
    a+=(-v "$p:$p:ro"); echo "devbox: ~/$top read-only too: $rc sources it" >&2
  done < <(dotfile_unmounted)
  return 0
}
SECRET_RE='(TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|ACCESS_KEY)[A-Za-z0-9_]*='


# What the DOTFILES rc files source from your home (source ~/X, . "$HOME/X") that exists here but isn't
# in DOTFILES (powerlevel10k cloned to ~/powerlevel10k, ~/.p10k.zsh): "rcfile top path" lines, one per
# folder or file directly under ~ (top), with the sourced path (relative to ~).
dotfile_unmounted() {
  local f p ref top e ok seen=" "
  for f in "${DOTFILES[@]}"; do
    if [[ $f == /* ]]; then p="${f%/}"; else p="$HOME/${f%/}"; fi
    [ -f "$p" ] || continue
    while read -r ref; do
      [ -n "$ref" ] && [ -e "$HOME/$ref" ] || continue
      top="${ref%%/*}"; ok=0
      for e in "${DOTFILES[@]}"; do
        e="${e%/}"; e="${e#"$HOME"/}"
        if [ "$ref" = "$e" ] || [[ $ref == "$e"/* ]]; then ok=1; break; fi
      done
      [ "$ok" = 1 ] || dotfile_secret "$HOME/$top" || [[ $seen == *" $top "* ]] || { seen+="$top "; echo "$f $top $ref"; }
    done < <(grep -oE '(^|[;&|[:space:]])(source|\.)[[:space:]]+["'\'']?(~|\$HOME|\$\{HOME\})/[^[:space:]"'\'';)]+' "$p" 2>/dev/null \
               | sed -E 's#.*(~|\$HOME|\$\{HOME\})/##')
  done
}

# Your git config signs commits, but the keys stay on the host: say so once per container start.
git_signing_note() {
  [ "$GIT_SIGNING" = host ] && command -v git >/dev/null || return 0
  [ "$(git -C "$PROJECT" config --bool commit.gpgsign 2>/dev/null)" = true ] || return 0
  { echo "devbox: your git config signs commits (commit.gpgsign), but signing keys never enter the container,"
    echo "        so commits made there fail. Commit on the host, or set GIT_SIGNING=off in .devbox.conf"
    echo "        (unsigned commits in containers only) and devbox restart."; } >&2
}

# WSL2: Docker refuses the rslave live-mount bind (up) when / is a private mount, which it is without systemd.
on_wsl() { [[ "$(uname -r)" == *[Mm]icrosoft* ]]; }
PROPAGATION_FIX="[boot] systemd=true in /etc/wsl.conf, then wsl --shutdown (or sudo mount --make-rshared / after each start)"

# A container keeps the role it was made with until --role gives another (it is then made again).
box_role() {
  [ -z "$ROLE_GIVEN" ] && [ "$(label "$NAME" devbox.project 2>/dev/null)" = "$PROJECT" ] || return 0
  local r; r="$(label "$NAME" devbox.role)"; [ -z "$r" ] || [ "$r" = "<no value>" ] || ROLE="$r"
}

# A container made with another conda (an earlier devbox's shared one, or ROLE changed) → 0.
conda_stale() {
  local v; v="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$NAME" | sed -n 's/^DEVBOX_CONDA_VOL=//p')"
  [ "$v" != "$(if conda_on; then conda_vol; fi)" ]
}

# The settings files (.devbox.conf, ~/.config/devbox/default.conf) changed since the container was made → 0.
conf_stale() { [ "$(label "$NAME" devbox.conf)" != "$(conf_sum)" ]; }
made_offline() { [ "$(label "$NAME" devbox.offline 2>/dev/null)" = 1 ]; }

# A container that never asked (bypass mode, APPROVALS answering allow) is about to be made with
# settings that ask: say which file sets them and what to put back. The last mode per container
# is kept on the host, since restart removes the container (and its labels) before up.
asks_note() {
  local f="$HOME/.devbox/asks/$NAME" now c src="" target="$GLOBAL_CONF"
  if bypass && [ "$(approvals)" = allow ]; then now=never; else now="CLAUDE_ARGS=\"$CLAUDE_ARGS\" APPROVALS=$APPROVALS"; fi
  if [ "$(cat "$f" 2>/dev/null)" = never ] && [ "$now" != never ]; then
    for c in "$GLOBAL_CONF" "$PROJECT/.devbox.conf"; do
      grep -qE '^[[:space:]]*(export[[:space:]]+)?(CLAUDE_ARGS|APPROVALS)=' "$c" 2>/dev/null && { src+="${src:+, }${c/#$HOME/\~}"; target="$c"; }
    done
    [ -n "$src" ] || src="devbox's defaults, FIREWALL=$FIREWALL"
    echo "devbox: Claude in $NAME will ask before acting again: $now (set in $src)." >&2
    echo "  To never ask again, put these in ${target/#$HOME/\~} and run devbox ${SESSION:+-s $SESSION }restart:" >&2
    echo "    CLAUDE_ARGS=\"--dangerously-skip-permissions\"" >&2
    echo "    APPROVALS=allow" >&2
  fi
  mkdir -p "${f%/*}"; echo "$now" > "$f"
}

up() {
  [ ${#REST[@]} -eq 0 ] || die "$cmd: unexpected ${REST[*]}"
  in_project
  local resume="$RESUME"
  ghost_clear
  [ "$cmd" = restart ] || [ -n "${DEVBOX_HOLD:-}" ] || rm -f "$(agent_hold)"
  exists || role_apply
  fill_samples
  if exists && [ ${#REMOUNT[@]} -gt 0 ]; then
    echo "devbox: $NAME has no mount for the samples in ${REMOUNT[*]}: restarting it with them (Claude continues)" >&2
    docker rm -f "$NAME" >/dev/null; resume="${RESUME:---continue}"
  elif exists && conda_stale; then
    echo "devbox: $NAME was made with another conda (ROLE=$ROLE: $(if conda_on; then echo "the project's own, volume $(conda_vol)"; else echo none; fi)): making it again (Claude continues)" >&2
    docker rm -f "$NAME" >/dev/null; resume="${RESUME:---continue}"
  fi
  # A stopped container is started anyway: when its image or firewall is behind, it is made
  # again instead (Claude continues). A running one isn't interrupted, only told about it.
  if exists && ! running; then
    need_image; need_box_image
    local why="" fw
    fw="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$NAME" | sed -n 's/^DEVBOX_FIREWALL=//p')"
    if [ "$(docker inspect -f '{{.Image}}' "$NAME")" != "$(docker image inspect -f '{{.Id}}' "$BOX_IMAGE")" ]; then why="an older image"
    elif [ "${fw:-0}" != "$FIREWALL" ]; then why="FIREWALL=${fw:-0} (now $FIREWALL)"
    elif [ "$(agent_of "$NAME")" != "$AGENT" ]; then why="AGENT=$(agent_of "$NAME") (now $AGENT)"
    elif gh_missing; then why="no devbox-gh (now GH_PR=on)"
    elif live_missing; then why="fewer live mounts (devbox mount)"
    elif conf_stale; then why="older settings"
    elif made_offline && ! offline; then why="no network (offline), which is back now"
    elif [ "$GPUS" != none ] && [ "$(docker inspect -f '{{len .HostConfig.DeviceRequests}}' "$NAME")" != 0 ] && gpu_broken; then
      why="GPUs, which can't start until the NVIDIA driver's reboot"; fi
    if [ -n "$why" ]; then
      echo "devbox: $NAME was made with $why: making it again (Claude continues)" >&2
      docker rm -f "$NAME" >/dev/null; resume="${RESUME:---continue}"
    fi
  fi
  gh_up
  jobmcp_up
  if projmcp_on; then projects_up "$NAME" "$PROJECT"
  elif [ "$PROJECTS_MCP" = on ]; then echo "devbox: PROJECTS_MCP=on, but PROJECTS_MCP_PROJECTS doesn't list $PROJECT, so Claude has no devbox-projects here" >&2; fi
  jobs_reap
  mkdir -p "$LIVE_DIR"
  if exists; then
    running || docker start "$NAME" >/dev/null
    [ "$(docker inspect -f '{{index .Config.Labels "devbox.gpus-skipped"}}' "$NAME")" != 1 ] || [ "$GPUS" = none ] || gpu_broken \
      || echo "devbox: $NAME was started without GPUs (the NVIDIA driver needed a reboot), now they work: devbox ${SESSION:+-s $SESSION }restart gives them (Claude continues)" >&2
    ! gh_missing || echo "devbox: GH_PR=on, but $NAME was made without devbox-gh: devbox ${SESSION:+-s $SESSION }restart gives it (Claude continues)" >&2
    [ "$(agent_of "$NAME")" = "$AGENT" ] || echo "devbox: $NAME runs AGENT=$(agent_of "$NAME"), the settings say $AGENT: devbox restart applies it" >&2
    ! conf_stale || echo "devbox: the settings changed since $NAME was made: devbox ${SESSION:+-s $SESSION }restart applies them (Claude continues)" >&2
    local bi; bi="$(box_image)"
    [ "$bi" = "$IMAGE" ] || [ -z "$bi" ] || docker image inspect "$bi" >/dev/null 2>&1 \
      || echo "devbox: APT_PACKAGES or $EXTRA_DOCKERFILE changed since $NAME was made: devbox ${SESSION:+-s $SESSION }restart builds its image again (Claude continues)" >&2
    ! made_offline || offline || warn "$NAME was made offline (firewall allowlist unresolved, installs from the cache only): devbox ${SESSION:+-s $SESSION }restart now that the network is back (Claude continues)"
    update_notice; hold_note; issues_note
    echo "devbox: $NAME is up — devbox ${SESSION:+-s $SESSION }attach"; return
  fi
  need_image; need_box_image
  [ "$AGENT" != claude ] || asks_note
  ! conda_on || conda_built \
    || echo "devbox: the container installs conda (Miniforge) and the project env on its first start, a few minutes before Claude starts: devbox attach shows it (log: .devbox/logs/conda-*.log)" >&2

  local a=(run -d --name "$NAME" --hostname "$NAME" --label devbox=1 --label devbox.session="$SESSION" --label devbox.role="$ROLE" --label devbox.commit="$(devbox_commit)"
    -e CLAUDE_CONFIG_DIR="$HOME/.claude"
    -e DEVBOX_TG_BOT="$TG_BOT" -e DEVBOX_CLAUDE_ARGS="$CLAUDE_ARGS" -e DEVBOX_RESUME="$resume" -e DEVBOX_SHELL="$LOGIN_SHELL"
    -e DEVBOX_APPROVALS="$(approvals)" -e DEVBOX_BYPASS="$(bypass && echo 1 || echo 0)"
    -e DEVBOX_IDE_EXTENSIONS="$(ide_wanted | paste -sd' ' -)" -e DEVBOX_IDE_AGENT="$IDE_AGENT" --label devcontainer.metadata="$(ide_metadata)"
    --mount "type=bind,src=$LIVE_DIR,dst=/mnt/devbox,bind-propagation=rslave")
  home_mount vscode "$HOME/.vscode-server"; home_mount cursor "$HOME/.cursor-server"
  [ "$AGENT" != opencode ] || ALLOW_DOMAINS+=" opencode.ai models.dev registry.npmjs.org"   # its model list, provider packages
  llm_domains
  box_args claude "$NAME"
  a+=(--label devbox.conf="$(conf_sum)")   # after box_args, which may create .devbox.conf
  [ -z "$BASH_MAX_OUTPUT" ] || a+=(-e BASH_MAX_OUTPUT_LENGTH="$BASH_MAX_OUTPUT")
  local p; for p in "${PORTS[@]}"; do a+=(-p "$p"); done
  claude_mounts
  dotfile_mounts

  if tg_wanted; then
    tg_up; a+=(-e TG_DAEMON_EXTERNAL=1)
    # OpenCode starts the plugin's server as an MCP server of its own (opencode-config.sh).
    [ "$AGENT" != opencode ] || a+=(-e DEVBOX_TG_PLUGIN="$(plugin_path telegram@claude-plugins-official)")
  elif [ -n "$TG_BOT" ] && [ "$TG_DAEMON" != off ]; then
    echo "devbox: TG_BOT=$TG_BOT isn't set up yet, so this project has no Telegram: devbox tg setup (it offers your existing pairing)" >&2
  fi
  ! gh_on || a+=(-e DEVBOX_GH_SOCK="$(gh_dir "$NAME")/sock" -v "$(gh_dir "$NAME"):$(gh_dir "$NAME")")
  ! jobmcp_on || a+=(-e DEVBOX_JOBS_SOCK="$(jobmcp_dir "$NAME")/sock" -v "$(jobmcp_dir "$NAME"):$(jobmcp_dir "$NAME")")
  ! projmcp_on || a+=(-e DEVBOX_PROJECTS_SOCK="$(projects_dir "$NAME")/sock" -v "$(projects_dir "$NAME"):$(projects_dir "$NAME")")
  agent_args
  history_args
  login_note
  llm_args
  git_signing_note
  a+=(-e DEVBOX_ROLE="$ROLE")
  case "$CLAUDE_RULES" in
    default) ;;
    none) a+=(-e DEVBOX_RULES=none) ;;
    *) [ -f "$CLAUDE_RULES" ] || die "CLAUDE_RULES: no file $CLAUDE_RULES"
       a+=(-e DEVBOX_RULES="$CLAUDE_RULES" -v "$CLAUDE_RULES:$CLAUDE_RULES:ro") ;;
  esac

  if offline; then
    a+=(--label devbox.offline=1)
    warn "offline: $NAME starts without the network$([ "$FIREWALL" != 1 ] || echo ", its firewall allowlist unresolved"); the first devbox up or restart with the network makes it again (Claude continues)"
  fi
  run_box "$NAME" "${a[@]}" "$BOX_IMAGE"
  features_note
  update_notice; hold_note; issues_note
  echo "devbox: started $NAME — devbox ${SESSION:+-s $SESSION }attach"
}
