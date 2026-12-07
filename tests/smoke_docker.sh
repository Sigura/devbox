#!/usr/bin/env bash
# End-to-end on a real Docker daemon (CI, or locally): build the image, `devbox up` a throwaway
# project and check the user, paths, tools, ownership, VS Code label and, with FIREWALL=1, egress.
# No GPU or Claude login needed. SMOKE_CONDA=1 also has the container install ROLE=ml's real conda
# (Miniforge, ~130 MB download, ~700 MB in the project's docker volume) and a conda env with it.
# The project's volumes are removed afterwards.
# Usage: FIREWALL=0|1|proxy [SMOKE_CONDA=1] tests/smoke_docker.sh
. "$(dirname "$0")/lib.sh"
FIREWALL="${FIREWALL:-0}"
echo "smoke_docker (FIREWALL=$FIREWALL)"
export HOME="$REAL_HOME"   # docker needs the real home (config, credentials)

proj="$T/smokeproj"; mkdir -p "$proj"; cd "$proj" || exit 1; git init -q
cat > .devbox.conf <<EOF
GPUS=none
FIREWALL=$FIREWALL
SHM_SIZE=64m
CLAUDE_ARGS=""
TG_BOT=smoketest
IDE_EXTENSIONS="eamodio.gitlens"
LOGIN_SHELL=zsh
APPROVALS=allow
ROLE=none
DOTFILES=( $T/smoke.rc .devbox-smoke-missing )
RO_MOUNTS=( $HOME/.local/share/devbox-smoke-$$ )
EOF
mkdir -p "$HOME/.local/share/devbox-smoke-$$"   # nested under ~: Docker makes ~/.local/share as root
echo 'alias smoke=true' > "$T/smoke.rc"
NAME=smokeproj

# Telegram daemon with a throwaway bot dir (a real ~/.claude/channels/telegram is never touched).
TG_STATE="$HOME/.claude/channels/telegram-smoketest" TG_SCRIPT="$HOME/.claude/scripts/tg-daemon.ts"
mkdir -p "$TG_STATE" "$(dirname "$TG_SCRIPT")"; echo 'TELEGRAM_BOT_TOKEN=0:smoke' > "$TG_STATE/.env"
made_proxy=""; docker inspect devbox-proxy >/dev/null 2>&1 || made_proxy=1
made_script=""; [ -f "$TG_SCRIPT" ] || { cp "$ROOT/telegram/scripts/tg-daemon.ts" "$TG_SCRIPT"; made_script=1; }
cleanup() {
  "$DEVBOX" down >/dev/null 2>&1; docker rm -f devbox-tg-smoketest >/dev/null 2>&1
  docker ps -aq --filter label=devbox.project="$proj" | xargs -r docker rm -f >/dev/null 2>&1
  [ -z "$made_proxy" ] || docker rm -f devbox-proxy >/dev/null 2>&1
  rm -rf "$TG_STATE" "$HOME/.local/share/devbox-smoke-$$"; [ -z "$made_script" ] || rm -f "$TG_SCRIPT"
  for v in $(docker volume ls -q --filter label=devbox.project="$proj"); do
    docker volume rm "$v" >/dev/null || true
  done
  docker images -q --filter label=devbox.project="$proj" | xargs -r docker rmi -f >/dev/null 2>&1
  rm -rf "$T"
}
trap cleanup EXIT

docker image inspect devbox-claude:latest >/dev/null 2>&1 || "$DEVBOX" build
"$DEVBOX" up </dev/null   # no first-run menus in tests
ux() { docker exec -u "$(id -u)" "$NAME" "$@"; }

for _ in $(seq 60); do ux tmux has-session -t claude 2>/dev/null && break; sleep 2; done
if ux tmux has-session -t claude 2>/dev/null; then ok "tmux session up"; else
  fail "tmux session up"; docker logs "$NAME"; done_; fi

out="$("$DEVBOX" doctor 2>&1 || true)"
has "doctor: docker reachable" "$out" "ok   docker "
grep -q '^  ok   image devbox-claude:latest \(matches\|built after\)' <<<"$out" && ok "doctor: image current" || fail "doctor: image current: $out"
eq "doctor: container as configured" "$(grep -c 'runs with FIREWALL\|is taken by' <<<"$out" || true)" 0
eq "container runs as host user" "$(ux id -un)" "$(id -un)"
eq "tmux server runs as host user" "$(docker exec "$NAME" ps -eo uid=,comm= | awk '$2 ~ /^tmux/ {print $1}' | sort -u)" "$(id -u)"
eq "HOME owned by user" "$(docker exec "$NAME" stat -c %u "$HOME")" "$(id -u)"
eq "home .local/share owned by user (a mount nested in it)" "$(docker exec "$NAME" stat -c %u "$HOME/.local/share")" "$(id -u)"
eq "login shell starts in project" "$(ux bash -lc pwd)" "$proj"
has "claude installed" "$(ux bash -lc 'claude --version')" "Claude Code"
has "bun installed" "$(ux bash -lc 'bun --version')" "."
eq "no auto-mode question" "$(ux jq -r .hasSeenAutoDefaultNudge "$HOME/.claude/.claude.json")" true
has "opencode installed" "$(ux bash -lc 'opencode --version')" "."
has "opencode config" "$(ux devbox-opencode-config)" '"autoupdate": false'
eq "opencode update check off" "$(ux bash -lc 'echo $OPENCODE_DISABLE_AUTOUPDATE')" 1
eq "opencode gate: the plugin the config names is there" "$(ux bash -c 'test -f "$(devbox-opencode-config | jq -r ".plugin[0]")" && echo yes')" yes
has "python3 installed (hooks)" "$(ux python3 --version)" "Python 3"
has "claude takes --append-system-prompt" "$(ux bash -lc 'claude --help')" "--append-system-prompt"
has "rules in the image" "$(ux cat /etc/devbox/CLAUDE.md)" "devbox container"
has "help text in the image" "$(ux cat /usr/local/share/devbox/help.txt)" "mount SRC [rw]"
has "docs in the image" "$(ux ls /usr/local/share/devbox/docs)" "faq.md"
has "telegram setup in the image" "$(ux sh -c 'command -v tg-setup.sh; ls /usr/local/share/devbox/')" "settings.telegram.json"
has "jq in the image" "$(ux jq --version)" "jq-"
has "uv in the image" "$(ux bash -lc 'uv --version')" "uv 0."
# uv fetches a Python the image lacks (CI's base has no 3.10) through the allowlist / proxy.
has "uv venv downloads Python" "$(ux bash -lc 'uv venv -q -p 3.10 /tmp/uv-smoke && /tmp/uv-smoke/bin/python -V' 2>&1)" "Python 3.10"
has "uv Python on the cache volume" "$(ux bash -lc 'ls "$UV_PYTHON_INSTALL_DIR"')" "cpython-3.10"
[ "$FIREWALL" != proxy ] || has "proxy let uv's Python mirror through" "$(cat "$HOME/.devbox/proxy/proxy.log")" "ALLOW $NAME CONNECT releases.astral.sh:443"
ux touch "$proj/made-inside"
eq "files owned by host user" "$(stat -c %u "$proj/made-inside")" "$(id -u)"
eq "git hooks read-only" "$(ux sh -c "touch '$proj/.git/hooks/x' 2>/dev/null && echo rw || echo ro")" ro
has "VS Code remoteUser label" "$(docker inspect -f '{{index .Config.Labels "devcontainer.metadata"}}' "$NAME")" "\"remoteUser\":\"$(id -un)\""
meta="$(docker inspect -f '{{index .Config.Labels "devcontainer.metadata"}}' "$NAME")"
eq "label: extensions + sync after attach" "$(python3 -c 'import json,sys; m=json.loads(sys.argv[1])[0]; print(m["customizations"]["vscode"]["extensions"], m["postAttachCommand"])' "$meta")" "['eamodio.gitlens'] devbox-ide-sync"
ux test -x /usr/local/bin/devbox-ide-sync && ok "devbox-ide-sync in the image" || fail "devbox-ide-sync in the image"
ux pgrep -f 'devbox-ide-sync --watch' >/dev/null && ok "extension sync waits for an IDE" || fail "extension sync waits for an IDE"
eq "Cursor server dir owned by you" "$(ux stat -c %u "$HOME/.cursor-server")" "$(id -u)"
# LOGIN_SHELL=zsh + DOTFILES; the tools rc files init are in the image.
eq "login shell zsh" "$(ux getent passwd "$(id -u)" | cut -d: -f7)" /usr/bin/zsh
eq "zsh login shell starts in project" "$(ux zsh -lc pwd)" "$proj"
eq "interactive zsh: no first-run menu" "$(ux timeout 20 zsh -ic 'echo ok' </dev/null 2>/dev/null)" ok
eq "dotfile mounted read-only" "$(ux sh -c "cat '$T/smoke.rc' >/dev/null && touch '$T/smoke.rc' 2>/dev/null && echo rw || echo ro")" ro
# LOGIN_SHELL=fish reads the same setup from /etc/fish/conf.d (profile.fish).
eq "fish starts in project" "$(ux fish -lc pwd)" "$proj"
eq "fish gets devbox's env" "$(ux fish -lc 'echo $UV_LINK_MODE $CONDA_AUTO_ACTIVATE')" "copy false"
for t in starship fzf zoxide direnv bat rg fd fish nvim eza atuin; do
  if ux sh -c "command -v $t" >/dev/null; then ok "$t in the image"; else fail "$t in the image"; fi
done
if ux fzf --zsh >/dev/null; then ok "fzf has --zsh"; else fail "fzf has --zsh"; fi

# APPROVALS=allow: devbox's PermissionRequest hook, out of Claude's reach, passed with --settings.
eq "approver in its settings" "$(ux python3 -c 'import json; print(json.load(open("/etc/devbox/approvals.json"))["hooks"]["PermissionRequest"][0]["hooks"][0]["command"])')" "/usr/local/bin/devbox-approve allow"
eq "approver settings read-only for Claude" "$(ux sh -c 'echo {} > /etc/devbox/approvals.json 2>/dev/null && echo rw || echo ro')" ro
has "claude gets the approver settings" "$(ux tmux display -p -t claude:0 '#{pane_start_command}')" "--settings /etc/devbox/approvals.json"
has "approver answers" "$(echo '{"tool_name":"Read","tool_input":{"file_path":"x"}}' | docker exec -i -u "$(id -u)" "$NAME" /usr/local/bin/devbox-approve allow)" '"behavior": "allow"'

eq "no capabilities left" "$(ux sh -c 'grep CapEff /proc/self/status' | awk '{print $2}')" 0000000000000000

# Telegram: daemon container up, its socket reachable from the project container.
eq "tg daemon container running" "$(docker inspect -f '{{.State.Running}}' devbox-tg-smoketest 2>/dev/null)" true
for _ in $(seq 30); do [ -S "$TG_STATE/daemon.sock" ] && break; sleep 1; done
[ -S "$TG_STATE/daemon.sock" ] && ok "tg socket on the host" || { fail "tg socket on the host"; docker logs devbox-tg-smoketest; }
eq "tg daemon runs as host user" "$(docker exec devbox-tg-smoketest ps -C bun -o uid= | sort -u | tr -d ' ')" "$(id -u)"
has "project uses external daemon" "$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$NAME")" "TG_DAEMON_EXTERNAL=1"
eq "project reaches the daemon socket" "$(ux bun -e 'require("net").connect(process.argv[1]).on("connect",()=>{console.log("ok");process.exit(0)}).on("error",e=>{console.log(e.code);process.exit(1)})' "$TG_STATE/daemon.sock")" ok
marker="devbox-smoke-$$"; ux touch "$HOME/.claude/$marker"
[ -f "$HOME/.claude-devbox/shared/$marker" ] && [ ! -e "$HOME/.claude/$marker" ] \
  && ok "Claude home apart from the host" || fail "Claude home apart from the host"
rm -f "$HOME/.claude-devbox/shared/$marker" "$HOME/.claude/$marker"
eq "claude scripts dir read-only" "$(ux sh -c "touch '$TG_SCRIPT' 2>/dev/null && echo rw || echo ro")" ro

if [ "$FIREWALL" = proxy ]; then
  if ux curl -fsS -m 8 -o /dev/null https://example.com 2>/dev/null; then fail "proxy blocks example.com"; else ok "proxy blocks example.com"; fi
  if ux curl -sS -m 15 -o /dev/null https://api.anthropic.com; then ok "proxy allows api.anthropic.com"; else fail "proxy allows api.anthropic.com"; fi
  if ux curl -sS -m 8 -o /dev/null --noproxy '*' https://api.anthropic.com 2>/dev/null; then fail "no way around the proxy"; else ok "no way around the proxy"; fi
  if ux getent hosts example.com >/dev/null 2>&1; then fail "no DNS out of the container"; else ok "no DNS out of the container"; fi
  has "proxy logs the denial" "$(cat "$HOME/.devbox/proxy/proxy.log")" "DENY $NAME CONNECT example.com:443"
  "$DEVBOX" net allow example.com >/dev/null
  if ux curl -fsS -m 15 -o /dev/null https://example.com; then ok "net allow applies at once"; else fail "net allow applies at once"; fi
elif [ "$FIREWALL" = 1 ]; then
  if ux curl -sS -m 8 -o /dev/null https://example.com 2>/dev/null; then fail "blocks example.com"; else ok "blocks example.com"; fi
  if ux curl -sS -m 15 -o /dev/null https://api.anthropic.com; then ok "allows api.anthropic.com"; else fail "allows api.anthropic.com"; fi
  if ux curl -sS -m 15 -o /dev/null https://api.telegram.org; then ok "allows api.telegram.org"; else fail "allows api.telegram.org"; fi
else
  if ux curl -sS -m 15 -o /dev/null https://example.com; then ok "open egress"; else fail "open egress"; fi
fi

# docker stop's SIGTERM reaches your processes: tini (root) needs KILL to signal another uid.
"$DEVBOX" stop >/dev/null
eq "stop: tini forwards the signal" "$(docker logs "$NAME" 2>&1 | grep -c 'forwarding signal' || true)" 0
"$DEVBOX" up </dev/null >/dev/null
for _ in $(seq 30); do ux tmux has-session -t claude 2>/dev/null && break; sleep 2; done
ux tmux has-session -t claude 2>/dev/null && ok "stop + up restarts" || fail "stop + up restarts"

# devbox job: own container, same project path, logged; when it ends, its watcher removes the
# container and keeps how it ended next to the log. job_done waits for that and prints the job's name.
job_done() {
  local j; j="$(grep -o 'smokeproj-job-[0-9-]*[0-9]' <<<"$1" | head -1)"
  for _ in $(seq 120); do [ -f "$proj/.devbox/logs/$j.state" ] && ! docker inspect "$j" >/dev/null 2>&1 && break; sleep 1; done
  echo "$j"
}
j="$(job_done "$("$DEVBOX" job -- sh -c 'id -un; touch "$1/job-ran"; exit 3' _ "$proj")")"
eq "job exit code" "$(cut -d' ' -f1 "$proj/.devbox/logs/$j.state" 2>/dev/null)" 3
eq "job container removed when it ends" "$(docker ps -aq --filter "name=^$j\$")" ""
[ -f "$proj/job-ran" ] && ok "job wrote into the project" || fail "job wrote into the project"
has "job log" "$(cat "$proj"/.devbox/logs/smokeproj-job-*.log 2>/dev/null)" "$(id -un)"
has "jobs: exit code" "$("$DEVBOX" jobs)" "exit 3"
has "job logs: newest" "$("$DEVBOX" job logs)" "$(id -un)"
"$DEVBOX" job --gpus none -- sleep 300 >/dev/null
jid="$("$DEVBOX" jobs | awk '/running/ {print $1}' | head -1)"
has "ls lists a running job" "$("$DEVBOX" ls)" "$jid"
has "job stop" "$("$DEVBOX" job stop "${jid##*-job-}")" "stopped $jid (exit"
has "jobs: marked stopped" "$("$DEVBOX" jobs | grep "$jid")" "(stopped)"

# CAP_ADD/MEMLOCK (docs/jobs.md): the job's command, as the user, holds SYS_NICE (bit 23 of CapAmb)
# and an unlimited memlock; without them, neither.
numa_job() { job_done "$("$DEVBOX" job -- sh -c 'id -un; grep CapAmb /proc/self/status; echo "memlock $(ulimit -l)"')" >/dev/null; "$DEVBOX" job logs; }
out="$(numa_job)"
has "numa off: no ambient caps" "$out" "CapAmb:	0000000000000000"
has "numa off: Docker's memlock" "$out" "memlock 8192"
cp .devbox.conf "$T/conf.bak"; printf 'CAP_ADD=( SYS_NICE )\nMEMLOCK=unlimited\n' >> .devbox.conf
out="$(numa_job)"
has "numa: the user's command" "$out" "$(id -un)"
has "numa: SYS_NICE ambient" "$out" "CapAmb:	0000000000800000"
has "numa: memlock unlimited" "$out" "memlock unlimited"
cp "$T/conf.bak" .devbox.conf

# APT_PACKAGES: restart builds the project's image FROM the base; the container and jobs run on it.
echo 'APT_PACKAGES=( figlet )' >> .devbox.conf
out="$("$DEVBOX" restart </dev/null 2>&1)" || { fail "apt: restart"; tail -30 <<<"$out"; }
has "apt: restart builds the project image" "$out" "building devbox-claude-smokeproj:"
for _ in $(seq 30); do ux tmux has-session -t claude 2>/dev/null && break; sleep 2; done
has "apt: package in the container" "$(ux sh -c 'command -v figlet')" "figlet"
has "apt: user still made at start" "$(ux id -un)" "$(id -un)"
has "apt: ls says current" "$("$DEVBOX" ls | grep "^$NAME ")" "current"
has "apt: images lists it" "$("$DEVBOX" images)" "devbox-claude-smokeproj:"
has "apt: doctor" "$("$DEVBOX" doctor 2>&1 || true)" "ok   project image devbox-claude-smokeproj:"
out="$("$DEVBOX" restart </dev/null 2>&1)" || { fail "apt: restart again"; tail -30 <<<"$out"; }
eq "apt: same spec, not built again" "$(grep -c 'building devbox-claude-smokeproj' <<<"$out" || true)" 0
job_done "$("$DEVBOX" job -- sh -c 'command -v figlet')" >/dev/null
has "apt: jobs run on it" "$("$DEVBOX" job logs)" "figlet"

# ROLE=ml's conda, for real: the container installs Miniforge into the project's volume on its first
# start, then the env from environment.yaml; Claude can write it, jobs only read it.
if [ "${SMOKE_CONDA:-0}" = 1 ]; then
  "$DEVBOX" down >/dev/null
  dconda="$HOME/.devbox/conda" cenv="$HOME/.devbox/conda/envs/smokeproj"
  sed -i 's/^ROLE=none$/ROLE=ml/' .devbox.conf
  printf 'name: smoke\nchannels: [conda-forge]\ndependencies:\n  - python=3.11\n  - pip\n' > environment.yaml
  out="$("$DEVBOX" up </dev/null 2>&1)" || { fail "up with ROLE=ml"; echo "$out"; }
  has "conda: up says the container installs it" "$out" "the container installs conda (Miniforge) and the project env on its first start"
  for _ in $(seq 300); do [ -f .devbox/conda-env.sha256 ] && break; sleep 2; done
  [ -f .devbox/conda-env.sha256 ] && ok "conda: installed by the container" || { fail "conda: installed by the container"; tail -40 .devbox/logs/conda-*.log; }
  for _ in $(seq 30); do ux tmux has-session -t claude 2>/dev/null && break; sleep 2; done
  eq "conda: owned by you" "$(ux stat -c %u "$dconda/bin/conda")" "$(id -u)"
  [ ! -e "$cenv" ] && ok "conda: nothing on the host" || fail "conda: nothing on the host"
  eq "conda: the env is active in shells" "$(ux bash -lc 'python -c "import sys; print(sys.prefix)"')" "$cenv"
  has "conda: its Python" "$(ux bash -lc 'python -V')" "Python 3.11"
  eq "conda: writable by Claude" "$(ux sh -c "touch '$dconda/x' 2>/dev/null && echo rw || echo ro")" rw
  job_done "$("$DEVBOX" job -- sh -c "touch '$dconda/y' 2>/dev/null && echo job-rw || echo job-ro; python -V")" >/dev/null
  has "conda: read-only in jobs" "$("$DEVBOX" job logs)" "job-ro"
  has "conda: the env in jobs" "$("$DEVBOX" job logs)" "Python 3.11"
  has "conda: doctor" "$("$DEVBOX" doctor 2>&1 || true)" "ok   conda: the project's own"
  printf '  - pyyaml\n' >> environment.yaml
  has "conda: doctor sees changed deps" "$("$DEVBOX" doctor 2>&1 || true)" "conda env: environment.yaml changed"
  ux bash -lc 'devbox-conda update' >/dev/null 2>&1 || fail "conda: devbox-conda update"   # what devbox sh -c runs, without a TTY
  has "conda: updated" "$(ux bash -lc 'python -c "import yaml; print(yaml.__name__)"')" "yaml"
  has "conda: doctor after update" "$("$DEVBOX" doctor 2>&1 || true)" "ok   conda: the project's own"
fi
done_
