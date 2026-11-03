# shellcheck shell=bash
# Shared helpers for tests/*.sh: a temp dir, a fake HOME and simple assertions.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVBOX="$ROOT/devbox"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export REAL_HOME="$HOME"; export HOME="$T/home"; mkdir -p "$HOME"
export GIT_ALLOW_PROTOCOL=file   # no network: a role template clone (git@github.com:…) fails at once
unset GITHUB_TOKEN GH_TOKEN               # tests never send a real token anywhere
unset CLAUDE_CONFIG_DIR TELEGRAM_STATE_DIR UV_PYTHON_INSTALL_DIR   # in a devbox container these point at the real Claude home and caches
FAILS=0

ok()   { echo "  ok   $*"; }
fail() { echo "  FAIL $*"; FAILS=$((FAILS + 1)); }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: expected [$3], got [$2]"; fi; }
has()  { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else fail "$1: no [$3] in: $2"; fi; }
done_() { [ "$FAILS" -eq 0 ] || { echo "$FAILS failed"; exit 1; }; }
