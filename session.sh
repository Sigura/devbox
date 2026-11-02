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
# The env build failed (env_failed): Claude is the one to fix it.
if [ -n "${DEVBOX_ENV_FAILED:-}" ]; then
  { [ ! -f "$rules" ] || cat "$rules"
    echo "- The project env's build failed (ENV_SETUP, log: $DEVBOX_ENV_FAILED), so the env may be missing or partial. Tell the user, read the log and fix it: install into the env, and put lasting deps in the project's files."
  } > /tmp/devbox-rules.md
  rules=/tmp/devbox-rules.md
fi
[ "$rules" != none ] && [ -f "$rules" ] && args+=(--append-system-prompt "$(cat "$rules")")
# GH_PR=on: devbox-gh, PRs through the host's server (gh-mcp.py). Last: --mcp-config takes several values.
if [ -n "${DEVBOX_GH_SOCK:-}" ]; then
  jq -n --arg s "$DEVBOX_GH_SOCK" '{mcpServers: {"devbox-gh": {command: "devbox-gh-mcp", args: ["bridge", $s]}}}' > /tmp/devbox-gh-mcp.json
  args+=(--mcp-config /tmp/devbox-gh-mcp.json)
fi

# VS Code / Cursor extensions for whichever IDE attaches (ide-sync.sh)
[ -z "${DEVBOX_IDE_EXTENSIONS:-}" ] || { devbox-ide-sync --watch >/dev/null 2>&1 & }

# AGENT=opencode: OpenCode in window 0 instead of Claude Code, configured by devbox-opencode-config.
if [ "${DEVBOX_AGENT:-claude}" = opencode ]; then
  OPENCODE_CONFIG_CONTENT="$(DEVBOX_RULES="$rules" devbox-opencode-config)"; export OPENCODE_CONFIG_CONTENT
  oc=()
  case "${DEVBOX_RESUME:-}" in --continue) oc=(--continue) ;; --resume\ *) oc=(--session "${DEVBOX_RESUME#--resume }") ;; esac
  tmux new-session -d -s claude -n opencode -c "$DEVBOX_PROJECT" bash -c \
    "opencode $(printf '%q ' "${oc[@]}"); echo 'opencode stopped; this is a shell'; exec $(printf '%q' "$SHELL") -l"
  while tmux has-session -t claude 2>/dev/null; do sleep 10; done
  exit 0
fi

# Claude Code's Bash tool needs bash or zsh: with fish, Claude gets bash (profile.sh, ~/.bashrc).
claude_shell="$SHELL"; [ "${SHELL##*/}" != fish ] || claude_shell=/bin/bash
# Edits this project's entry in Claude's config with a jq filter on .projects[$p], written only when
# it changes (same mode; unreadable JSON is left alone).
claude_cfg_jq() {
  local cfg="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" tmp
  [ -f "$cfg" ] || echo '{"hasCompletedOnboarding": true}' > "$cfg"
  tmp="$cfg.devbox.$$"
  if jq --arg p "$DEVBOX_PROJECT" "$1" "$cfg" > "$tmp" 2>/dev/null \
     && ! jq -e --slurpfile a "$cfg" '. == $a[0]' "$tmp" >/dev/null 2>&1; then
    chmod --reference="$cfg" "$tmp"; mv "$tmp" "$cfg"
  else rm -f "$tmp"; fi
}
claude_cfg_edit() { claude_cfg_jq ".projects[\$p] |= ($1)"; }
# Claude's folder-trust question would stop a fresh container until you attach: the container is the
# sandbox, so its project folder is trusted up front (only that path).
claude_cfg_edit '(. // {}) | .hasTrustDialogAccepted = true' || true
# "Make auto mode your default permission mode?" would stop it the same way; devbox sets the mode.
claude_cfg_jq '.hasSeenAutoDefaultNudge = true' || true
# With Telegram, its MCP server switched off for this project in /mcp (it can be, after channels
# failed once) keeps the topic closed for good: switch it back on. TG_DAEMON=off is the way to
# run a project without Telegram. /mcp's switch-off adds "plugin:telegram:telegram" to the
# project's disabledMcpServers (disabledMcpjsonServers is the project's .mcp.json servers: not ours).
# One line: tests/test_doctor.sh runs it.
TG_MCP_ON='if (.disabledMcpServers | type) == "array" then .disabledMcpServers -= ["plugin:telegram:telegram"] else . end'
[ "${TG_DAEMON_EXTERNAL:-}" != 1 ] || claude_cfg_edit "$TG_MCP_ON" || true

# Window 0 runs under bash whatever the login shell (several args: tmux execs them directly).
tmux new-session -d -s claude -n claude -c "$DEVBOX_PROJECT" bash -c \
  "SHELL=$(printf '%q' "$claude_shell") tg-claude.sh $(printf '%q ' "${args[@]}"); echo 'claude stopped; this is a shell'; exec $(printf '%q' "$SHELL") -l"

while tmux has-session -t claude 2>/dev/null; do sleep 10; done
