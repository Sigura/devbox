#!/usr/bin/env bash
# End-to-end on a real Docker daemon (CI, or locally): build the image, `devbox up` a throwaway
# project and check the user, paths, tools, ownership, VS Code label and, with FIREWALL=1, egress.
# No GPU or Claude login needed. SMOKE_CONDA=1 also installs devbox's real conda (Miniforge, ~130 MB
# download, ~700 MB in the docker volume devbox-conda-<you>; kept if it was there) and builds a conda
# env with it. The project's env volumes and their stamps are removed afterwards.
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
DOTFILES=( $T/smoke.rc .devbox-smoke-missing )
EOF
echo 'alias smoke=true' > "$T/smoke.rc"
NAME=smokeproj

# Telegram daemon with a throwaway bot dir (a real ~/.claude/channels/telegram is never touched).
TG_STATE="$HOME/.claude/channels/telegram-smoketest" TG_SCRIPT="$HOME/.claude/scripts/tg-daemon.ts"
mkdir -p "$TG_STATE" "$(dirname "$TG_SCRIPT")"; echo 'TELEGRAM_BOT_TOKEN=0:smoke' > "$TG_STATE/.env"
made_proxy=""; docker inspect devbox-proxy >/dev/null 2>&1 || made_proxy=1
made_script=""; [ -f "$TG_SCRIPT" ] || { cp "$ROOT/telegram/scripts/tg-daemon.ts" "$TG_SCRIPT"; made_script=1; }
cvol="devbox-conda-$(id -un)"
made_conda=""; docker volume inspect "$cvol" >/dev/null 2>&1 || made_conda=1
cleanup() {
  "$DEVBOX" down >/dev/null 2>&1; docker rm -f devbox-tg-smoketest >/dev/null 2>&1
  docker ps -aq --filter label=devbox.project="$proj" | xargs -r docker rm -f >/dev/null 2>&1
  [ -z "$made_proxy" ] || docker rm -f devbox-proxy >/dev/null 2>&1
  rm -rf "$TG_STATE"; [ -z "$made_script" ] || rm -f "$TG_SCRIPT"
  for v in $(docker volume ls -q --filter label=devbox.project="$proj"); do
    docker volume rm "$v" >/dev/null || true; rm -f "$HOME/.devbox/state/$v.setup"
  done
  [ -z "$made_conda" ] || { docker volume rm "$cvol" >/dev/null 2>&1 || true; rm -f "$HOME/.devbox/state/$cvol.installed"; }   # only one this run made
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
eq "login shell starts in project" "$(ux bash -lc pwd)" "$proj"
has "claude installed" "$(ux bash -lc 'claude --version')" "Claude Code"
has "bun installed" "$(ux bash -lc 'bun --version')" "."
eq "no auto-mode question" "$(ux jq -r .hasSeenAutoDefaultNudge "$HOME/.claude/.claude.json")" true
has "opencode installed" "$(ux bash -lc 'opencode --version')" "."
has "opencode config" "$(ux devbox-opencode-config)" '"autoupdate": false'
has "python3 installed (hooks)" "$(ux python3 --version)" "Python 3"
has "claude takes --append-system-prompt" "$(ux bash -lc 'claude --help')" "--append-system-prompt"
has "rules in the image" "$(ux cat /etc/devbox/CLAUDE.md)" "devbox container"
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

# APPROVALS=allow: managed settings with devbox's PermissionRequest hook, out of Claude's reach.
eq "approver in managed settings" "$(ux python3 -c 'import json; print(json.load(open("/etc/claude-code/managed-settings.json"))["hooks"]["PermissionRequest"][0]["hooks"][0]["command"])')" "/usr/local/bin/devbox-approve allow"
eq "managed settings read-only for Claude" "$(ux sh -c 'echo {} > /etc/claude-code/managed-settings.json 2>/dev/null && echo rw || echo ro')" ro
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

# ENV_SETUP builds the env in a one-off container as you, before the project container starts.
"$DEVBOX" down >/dev/null
env="$T/envs/smokeproj/env"
printf 'CONDA_ENV=%s\nENV_SETUP=%q\n' "$env" 'mkdir -p "$DEVBOX_ENV/bin" && id -un > "$DEVBOX_ENV/built-by"' >> .devbox.conf
"$DEVBOX" up </dev/null >/dev/null 2>&1 || fail "up with ENV_SETUP"
for _ in $(seq 30); do ux tmux has-session -t claude 2>/dev/null && break; sleep 2; done
eq "env built as you" "$(ux cat "$env/built-by" 2>/dev/null)" "$(id -un)"
eq "env owned by you" "$(ux stat -c %u "$env")" "$(id -u)"
[ ! -e "$env" ] && ok "env not on the host (a docker volume)" || fail "env not on the host (a docker volume)"
eq "env visible, writable by default" "$(ux sh -c "cat '$env/built-by' >/dev/null && touch '$env/x' 2>/dev/null && echo rw || echo ro")" rw

# devbox job: own container, same project path, logged, exit code kept.
"$DEVBOX" job -- sh -c 'id -un; touch "$1/job-ran"; exit 3' _ "$proj" >/dev/null
jc="$(docker ps -aq --filter label=devbox.job=1 --filter label=devbox.project="$proj" | head -1)"
eq "job exit code" "$(timeout 120 docker wait "$jc")" 3
[ -f "$proj/job-ran" ] && ok "job wrote into the project" || fail "job wrote into the project"
has "job log" "$(cat "$proj"/.devbox/logs/smokeproj-job-*.log 2>/dev/null)" "$(id -un)"
has "ls lists the job" "$("$DEVBOX" ls)" "exited(3)"
has "jobs: exit code" "$("$DEVBOX" jobs)" "exit 3"
has "job logs: newest" "$("$DEVBOX" job logs)" "$(id -un)"
"$DEVBOX" job --gpus none -- sleep 300 >/dev/null
jid="$("$DEVBOX" jobs | awk '/running/ {print $1}' | head -1)"
has "job stop" "$("$DEVBOX" job stop "${jid##*-job-}")" "stopped $jid (exit"
has "jobs: marked stopped" "$("$DEVBOX" jobs | grep "$jid")" "(stopped)"

# devbox's own conda, for real: the first build that needs conda installs Miniforge into its docker
# volume (release looked up on the host, installer run in a container), then builds the env with it.
if [ "${SMOKE_CONDA:-0}" = 1 ]; then
  "$DEVBOX" down >/dev/null
  cenv="$T/envs/smokeconda/env"
  sed -i '/^CONDA_ENV=/d; /^ENV_SETUP=/d' .devbox.conf
  printf 'name: smoke\nchannels: [conda-forge]\ndependencies:\n  - python=3.11\n  - pip\n' > environment.yaml
  printf 'CONDA_ENV=%s\nENV_SETUP=%q\n' "$cenv" 'conda env create -p "$DEVBOX_ENV" -f environment.yaml' >> .devbox.conf
  out="$("$DEVBOX" up </dev/null 2>&1)" || { fail "up with devbox's conda"; echo "$out"; cat "$proj"/.devbox/logs/{conda,setup}-*.log 2>/dev/null | tail -40; }
  [ -z "$made_conda" ] || has "conda: installed by devbox" "$out" "installing devbox's own conda (Miniforge) into the docker volume $cvol"
  for _ in $(seq 30); do ux tmux has-session -t claude 2>/dev/null && break; sleep 2; done
  ux test -x "$HOME/.devbox/conda/bin/conda" && ok "conda: devbox's conda in the container" || fail "conda: devbox's conda in the container"
  eq "conda: owned by you" "$(ux stat -c %u "$HOME/.devbox/conda/bin/conda")" "$(id -u)"
  [ -n "$made_conda" ] && [ -e "$HOME/.devbox/conda/bin/conda" ] && fail "conda: nothing on the host" || ok "conda: nothing on the host"
  eq "conda: the env is active in shells" "$(ux bash -lc 'python -c "import sys; print(sys.prefix)"')" "$cenv"
  has "conda: its Python" "$(ux bash -lc 'python -V')" "Python 3.11"
  eq "conda: devbox's conda read-only" "$(ux sh -c "touch '$HOME/.devbox/conda/x' 2>/dev/null && echo rw || echo ro")" ro
  has "conda: doctor" "$("$DEVBOX" doctor 2>&1 || true)" "ok   conda: devbox's own"
fi
done_
