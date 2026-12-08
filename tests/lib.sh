# shellcheck shell=bash
# Shared helpers for tests/*.sh: a temp dir, a fake HOME and simple assertions.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVBOX="$ROOT/devbox"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export REAL_HOME="$HOME"; export HOME="$T/home"; mkdir -p "$HOME"
export GIT_ALLOW_PROTOCOL=file   # no network: a role template clone (git@github.com:…) fails at once
unset GITHUB_TOKEN GH_TOKEN               # tests never send a real token anywhere
unset CLAUDE_CONFIG_DIR TELEGRAM_STATE_DIR UV_PYTHON_INSTALL_DIR DEVBOX_PROJECT DEVBOX_IDE_AGENT   # in a devbox container these point at the real Claude home and caches, or refuse devbox
unset DEVBOX_PACKAGE_CACHE DEVBOX_OFFLINE DEVBOX_NO_CACHE   # the container's package cache: conda.sh would install from the real one
FAILS=0

ok()   { echo "  ok   $*"; }
fail() { echo "  FAIL $*"; FAILS=$((FAILS + 1)); }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: expected [$3], got [$2]"; fi; }
has()  { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else fail "$1: no [$3] in: $2"; fi; }
# ctrl_c NAME CMD...: SIGINT to CMD's process group, as a terminal sends it, must end it within 5 s.
# python resets SIGINT, which a background job of this shell would start with ignored.
# The SIGINT goes once the stub docker hangs in `sleep 30`: earlier, a stub command that finishes
# anyway makes bash drop it (it assumes the child handled it), and the test hangs on a slow runner.
ctrl_c() {
  local n="$1" p; shift
  python3 -c 'import os,signal,sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
    "$@" >/dev/null 2>&1 & p=$!
  for _ in $(seq 100); do pgrep -g "$p" -x sleep >/dev/null && break; sleep 0.1; done
  kill -INT -- "-$p"
  for _ in $(seq 25); do kill -0 "$p" 2>/dev/null || break; sleep 0.2; done
  if kill -0 "$p" 2>/dev/null; then fail "$n"; kill -9 -- "-$p"; else ok "$n"; fi
  if pkill -9 -g "$p" 2>/dev/null; then fail "$n: nothing left running"; else ok "$n: nothing left running"; fi
}
done_() { [ "$FAILS" -eq 0 ] || { echo "$FAILS failed"; exit 1; }; }
