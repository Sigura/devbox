#!/usr/bin/env bash
# devbox doctor against a stub docker, curl and nvidia-smi: each check's ok/FAIL line and its fix.
. "$(dirname "$0")/lib.sh"
echo "test_doctor"

mkdir -p "$T/bin" "$T/proj" "$T/conda"; (cd "$T/proj" && git init -q)
export DEVBOX_NVIDIA_CONFIG="$T/no-nvidia-config.toml" STUB_LOG="$T/docker.log" STUB_INPUTS="" STUB_CREATED=2026-10-29T10:00:00Z STUB_DENIED="" STUB_BOX="" STUB_OWNER="" STUB_ENV=""
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
last="${*: -1}"
case "$1 ${2:-}" in
  "info "*)    case "$*" in *CgroupDriver*) echo "${STUB_CGROUP:-cgroupfs}" ;; *) echo "${STUB_OS:-Ubuntu 24.04}" ;; esac ;;
  "run "*)     [ -z "$STUB_NOIPSET" ] || exit 1
               case "$*" in *"--name proj "*) [ -z "${STUB_RUN_ERR:-}" ] || { touch "$STUB_MADE"; echo "$STUB_RUN_ERR" >&2; exit 125; } ;; esac ;;
  "version "*) [ -z "$STUB_DENIED" ] || { echo "permission denied while trying to connect to the Docker daemon socket" >&2; exit 1; }
               case "$*" in *APIVersion*) echo "${STUB_API:-1.47}" ;; *) echo 27.0 ;; esac ;;
  "image inspect")
    case "$*" in
      *devbox.inputs*) echo "${STUB_INPUTS:-<no value>}" ;;
      *Created*)       echo "$STUB_CREATED" ;;
      *'{{.Id}}'*)     echo sha:new ;;
    esac ;;
  "inspect "*)
    if [ "$last" = devbox-tg ]; then   # the Telegram daemon: STUB_TG_UP = seconds since it started
      [ -n "${STUB_TG_UP:-}" ] || exit 1
      case "$*" in *State.Running*) echo true ;; *StartedAt*) date -u -d "@$(( $(date +%s) - STUB_TG_UP ))" +%Y-%m-%dT%H:%M:%S.000000000Z ;; esac
      exit 0
    fi
    [ "$last" = proj ] && [ "$*" = "inspect proj" ] && [ -e "${STUB_MADE:-}" ] && exit 0   # created, never started
    [ -n "$STUB_BOX" ] && [ "$last" = proj ] || exit 1
    case "$*" in
      *devbox.project*) echo "$STUB_OWNER" ;;
      *'{{.Image}}'*)   echo sha:old ;;
      *Config.Env*)     printf '%s\n' HOME=/x $STUB_ENV ;;
      *State.Running*)  echo "${STUB_RUN:-false}" ;;
      *'{{if eq .State.Status "exited"}}{{.State.ExitCode}}{{end}}'*) [ "${STUB_RUN:-}" = true ] || echo "${STUB_EXIT:-0}" ;;
      *State.Status*)   [ "${STUB_RUN:-}" = true ] && echo running || echo "exited(0)" ;;
      *DeviceRequests*) echo "${STUB_DEVREQ:-0:1 }" ;;
    esac ;;
  "logs "*)  case "$last" in devbox-tg) printf '%b' "${STUB_TG_LOGS:-}" ;; proj) printf '%b' "${STUB_BOX_LOGS:-}" ;; esac ;;
  "ps "*)    [ -z "${STUB_RUN:-}" ] || case "$*" in *devbox=1*) echo proj ;; esac
             [ "$2" != -a ] || printf '%s\n' ${STUB_STOPPED:-} ;;
  "stats "*) echo "proj: CPU 12.5%, memory 1GiB / 16GiB (6.25%), 40 processes" ;;
  "exec -u")  case "$*" in *" proj tmux capture-pane"*) printf '%b' "${STUB_PANE:-}" ;;
                *" proj bash -c "*"Channel notifications skipped"*) [ -n "${STUB_SKIPPED:-}" ] || exit 1 ;; *) exit 1 ;; esac ;;
  "exec proj") case "$*" in
                 *nvidia-smi*) [ -z "${STUB_NVML:-}" ] || { echo "Failed to initialize NVML: Unknown Error"; exit 255; }
                               echo "0, GPU-bbb" ;;
                 *) exit 1 ;;
               esac ;;
esac
exit 0
STUB
printf '#!/bin/sh\necho %s\n' "'{\"ok\":true,\"result\":{\"username\":\"testbot\",\"has_topics_enabled\":true}}'" > "$T/bin/curl"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/nvidia-smi"   # no GPU, whatever this machine has
chmod +x "$T/bin/"*; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
echo GPUS=none > .devbox.conf

# The image a build labels with its inputs matches this checkout.
"$DEVBOX" build >/dev/null
STUB_INPUTS="$(sed -n 's/.*--label devbox.inputs=\([0-9a-f]*\) .*/\1/p' "$STUB_LOG")"
eq "build labels inputs" "${#STUB_INPUTS}" 16
out="$("$DEVBOX" doctor 2>&1)" && fail "no login: exit 1" || ok "no login: exit 1"
has "docker version" "$out" "ok   docker 27.0"
has "docker API: laptop check" "$out" "info docker API 1.47 here (a laptop's client against it: docker --context "
has "image matches" "$out" "ok   image devbox-claude:latest matches"
has "project settings" "$out" "ok   project settings: .devbox.conf"
has "login missing" "$out" "FAIL Claude login: none for containers (CLAUDE_HOME=devbox): devbox login"
mkdir -p "$HOME/.claude"; echo '{}' > "$HOME/.claude/.credentials.json"
has "login: the host's copied on up" "$("$DEVBOX" doctor 2>&1 || true)" "ok   Claude login: devbox up copies the host's (~/.claude)"
rm "$HOME/.claude/.credentials.json"
has "telegram optional" "$out" "Telegram: not set up (optional)"
has "conda: ROLE=ml, not installed yet" "$out" "--   conda: not installed yet"
eq "GPUS=none: no GPU check" "$(grep -c GPUs <<<"$out" || true)" 0

mkdir -p "$HOME/.config/devbox"; echo 'CLAUDE_CODE_OAUTH_TOKEN=x' > "$HOME/.config/devbox/claude.env"
out="$("$DEVBOX" doctor 2>&1)" && ok "all good: exit 0" || fail "all good: exit 0: $out"
has "login token" "$out" "ok   Claude login: token from devbox login"
# Which account each side uses (a personal one on the host, the company's in containers): the email only.
printf '{"oauthAccount":{"emailAddress":"me@home.example","accountUuid":"acct-uuid-7f3e"},"userID":"secret-id"}\n' > "$HOME/.claude.json"
mkdir -p "$HOME/.claude-devbox/shared"
printf '{"oauthAccount":{"emailAddress":"me@corp.example"}}\n' > "$HOME/.claude-devbox/shared/.claude.json"
out="$("$DEVBOX" doctor 2>&1)"
has "account: host" "$out" "info Claude account on the host: me@home.example (~/.claude.json)"
has "account: containers" "$out" "info Claude account in containers: me@corp.example ($HOME/.claude-devbox/shared/.claude.json)"
eq "account: nothing else printed" "$(grep -c 'secret-id\|acct-uuid-7f3e' <<<"$out" || true)" 0
rm "$HOME/.claude-devbox/shared/.claude.json"
eq "account: no shell error for a missing .claude.json" "$("$DEVBOX" doctor 2>&1 | grep -c 'No such file' || true)" 0
has "account: none in containers" "$("$DEVBOX" doctor 2>&1)" "info Claude account in containers: no /login account in $HOME/.claude-devbox/shared/.claude.json"
rm "$HOME/.claude.json"
# The token wins over a /login made in the container; doctor in ~ says it isn't a project.
mkdir -p "$HOME/.claude-devbox/shared"; echo '{}' > "$HOME/.claude-devbox/shared/.credentials.json"
has "token over /login" "$("$DEVBOX" doctor 2>&1 || true)" "which overrides the /login made in the container"
rm "$HOME/.claude-devbox/shared/.credentials.json"
has "doctor in ~" "$(cd "$HOME" && "$DEVBOX" doctor 2>&1 || true)" "not in a project folder ($HOME)"
has "all good" "$out" "Nothing blocks devbox up."
has "containers: none" "$out" "info containers: none yet"
# Colours on a terminal (script gives it one), none with NO_COLOR or when piped.
tty_out="$(script -qec "$DEVBOX doctor" /dev/null 2>&1 || true)"
has "terminal: ok in green" "$tty_out" $'\e[32mok\e[0m'
has "terminal: verdict in green" "$tty_out" $'\e[32mNothing blocks devbox up.'
eq "NO_COLOR: plain" "$(NO_COLOR=1 script -qec "$DEVBOX doctor" /dev/null 2>&1 | grep -c $'\e\\[3' || true)" 0
eq "piped: plain" "$(grep -c $'\e' <<<"$out" || true)" 0

# Another checkout's image: upgrade. An unlabelled one is judged by the last commit to its files.
out="$(STUB_INPUTS=0000000000000000 "$DEVBOX" doctor 2>&1 || true)"
has "image differs" "$out" "built from other Dockerfile/scripts"
has "image differs: fix" "$out" "devbox up builds it again"
out="$(STUB_INPUTS="" STUB_CREATED=2000-01-01T00:00:00Z "$DEVBOX" doctor 2>&1 || true)"
has "unlabelled old image" "$out" "older than the last change to its files"
out="$(STUB_INPUTS="" STUB_CREATED=2999-01-01T00:00:00Z "$DEVBOX" doctor 2>&1 || true)"
has "unlabelled new image" "$out" "ok   image devbox-claude:latest built after the last change"

# Docker too old for current clients; docker-ce from another release's repository (left by an OS upgrade).
printf '#!/bin/sh\n[ -n "$STUB_PKG" ] && echo "$STUB_PKG" || exit 1\n' > "$T/bin/dpkg-query"; chmod +x "$T/bin/dpkg-query"
printf 'VERSION_CODENAME=noble\n' > "$T/os-release"
out="$(STUB_API=1.41 STUB_PKG='5:20.10.17~3-0~ubuntu-focal' DEVBOX_OS_RELEASE="$T/os-release" "$DEVBOX" doctor 2>&1 || true)"
has "docker API under 1.44" "$out" "--   docker API 1.41 here: Docker 29.0-29.2 clients refuse it (29.3+ go down to 1.40)"
has "docker-ce for another release" "$out" "docker-ce 5:20.10.17~3-0~ubuntu-focal is built for focal, this is noble"
out="$(STUB_API=1.39 "$DEVBOX" doctor 2>&1 || true)"
has "docker API under 1.40" "$out" "--   docker API 1.39 here: Docker 29 clients refuse it"
out="$(STUB_API=1.56 STUB_PKG='5:29.9.2-1~ubuntu.24.04~noble' DEVBOX_OS_RELEASE="$T/os-release" "$DEVBOX" doctor 2>&1 || true)"
eq "docker current: no notes" "$(grep -cE 'built for|refuse it' <<<"$out" || true)" 0

out="$(STUB_DENIED=1 "$DEVBOX" doctor 2>&1 || true)"
has "docker denied" "$out" "FAIL docker: permission denied"
has "docker denied: fix" "$out" "log out and back in"
eq "docker denied: no image check" "$(grep -c 'image ' <<<"$out" || true)" 0

# The container: a name taken by another project; this project's on an old image and firewall mode.
out="$(STUB_BOX=1 STUB_OWNER=/elsewhere "$DEVBOX" doctor 2>&1 || true)"
has "name taken" "$out" "FAIL container name proj is taken by /elsewhere"
out="$(STUB_BOX=1 STUB_OWNER="$T/proj" STUB_ENV=DEVBOX_FIREWALL=proxy "$DEVBOX" doctor 2>&1 || true)"
has "old image" "$out" "proj runs an older image: devbox restart"
has "firewall drift" "$out" "proj runs with FIREWALL=proxy: devbox restart applies FIREWALL=1"

# Telegram set up: tg check's lines, indented.
mkdir -p "$HOME/.claude/channels/telegram"
echo 'TELEGRAM_BOT_TOKEN=1:x' > "$HOME/.claude/channels/telegram/.env"
echo '{"allowFrom":["42"]}' > "$HOME/.claude/channels/telegram/access.json"
out="$("$DEVBOX" doctor 2>&1)" && fail "tg unpatched: exit 1" || ok "tg unpatched: exit 1"
has "tg bot" "$out" "    ok   bot @testbot, topics on"
has "tg paired" "$out" "    ok   1 paired chat(s)"
has "tg patch" "$out" "    FAIL plugin not patched"
has "tg plugin on" "$out" "    ok   plugin turned on"
# /po's engine: nothing without TG_POLISH_MODELS; with it, where its env stands.
eq "tg polish: quiet when unset" "$(grep -c '/po:' <<<"$out" || true)" 0
mkdir -p "$T/gguf"; printf 'TG_POLISH=on\nTG_POLISH_MODELS=%s\n' "$T/gguf" >> .devbox.conf
has "tg polish: env not made yet" "$("$DEVBOX" tg check 2>&1 || true)" "/po: the engine's env isn't in $HOME/.devbox/tg-polish yet"
# An install that failed for a file: its hash is zeros in the stamp, and the install never tries it again.
ph="$HOME/.devbox/tg-polish"; mkdir -p "$ph/.devbox"; cp "$ROOT/telegram/scripts/polish/environment.yml" "$ph/"
printf '%064d  environment.yml\n' 0 > "$ph/.devbox/conda-env.sha256"
out="$("$DEVBOX" tg check 2>&1 || true)"
has "tg polish: broken install" "$out" "FAIL /po: the engine's env in $ph didn't install (environment.yml failed;"
eq "tg polish: broken install, not the generic note" "$(grep -c "the engine isn't running" <<<"$out" || true)" 0
out="$(echo n | "$DEVBOX" doctor --fix 2>&1 || true)"
has "doctor --fix: the /po fix shown" "$out" "fix: rm -f $ph/.devbox/conda-env.sha256 && $ROOT/devbox tg restart"
[ -f "$ph/.devbox/conda-env.sha256" ] && ok "doctor --fix, answered n: stamp kept" || fail "doctor --fix, answered n: stamp kept"
# y to the /po fix only: n to the ones before it.
k="$(grep '^  fix: ' <<<"$out" | grep -n 'conda-env.sha256' | cut -d: -f1)"
{ for _ in $(seq $((k - 1))); do echo n; done; echo y; } | "$DEVBOX" doctor --fix >/dev/null 2>&1 || true
[ ! -f "$ph/.devbox/conda-env.sha256" ] && ok "doctor --fix, answered y: stamp gone" || fail "doctor --fix, answered y: stamp gone"
rm -rf "$ph"
sed -i "s|^TG_POLISH_MODELS=.*|TG_POLISH_MODELS=$T/nope|" .devbox.conf
has "tg polish: a missing folder" "$("$DEVBOX" tg check 2>&1 || true)" "FAIL /po: TG_POLISH_MODELS: no folder $T/nope"
sed -i '/^TG_POLISH/d' .devbox.conf
echo TG_VOICE=on >> .devbox.conf
has "tg voice: env not made yet" "$("$DEVBOX" tg check 2>&1 || true)" "voice: the engine's env isn't in $HOME/.devbox/tg-polish yet"
sed -i '/^TG_VOICE/d' .devbox.conf
# Topics off: the bot works as one conversation, so it's a note, not a failure.
cp "$T/bin/curl" "$T/curl.bak"
printf '#!/bin/sh\necho %s\n' "'{\"ok\":true,\"result\":{\"username\":\"testbot\",\"has_topics_enabled\":false}}'" > "$T/bin/curl"
off="$("$DEVBOX" tg check 2>&1 || true)"; mv "$T/curl.bak" "$T/bin/curl"
has "tg topics off: noted" "$off" "--   topics are off: the chat goes to the session started last"
eq "tg topics off: no FAIL" "$(grep -c 'FAIL topics' <<<"$off" || true)" 0
eq "tg: no shell errors for missing settings files" "$(grep -c 'No such file' <<<"$out" || true)" 0
# Turned off in the project's settings; switched off for the project in /mcp: Claude Code then adds
# "plugin:telegram:telegram" to the project's disabledMcpServers (seen on a workstation). A server
# from the project's .mcp.json that happens to be called telegram (disabledMcpjsonServers) isn't it.
mkdir -p .claude "$HOME/.claude-devbox/shared"
echo '{"enabledPlugins":{"telegram@claude-plugins-official":false}}' > .claude/settings.local.json
mcp_cfg() {  # mcp_cfg DISABLED-MCP-SERVERS DISABLED-MCPJSON-SERVERS: the project's entry as Claude Code writes it
  printf '{"projects":{"%s":{"mcpContextUris":[],"mcpServers":{},"enabledMcpjsonServers":[],"disabledMcpjsonServers":%s,"disabledMcpServers":%s,"hasTrustDialogAccepted":true}}}\n' \
    "$T/proj" "$2" "$1" > "$HOME/.claude-devbox/shared/.claude.json"
}
mcp_cfg '["plugin:telegram:telegram"]' '[]'
out="$("$DEVBOX" doctor 2>&1 || true)"
has "tg plugin off: named" "$out" "FAIL plugin turned off in $T/proj/.claude/settings.local.json (enabledPlugins)"
has "tg off in /mcp" "$out" "Telegram is switched off for this project in /mcp"
mcp_cfg '[]' '["telegram"]'
eq "tg: a .mcp.json server named telegram isn't it" "$("$DEVBOX" doctor 2>&1 | grep -c 'switched off for this project' || true)" 0
mcp_cfg '[]' '[]'
eq "tg on in /mcp: quiet" "$("$DEVBOX" doctor 2>&1 | grep -c 'switched off for this project' || true)" 0
# session.sh switches it back on at start: only the plugin's entry in disabledMcpServers goes.
eval "$(grep '^TG_MCP_ON=' "$ROOT/session.sh")"
mcp_cfg '["plugin:telegram:telegram","other"]' '["telegram"]'
eq "start: plugin's entry removed, the rest kept" \
  "$(jq -c --arg p "$T/proj" ".projects[\$p] | $TG_MCP_ON | [.disabledMcpServers, .disabledMcpjsonServers]" "$HOME/.claude-devbox/shared/.claude.json" 2>&1)" \
  '[["other"],["telegram"]]'
eq "start: no entry for the project left alone" "$(jq -c "null | $TG_MCP_ON" <<<null 2>&1)" null
# Lasting 409s: another program reads the bot. Not in the daemon's first 2 minutes (the old
# daemon's request still open at Telegram), not without 409s.
l409='2026-10-30T10:00:00 getUpdates 409: another poller holds the token (an old unpatched server.ts?)\n'
out="$(STUB_TG_UP=600 STUB_TG_LOGS="$l409$l409" "$DEVBOX" tg check 2>&1 || true)"
has "tg 409 lasting" "$out" "  --   2 getUpdates 409s in the last 5 min, daemon up 10 min: another program reads this bot"
has "tg 409: faq" "$out" "docs/faq.md: getUpdates 409"
grep -q 'docker logs --since 5m devbox-tg' "$STUB_LOG" && ok "tg 409: last 5 min of logs" || fail "tg 409: last 5 min of logs"
eq "tg 409 just after start: quiet" "$(STUB_TG_UP=60 STUB_TG_LOGS="$l409" "$DEVBOX" tg check 2>&1 | grep -c 'reads this bot' || true)" 0
# Claude Code refused --channels for the account's organization (seen on a workstation): the plugin
# types messages into Claude's terminal instead, so tg check notes it and doesn't fail.
blocked='▎ --channels blocked by org policy (plugin:telegram@claude-plugins-official)\n▎ Have an administrator set channelsEnabled: true in managed settings to enable\n'
out="$(STUB_BOX=1 STUB_OWNER="$T/proj" STUB_RUN=true STUB_PANE="$blocked" "$DEVBOX" tg check 2>&1 || true)"
has "tg channels blocked: noted" "$out" "--   channels blocked by your organization's policy for the account in proj"
has "tg channels blocked: typed instead" "$out" "typed into Claude's terminal"
has "tg channels blocked: who fixes it" "$out" "Organization settings → Claude Code → Channels"
eq "tg channels blocked: no FAIL" "$(grep -c 'FAIL channels blocked' <<<"$out" || true)" 0
grep -q 'capture-pane -p -t claude -S -' "$STUB_LOG" && ok "tg channels: reads Claude's pane" || fail "tg channels: reads Claude's pane"
out="$(STUB_BOX=1 STUB_OWNER="$T/proj" STUB_RUN=true STUB_PANE='  1 more notice hidden\n' STUB_SKIPPED=1 "$DEVBOX" tg check 2>&1 || true)"
has "tg channels skipped (MCP log, banner hidden): noted" "$out" "--   channels blocked by your organization's policy for the account in proj"
grep -q 'mcp-logs-plugin-telegram-telegram' "$STUB_LOG" && ok "tg channels: reads the plugin's MCP log" || fail "tg channels: reads the plugin's MCP log"
eq "tg channels fine: quiet" "$(STUB_BOX=1 STUB_OWNER="$T/proj" STUB_RUN=true STUB_PANE='Reconnected to plugin:telegram:telegram.\n' "$DEVBOX" tg check 2>&1 | grep -c 'channels blocked' || true)" 0
eq "tg no 409: quiet" "$(STUB_TG_UP=600 STUB_TG_LOGS='2026-10-30T10:00:00 polling\n' "$DEVBOX" tg check 2>&1 | grep -c 'reads this bot' || true)" 0
rm -r .claude "$HOME/.claude-devbox/shared/.claude.json" "$HOME/.claude/channels/telegram"

# Project settings: mounts, secrets file, GPUs.
cat >> .devbox.conf <<EOF
RO_MOUNTS=("$T/gone")
ENV_FILE="$T/secrets.env"
GPUS=all
FIREWALL=proxy
EOF
out="$("$DEVBOX" doctor 2>&1 || true)"
has "mount missing: a note, not a failure" "$out" "--   mount $T/gone missing"
has "env file missing" "$out" "FAIL ENV_FILE $T/secrets.env missing"
has "no GPU" "$out" "FAIL GPUs: GPUS=all but nvidia-smi finds none"
has "proxy not running" "$out" "FIREWALL=proxy, devbox-proxy not running: devbox up starts it"
# CAP_ADD/MEMLOCK: only where they matter (more than one NUMA node, or set), with what a failing check needs.
mkdir -p "$T/sys1/devices/system/node/node0" "$T/sys8/devices/system/node/node"{0,1}
eq "numa: one node, settings off: quiet" "$(DEVBOX_SYS="$T/sys1" "$DEVBOX" doctor 2>&1 | grep -c 'NUMA' || true)" 0
out="$(DEVBOX_SYS="$T/sys8" "$DEVBOX" doctor 2>&1 || true)"
has "numa: shown on a NUMA host" "$out" "info NUMA and locked memory (2 NUMA nodes here), for Claude's container, jobs and services: SYS_NICE off, IPC_LOCK off (CAP_ADD), MEMLOCK=off"
has "numa: what numactl needs" "$out" "set_mempolicy: Operation not permitted\" needs CAP_ADD=( SYS_NICE ); ulimit -l 8192 (mlock of a model fails) needs MEMLOCK=unlimited in .devbox.conf"
out="$(printf 'CAP_ADD=( SYS_NICE )\nMEMLOCK=unlimited\n' | cat .devbox.conf - > "$T/numa.conf"; cp .devbox.conf "$T/conf.bak"; cp "$T/numa.conf" .devbox.conf
  DEVBOX_SYS="$T/sys1" "$DEVBOX" doctor 2>&1 || true; cp "$T/conf.bak" .devbox.conf)"
has "numa: set, shown on" "$out" "SYS_NICE on, IPC_LOCK off (CAP_ADD), MEMLOCK=unlimited"
eq "numa: set, nothing needed" "$(grep -c 'needs CAP_ADD\|needs MEMLOCK' <<<"$out" || true)" 0
# A driver update without a reboot: nvidia-smi fails, and so would every --gpus container start;
# they start without GPUs instead, with a warning.
mkdir -p "$T/mismatch"
printf '#!/bin/sh\necho "Failed to initialize NVML: Driver/library version mismatch"\necho "NVML library version: 580.178"\nexit 18\n' > "$T/mismatch/nvidia-smi"
chmod +x "$T/mismatch/nvidia-smi"
out="$(PATH="$T/mismatch:$PATH" "$DEVBOX" doctor 2>&1 || true)"
has "mismatch: doctor warns" "$out" "--   GPUs: NVIDIA driver/library version mismatch (libraries 580.178, loaded kernel module "
has "mismatch: reboot" "$out" "Reboot this machine"
eq "mismatch: not a FAIL" "$(grep -c 'FAIL GPUs' <<<"$out" || true)" 0
printf 'RO_MOUNTS=()\nENV_FILE=\nFIREWALL=0\n' >> .devbox.conf
: > "$STUB_LOG"
out="$(PATH="$T/mismatch:$PATH" "$DEVBOX" up 2>&1)" && ok "mismatch: up starts" || fail "mismatch: up starts: $out"
has "mismatch: up warns" "$out" "devbox: warning: GPUs: NVIDIA driver/library version mismatch (libraries 580.178"
has "mismatch: without GPUs, restart after" "$out" "so proj starts without GPUs (devbox restart after the reboot gives them)"
run="$(grep -- '^docker run -d --name proj ' "$STUB_LOG")"
eq "mismatch: no --gpus" "$(grep -c -- '--gpus' <<<"$run" || true)" 0
has "mismatch: labelled" "$run" "--label devbox.gpus-skipped=1"
: > "$STUB_LOG"
out="$(STUB_RUN_ERR="docker: Error response from daemon: boom" STUB_MADE="$T/made" "$DEVBOX" up 2>&1)" && fail "run fails: up fails" || ok "run fails: up fails"
has "run fails: docker's error shown" "$out" "boom"
has "run fails: created container removed" "$(cat "$STUB_LOG")" "docker rm -f proj"
printf 'RO_MOUNTS=()\nENV_FILE=\nGPUS=none\nROLE=none\n' >> .devbox.conf
has "conda: ROLE=none, none" "$("$DEVBOX" doctor 2>&1)" "ok   conda: none (ROLE=none: the image's python3 and uv)"

# WSL2: live mounts need a shared mount, ipset for FIREWALL=1, Docker Desktop has no live mounts.
eq "not WSL: no WSL lines" "$(grep -c WSL2 <<<"$("$DEVBOX" doctor 2>&1)" || true)" 0
mkdir -p "$T/wsl"
printf '#!/bin/sh\necho 6.6.87.2-microsoft-standard-WSL2\n' > "$T/wsl/uname"
printf '#!/bin/sh\necho "${STUB_PROP:-shared}"\n' > "$T/wsl/findmnt"
chmod +x "$T/wsl/"*
printf 'FIREWALL=1\nGPUS=all\n' >> .devbox.conf
printf '#!/bin/sh\necho "GPU 0: RTX"\n' > "$T/wsl/nvidia-smi"; chmod +x "$T/wsl/nvidia-smi"
out="$(PATH="$T/wsl:$PATH" "$DEVBOX" doctor 2>&1 || true)"
has "wsl shared" "$out" "ok   WSL2: $HOME is on a shared mount"
has "wsl ipset" "$out" "ok   WSL2: the kernel has ipset"
has "wsl gpu note" "$out" "WSL2 GPUs: CUDA works"
out="$(PATH="$T/wsl:$PATH" STUB_PROP=private STUB_NOIPSET=1 "$DEVBOX" doctor 2>&1 || true)"
has "wsl private" "$out" "FAIL WSL2: $HOME is on a private mount"
has "wsl private: fix" "$out" "systemd=true in /etc/wsl.conf"
has "wsl no ipset" "$out" "FAIL WSL2: the kernel has no ipset"
out="$(PATH="$T/wsl:$PATH" STUB_PROP=private STUB_OS="Docker Desktop" "$DEVBOX" doctor 2>&1 || true)"
has "wsl desktop" "$out" "WSL2 with Docker Desktop: devbox mount"
eq "wsl desktop: no propagation fail" "$(grep -c 'private mount' <<<"$out" || true)" 0
printf 'GPUS=none\n' >> .devbox.conf

# SSH for VS Code, GPUs (what GPUS means in CUDA's numbering, who uses which, what the running
# container sees), the container's usage, its ports, Telegram for this project.
mkdir -p "$T/d2" "$T/sshd"; echo 'Port 2222' > "$T/sshd/sshd_config"
printf '#!/bin/sh\ncase "$*" in *":${STUB_LISTEN:-2222} "*) echo "LISTEN 0 128 0.0.0.0:x" ;; esac\n' > "$T/d2/ss"
cat > "$T/d2/nvidia-smi" <<'NV'
#!/bin/sh
case "$*" in
  -L) printf 'GPU 0: RTX A6000 (UUID: GPU-aaa)\nGPU 1: RTX A6000 (UUID: GPU-bbb)\n' ;;
  *) printf '0, NVIDIA RTX A6000, 100, 49140, 3, GPU-aaa\n1, NVIDIA RTX A6000, 20000, 49140, 87, GPU-bbb\n' ;;
esac
NV
printf '#!/bin/sh\n' > "$T/d2/nvidia-ctk"; chmod +x "$T/d2/"*
printf 'GPUS=%s\nPORTS=( 127.0.0.1:6006:6006 )\n' "'\"device=1\"'" >> .devbox.conf
mkdir -p "$HOME/.claude/channels/telegram"; echo 'TELEGRAM_BOT_TOKEN=1:x' > "$HOME/.claude/channels/telegram/.env"
printf '{"42": {"%s": 7}}\n' "$T/proj" > "$HOME/.claude/channels/telegram/topics.json"
out="$(PATH="$T/d2:$PATH" DEVBOX_SSHD_CONFIG="$T/sshd/sshd_config" STUB_BOX=1 STUB_OWNER="$T/proj" STUB_RUN=true "$DEVBOX" doctor 2>&1 || true)"
has "containers: counts" "$out" "info containers: 1 running, 0 stopped (this project in bold)"
has "containers: this project's" "$out" "running     proj"
has "ssh: port for Remote-SSH" "$out" "ok   SSH for VS Code: sshd listens on port 2222: from another machine, Remote-SSH to $(id -un)@"
has "ssh: -p" "$out" " -p 2222, then Dev Containers: Attach to Running Container"
has "ssh: docker context" "$out" "info VS Code on another machine (one step): docker context create "
has "ssh: docker context port" "$out" ":2222, docker context use "
has "ssh: terminal attach" "$out" "info terminal from another machine: ssh -t $(id -un)@"
has "ssh: attach with devbox's path" "$out" " -p 2222 'cd $T/proj && "
has "tg: channels check" "$out" "claude --channels plugin:telegram@claude-plugins-official"
has "tg + token: login fails" "$out" "FAIL Claude login: the devbox login token keeps Telegram off"
echo TG_DAEMON=off >> .devbox.conf
out="$(PATH="$T/d2:$PATH" STUB_BOX=1 STUB_OWNER="$T/proj" STUB_RUN=true "$DEVBOX" doctor 2>&1 || true)"
sed -i '/^TG_DAEMON=off$/d' .devbox.conf
has "TG_DAEMON=off: says so" "$out" "--   Telegram: off (TG_DAEMON=off)"
eq "TG_DAEMON=off: no bot checks" "$(grep -cE 'paired chat|plugin not patched|daemon container|channels plugin:telegram' <<<"$out" || true)" 0
has "gpus: CUDA numbering" "$out" "info GPUS=\"device=1\": host GPU 1 = cuda:0 in the containers"
has "gpu load" "$out" "info GPU 1: NVIDIA RTX A6000, 20000 / 49140 MiB used, 87% busy; devbox: proj"
eq "gpu 0: no devbox user" "$(grep -c 'GPU 0:.*devbox:' <<<"$out" || true)" 0
has "inside: as GPUS says" "$out" "ok   GPUs: proj sees the ones GPUS gives (nvidia-smi in it)"
eq "inside: no cuda list repeating GPUS" "$(grep -c 'info in proj: cuda:' <<<"$out" || true)" 0
eq "one GPU used: no every-GPU line" "$(grep -c 'devbox on every GPU' <<<"$out" || true)" 0
cp .devbox.conf "$T/conf.keep"; echo GPUS=all >> .devbox.conf
out="$(PATH="$T/d2:$PATH" STUB_DEVREQ="-1: " STUB_STOPPED="old-a old-b" STUB_PANE="$blocked" STUB_BOX=1 STUB_OWNER="$T/proj" STUB_RUN=true "$DEVBOX" doctor 2>&1 || true)"
cp "$T/conf.keep" .devbox.conf
has "inside: matched by UUID, not as GPUS says" "$out" "info in proj: cuda:0 = host GPU 1"
has "every GPU: the containers once" "$out" "info devbox on every GPU: proj"
eq "every GPU: not on each GPU line" "$(grep -c 'GPU [01]:.*devbox:' <<<"$out" || true)" 0
has "containers: stopped ones counted" "$out" "info containers: 1 running, 2 stopped (this project in bold); devbox ls lists the stopped ones"
eq "containers: stopped ones not listed" "$(grep -c 'old-a' <<<"$out" || true)" 0
has "channels blocked: noted in doctor" "$out" "channels blocked by your organization's policy"
eq "channels blocked: no hint to try --channels" "$(grep -c 'claude --channels plugin:telegram' <<<"$out" || true)" 0
eq "cgroupfs: no daemon-reload note" "$(grep -c 'daemon-reload' <<<"$out" || true)" 0
# Docker's systemd cgroup driver: a systemctl daemon-reload takes running containers' GPUs away
# (NVIDIA Container Toolkit troubleshooting); nvidia-smi then says "Failed to initialize NVML: Unknown Error".
out="$(PATH="$T/d2:$PATH" STUB_CGROUP=systemd STUB_NVML=1 STUB_BOX=1 STUB_OWNER="$T/proj" STUB_RUN=true "$DEVBOX" doctor 2>&1 || true)"
has "gpu lost: fail" "$out" "FAIL GPUs: proj lost its GPU (nvidia-smi: Failed to initialize NVML: Unknown Error;"
has "gpu lost: fix" "$out" "devbox restart gives it back"
has "systemd cgroups: note" "$out" "--   GPUs: Docker uses the systemd cgroup driver"
has "systemd cgroups: the fix, top level" "$out" '"exec-opts": ["native.cgroupdriver=cgroupfs"] at the top level of /etc/docker/daemon.json'
eq "toolkit config fine: no no-cgroups line" "$(grep -c 'no-cgroups' <<<"$out" || true)" 0
# no-cgroups = true (a rootless-Docker setting) in the NVIDIA runtime's config: with Docker as root
# no container can open its GPU (seen on a workstation: plain docker run --gpus failed the same way).
printf '[nvidia-container-cli]\nldconfig = "@/sbin/ldconfig.real"\n  no-cgroups=true\n' > "$T/nvidia-config.toml"
out="$(PATH="$T/d2:$PATH" DEVBOX_NVIDIA_CONFIG="$T/nvidia-config.toml" STUB_NVML=1 STUB_BOX=1 STUB_OWNER="$T/proj" STUB_RUN=true "$DEVBOX" doctor 2>&1 || true)"
has "no-cgroups: fail" "$out" "FAIL GPUs: no-cgroups = true in $T/nvidia-config.toml"
fix="$(grep -o "sudo sed -i -E '[^']*' $T/nvidia-config.toml" <<<"$out")"
has "no-cgroups: fix" "$fix" "sudo sed -i -E"
eval "${fix#sudo }"
eq "no-cgroups: the fix works on an indented line" "$(grep 'no-cgroups' "$T/nvidia-config.toml")" "  no-cgroups=false"
eq "no-cgroups: restart not offered as the fix" "$(grep -c 'restart gives it back' <<<"$out" || true)" 0
has "container usage" "$out" "info proj: CPU 12.5%, memory 1GiB / 16GiB"
has "port forwarded" "$out" "info port: localhost:6006 → proj:6006"
has "vs code attach" "$out" "Dev Containers: Attach to Running Container → proj"
has "host resources" "$out" "CPUs, load"
has "tg: project topic" "$out" "ok   Telegram: this project has its topic (named proj)"
has "tg: job notices" "$out" "a finished devbox job posts its exit code"
has "tg: settings" "$out" "info Telegram settings: TG_BOT=(empty: the shared bot), TG_DAEMON=auto, JOB_NOTIFY=auto (state: ~/.claude/channels/telegram)"
# The container crashed at start (session.sh under set -e): doctor shows the exit code and its last lines.
out="$(STUB_BOX=1 STUB_OWNER="$T/proj" STUB_EXIT=1 STUB_BOX_LOGS="ln: failed to create symbolic link '/x/.local/share/fish': Permission denied\n" "$DEVBOX" doctor 2>&1 || true)"
has "crashed: fail" "$out" "FAIL proj stopped on its own with exit code 1"
has "crashed: last log lines" "$out" "ln: failed to create symbolic link '/x/.local/share/fish': Permission denied"
out="$(STUB_BOX=1 STUB_OWNER="$T/proj" STUB_EXIT=143 "$DEVBOX" doctor 2>&1 || true)"
has "stopped by devbox stop: not a crash" "$out" "info proj is not running: devbox up"
eq "stopped by devbox stop: no fail" "$(grep -c 'stopped on its own' <<<"$out" || true)" 0
out="$(PATH="$T/d2:$PATH" DEVBOX_SSHD_CONFIG="$T/sshd/sshd_config" STUB_LISTEN=6006 "$DEVBOX" doctor 2>&1 || true)"
has "ssh: nothing listens" "$out" "SSH: nothing listens on port 2222"
has "port taken while stopped" "$out" "FAIL port 6006 is taken on the host"
echo '{}' > "$HOME/.claude/channels/telegram/topics.json"
has "tg: no topic yet" "$("$DEVBOX" doctor 2>&1 || true)" "no topic for this project yet: it opens when its Claude starts"
rm -r "$HOME/.claude/channels/telegram"
printf 'GPUS=none\nPORTS=()\n' >> .devbox.conf

# Outside a project: machine checks only, no container name needed.
out="$(cd / && "$DEVBOX" doctor 2>&1)" && ok "from /: exit 0" || fail "from /: exit 0: $out"
eq "from /: no project checks" "$(grep -c 'conda\|project settings' <<<"$out" || true)" 0
done_
