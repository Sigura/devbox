#!/usr/bin/env bash
# Runs as the user: starts tmux session "claude" with tg-claude.sh in window 0 and keeps the
# container alive while tmux lives. When claude exits for good, the window drops to a shell.
set -euo pipefail
export HOME="${HOME:-/home/$DEVBOX_USER}" USER="$DEVBOX_USER"
# Your login shell (LOGIN_SHELL) for tmux windows and Claude's Bash tool
SHELL="$(getent passwd "$(id -u)" | cut -d: -f7)"; export SHELL="${SHELL:-/bin/bash}"
set +u; . /etc/profile.d/devbox.sh; set -u  # conda scripts are not nounset-safe
cd "$DEVBOX_PROJECT"

args=()
[ -n "${DEVBOX_TG_BOT:-}" ] && args+=(-s "$DEVBOX_TG_BOT")
# shellcheck disable=SC2206  # flags are simple words, split on purpose
args+=(${DEVBOX_CLAUDE_ARGS:-} ${DEVBOX_RESUME:-})
# Container defaults for Claude (devbox-rules.md); project and user CLAUDE.md take precedence.
rules="${DEVBOX_RULES:-/etc/devbox/CLAUDE.md}"
[ "$rules" != none ] && [ -f "$rules" ] && args+=(--append-system-prompt "$(cat "$rules")")

# VS Code / Cursor extensions for whichever IDE attaches (ide-sync.sh)
[ -z "${DEVBOX_IDE_EXTENSIONS:-}" ] || { devbox-ide-sync --watch >/dev/null 2>&1 & }

# Claude Code's Bash tool needs bash or zsh: with fish, Claude gets bash (profile.sh, ~/.bashrc).
claude_shell="$SHELL"; [ "${SHELL##*/}" != fish ] || claude_shell=/bin/bash
# Window 0 runs under bash whatever the login shell (several args: tmux execs them directly).
tmux new-session -d -s claude -n claude -c "$DEVBOX_PROJECT" bash -c \
  "SHELL=$(printf '%q' "$claude_shell") tg-claude.sh $(printf '%q ' "${args[@]}"); echo 'claude stopped; this is a shell'; exec $(printf '%q' "$SHELL") -l"

while tmux has-session -t claude 2>/dev/null; do sleep 10; done
