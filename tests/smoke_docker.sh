#!/usr/bin/env bash
# End-to-end on a real Docker daemon (CI, or locally): build the image, `devbox up` a throwaway
# project and check the user, paths, tools, ownership, VS Code label and, with FIREWALL=1, egress.
# No GPU, no conda, no Claude login needed. Usage: FIREWALL=0|1 tests/smoke_docker.sh
. "$(dirname "$0")/lib.sh"
FIREWALL="${FIREWALL:-0}"
echo "smoke_docker (FIREWALL=$FIREWALL)"
export HOME="$REAL_HOME"   # docker needs the real home (config, credentials)

proj="$T/smokeproj"; mkdir -p "$proj" "$T/conda"; cd "$proj" || exit 1; git init -q
cat > .devbox.conf <<EOF
GPUS=none
FIREWALL=$FIREWALL
CONDA_ROOT=$T/conda
CONDA_ENV=base
SHM_SIZE=64m
CLAUDE_ARGS=""
EOF
NAME=smokeproj
trap '"$DEVBOX" down >/dev/null 2>&1; rm -rf "$T"' EXIT

docker image inspect devbox-claude:latest >/dev/null 2>&1 || "$DEVBOX" build
"$DEVBOX" up
ux() { docker exec -u "$(id -u)" "$NAME" "$@"; }

for _ in $(seq 60); do ux tmux has-session -t claude 2>/dev/null && break; sleep 2; done
if ux tmux has-session -t claude 2>/dev/null; then ok "tmux session up"; else
  fail "tmux session up"; docker logs "$NAME"; done_; fi

eq "container runs as host user" "$(ux id -un)" "$(id -un)"
eq "tmux runs as host user" "$(docker top "$NAME" -eo user,args | awk '/tmux/ && !/has-session/ {print $1; exit}')" "$(id -un)"
eq "HOME owned by user" "$(docker exec "$NAME" stat -c %u "$HOME")" "$(id -u)"
eq "login shell starts in project" "$(ux bash -lc pwd)" "$proj"
has "claude installed" "$(ux bash -lc 'claude --version')" "Claude Code"
has "bun installed" "$(ux bash -lc 'bun --version')" "."
ux touch "$proj/made-inside"
eq "files owned by host user" "$(stat -c %u "$proj/made-inside")" "$(id -u)"
eq "git hooks read-only" "$(ux sh -c "touch '$proj/.git/hooks/x' 2>/dev/null && echo rw || echo ro")" ro
has "VS Code remoteUser label" "$(docker inspect -f '{{index .Config.Labels "devcontainer.metadata"}}' "$NAME")" "\"remoteUser\":\"$(id -un)\""
eq "no capabilities left" "$(ux sh -c 'grep CapEff /proc/self/status' | awk '{print $2}')" 0000000000000000

if [ "$FIREWALL" = 1 ]; then
  if ux curl -sS -m 8 -o /dev/null https://example.com 2>/dev/null; then fail "blocks example.com"; else ok "blocks example.com"; fi
  if ux curl -sS -m 15 -o /dev/null https://api.anthropic.com; then ok "allows api.anthropic.com"; else fail "allows api.anthropic.com"; fi
  if ux curl -sS -m 15 -o /dev/null https://api.telegram.org; then ok "allows api.telegram.org"; else fail "allows api.telegram.org"; fi
else
  if ux curl -sS -m 15 -o /dev/null https://example.com; then ok "open egress"; else fail "open egress"; fi
fi

"$DEVBOX" stop >/dev/null && "$DEVBOX" up >/dev/null
for _ in $(seq 30); do ux tmux has-session -t claude 2>/dev/null && break; sleep 2; done
ux tmux has-session -t claude 2>/dev/null && ok "stop + up restarts" || fail "stop + up restarts"
done_
