#!/usr/bin/env bash
# Runs claude with the Telegram channel and relaunches it when the bot's
# /restart command asks for it. Extra args are passed through to claude.
# -s <name> uses a separate bot (own token and allowlist) in channels/telegram-<name>.
set -euo pipefail

if [ "${1:-}" = -s ]; then
  [ -n "${2:-}" ] || { echo "tg-claude: -s needs a name" >&2; exit 1; }
  export TELEGRAM_STATE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/channels/telegram-$2"
  shift 2
fi

STATE_DIR="${TELEGRAM_STATE_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/channels/telegram}"
# Keyed by host name + pid: several wrappers share one state dir (one bot, a topic per session),
# including wrappers in devbox containers, where pids repeat across containers.
WRAPPER_ID="${HOSTNAME:-$(hostname)}-$$"
RESTART_FILE="$STATE_DIR/restart-$WRAPPER_ID"
RESTARTED_FILE="$STATE_DIR/restarted-$WRAPPER_ID"

command -v claude >/dev/null || { echo "tg-claude: claude not found in PATH" >&2; exit 1; }
[ -d "$STATE_DIR" ] || { echo "tg-claude: $STATE_DIR missing — run TELEGRAM_STATE_DIR=$STATE_DIR claude, then /telegram:configure <token>" >&2; exit 1; }

export TG_CLAUDE_WRAPPER="$WRAPPER_ID"
rm -f "$RESTART_FILE"
extra=()

# A --continue or --resume <id> from the caller (devbox restart passes --continue) picks the first
# session only: on a relaunch the restart mode picks it, or /new would come back to the same one.
args=("$@")
relaunch=()
while [ $# -gt 0 ]; do
  case "$1" in
    -c|--continue) ;;
    -r|--resume) shift ;;
    *) relaunch+=("$1") ;;
  esac
  [ $# -eq 0 ] || shift
done

while true; do
  echo "tg-claude: starting claude ${extra[*]:-}"
  status=0
  claude --channels plugin:telegram@claude-plugins-official "${extra[@]}" "${args[@]}" || status=$?
  args=("${relaunch[@]}")

  if [ ! -f "$RESTART_FILE" ]; then
    echo "tg-claude: claude exited ($status), not restarting"
    exit "$status"
  fi

  read -r mode chat_id session_id < "$RESTART_FILE"
  rm -f "$RESTART_FILE"
  echo "$chat_id" > "$RESTARTED_FILE"
  case "$mode" in
    continue) extra=(--continue) ;;
    resume) extra=(--resume "$session_id") ;;
    *) extra=() ;;
  esac
  echo "tg-claude: restart requested ($mode)"
done
