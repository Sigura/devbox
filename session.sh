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
# Claude's folder-trust question would stop a fresh container until you attach: the container is the
# sandbox, so its project folder is trusted up front (only that path; written only when not yet set).
trust_project() {
  local cfg="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" tmp
  [ -f "$cfg" ] || echo '{"hasCompletedOnboarding": true}' > "$cfg"
  jq -e --arg p "$DEVBOX_PROJECT" '.projects[$p].hasTrustDialogAccepted == true' "$cfg" >/dev/null 2>&1 && return 0
  tmp="$cfg.devbox.$$"
  if jq --arg p "$DEVBOX_PROJECT" '.projects[$p].hasTrustDialogAccepted = true' "$cfg" > "$tmp" 2>/dev/null; then
    chmod --reference="$cfg" "$tmp"; mv "$tmp" "$cfg"
  else rm -f "$tmp"; fi   # unreadable JSON: leave it, Claude asks as before
}
trust_project || true

# Window 0 runs under bash whatever the login shell (several args: tmux execs them directly).
tmux new-session -d -s claude -n claude -c "$DEVBOX_PROJECT" bash -c \
  "SHELL=$(printf '%q' "$claude_shell") tg-claude.sh $(printf '%q ' "${args[@]}"); echo 'claude stopped; this is a shell'; exec $(printf '%q' "$SHELL") -l"

while tmux has-session -t claude 2>/dev/null; do sleep 10; done
