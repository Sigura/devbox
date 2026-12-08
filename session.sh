#!/usr/bin/env bash
# Runs as the user: starts tmux session "claude" with Claude in window 0 and keeps the
# container alive while tmux lives. When claude exits for good, the window drops to a shell.
set -euo pipefail
export HOME="${HOME:-/home/$DEVBOX_USER}" USER="$DEVBOX_USER"
# Your login shell (LOGIN_SHELL) for tmux windows and Claude's Bash tool
SHELL="$(getent passwd "$(id -u)" | cut -d: -f7)"; export SHELL="${SHELL:-/bin/bash}"
set +u; . /etc/profile.d/devbox.sh; set -u  # conda scripts are not nounset-safe
cd "$DEVBOX_PROJECT"

args=()
# Telegram (tg-claude.sh: --channels, /restart) only when devbox up started its daemon for this
# container: before devbox tg setup, tg-claude.sh exits on the missing bot folder and Claude never
# starts; with TG_DAEMON=off or a TG_BOT not set up yet there is no Telegram either.
# One line: tests/test_tg_cli.sh runs it.
launcher() { if [ "${TG_DAEMON_EXTERNAL:-}" = 1 ]; then echo "tg-claude.sh${DEVBOX_TG_BOT:+ -s $DEVBOX_TG_BOT}"; else echo claude; fi; }
# restart/upgrade pass --continue, but with no earlier session of this folder in this Claude home (a new
# CLAUDE_HOME=container one, say) Claude exits "No conversation found to continue": start fresh instead.
# One line: tests/test_tg_cli.sh runs it. Claude names the folder by its path, non-alphanumerics as -.
has_session() { compgen -G "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/${1//[^a-zA-Z0-9]/-}/*.jsonl" >/dev/null; }
# OpenCode's latest top-level session of the folder, read before it starts: its first start after the folder's
# first commit moves the sessions to a new project, all with one update time, and --continue then opens the oldest.
# One line: tests/test_tg_cli.sh runs it.
oc_last() { local db="${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db"; [ ! -f "$db" ] || python3 -I -c 'import sqlite3, sys; r = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True).execute("select id from session where directory = ? and parent_id is null and time_archived is null order by time_updated desc, time_created desc limit 1", (sys.argv[2],)).fetchone(); print(r[0] if r else "")' "$db" "$1"; }
resume="${DEVBOX_RESUME:-}"
[ "$resume" != --continue ] || has_session "$DEVBOX_PROJECT" || resume=""
# shellcheck disable=SC2206  # flags are simple words, split on purpose
args+=(${DEVBOX_CLAUDE_ARGS:-} $resume)
# APPROVALS: entrypoint.sh's PermissionRequest hook answers the prompts bypass mode still shows.
[ ! -f /etc/devbox/approvals.json ] || args+=(--settings /etc/devbox/approvals.json)
# Container defaults for Claude (devbox-rules.md); project and user CLAUDE.md take precedence.
# Read when window 0 starts Claude, after the conda install below may have added to it.
rules="${DEVBOX_RULES:-/etc/devbox/CLAUDE.md}"
if [ "$rules" != none ] && [ -f "$rules" ]; then cp "$rules" /tmp/devbox-rules.md; else : > /tmp/devbox-rules.md; fi
# The role's own rules (roles/ROLE.md of devbox, e.g. web) follow them.
role="${DEVBOX_ROLE:-}"
[ "$rules" = none ] || [[ ! $role =~ ^[a-z0-9_-]+$ ]] || [ ! -f "/etc/devbox/roles/$role.md" ] || cat "/etc/devbox/roles/$role.md" >> /tmp/devbox-rules.md
rules=/tmp/devbox-rules.md
# ROLE=ml: conda and the project env, installed on the first start by devbox-conda in window 0 before
# Claude, so attach shows it. A failed install doesn't stop Claude: it is told, and can fix it.
pre=""
if [ -n "${DEVBOX_CONDA_ROOT:-}" ] && { [ ! -x "$DEVBOX_CONDA_ENV/bin/python" ] || [ ! -f "$DEVBOX_PROJECT/.devbox/conda-env.sha256" ]; }; then
  log="$DEVBOX_PROJECT/.devbox/logs/conda-$(date +%Y%m%d-%H%M%S).log"; mkdir -p "${log%/*}"
  note="- Installing conda and the project env (devbox-conda install) failed (log: $log), so they may be missing or partial. Tell the user, read the log and fix it; devbox-conda update tries again, and lasting deps go in the project's files."
  pre="set -o pipefail; devbox-conda install 2>&1 | tee $(printf '%q' "$log") || { echo $(printf '%q' "$note") >> $rules; devbox-ide-agent --note $(printf '%q' "$note"); }; set +o pipefail; . /etc/profile.d/devbox.sh; "
fi
# devbox sh, run and install start the container without the agent (the host's .devbox/agent-hold-NAME):
# window 0 waits here, after the conda install, until devbox attach or up removes the file.
# One line: tests/test_fleet.sh runs it.
hold_wait() { local f; f="$(printf '%q' "$DEVBOX_PROJECT/.devbox/agent-hold-$(hostname)")"; echo "if [ -e $f ]; then echo 'devbox: started without the agent (devbox sh, run or install): devbox attach or devbox up starts it'; while [ -e $f ]; do sleep 1; done; fi; "; }
pre+="$(hold_wait)"
# GH_PR=on: devbox-gh, PRs through the host's server (gh-mcp.py). Last: --mcp-config takes several values.
if [ -n "${DEVBOX_GH_SOCK:-}" ]; then
  jq -n --arg s "$DEVBOX_GH_SOCK" '{mcpServers: {"devbox-gh": {command: "devbox-gh-mcp", args: ["bridge", $s]}}}' > /tmp/devbox-gh-mcp.json
  args+=(--mcp-config /tmp/devbox-gh-mcp.json)
fi
# JOB_MCP: devbox-jobs, the project's devbox jobs through the host's server (gh-mcp.py serve-jobs).
if [ -n "${DEVBOX_JOBS_SOCK:-}" ]; then
  jq -n --arg s "$DEVBOX_JOBS_SOCK" '{mcpServers: {"devbox-jobs": {command: "devbox-gh-mcp", args: ["bridge", "--name", "devbox-jobs", $s]}}}' > /tmp/devbox-jobs-mcp.json
  args+=(--mcp-config /tmp/devbox-jobs-mcp.json)
fi
# PROJECTS_MCP=on: devbox-projects, your projects and devbox up for one, through the host's server.
if [ -n "${DEVBOX_PROJECTS_SOCK:-}" ]; then
  jq -n --arg s "$DEVBOX_PROJECTS_SOCK" '{mcpServers: {"devbox-projects": {command: "devbox-gh-mcp", args: ["bridge", "--name", "devbox-projects", $s]}}}' > /tmp/devbox-projects-mcp.json
  args+=(--mcp-config /tmp/devbox-projects-mcp.json)
fi
# devbox plugin without --global installs into the project's own Claude config (.devbox/claude-plugins):
# its enabled plugins load here only, never in the host's Claude. One line: tests/test_tg_cli.sh runs it.
project_plugins() { [ -f "$1/plugins/installed_plugins.json" ] && [ -f "$1/settings.json" ] || return 0; jq -rn --slurpfile i "$1/plugins/installed_plugins.json" --slurpfile s "$1/settings.json" '($s[0].enabledPlugins // {}) as $en | $i[0].plugins | to_entries[] | select($en[.key] == true) | .value[0].installPath'; }
while IFS= read -r p; do [ ! -d "$p" ] || args+=(--plugin-dir "$p"); done < <(project_plugins "$DEVBOX_PROJECT/.devbox/claude-plugins")

# Shell history kept per project (DEVBOX_HISTORY): bash writes through a symlink, zsh does once
# profile.sh unsets HIST_SAVE_BY_COPY, fish and atuin get their whole folder.
if [ -n "${DEVBOX_HISTORY:-}" ]; then
  mkdir -p "$HOME/.local/share" "$DEVBOX_HISTORY/fish" "$DEVBOX_HISTORY/atuin"
  for l in .bash_history:bash_history .zsh_history:zsh_history .local/share/fish:fish .local/share/atuin:atuin; do
    [ -e "$HOME/${l%%:*}" ] || [ -L "$HOME/${l%%:*}" ] || ln -s "$DEVBOX_HISTORY/${l#*:}" "$HOME/${l%%:*}"
  done
fi

# VS Code / Cursor extensions for whichever IDE attaches (ide-sync.sh)
[ -z "${DEVBOX_IDE_EXTENSIONS:-}" ] || { devbox-ide-sync --watch >/dev/null 2>&1 & }
# IDE_AGENT=on: VS Code chat gets the rules and MCP servers above (ide-agent.sh); a failure doesn't stop the agent.
devbox-ide-agent || echo "devbox: devbox-ide-agent failed; VS Code chat may lack devbox's rules or tools" >&2

# AGENT=opencode: OpenCode in window 0 instead of Claude Code, configured by devbox-opencode-config.
if [ "${DEVBOX_AGENT:-claude}" = opencode ]; then
  # Telegram messages go to OpenCode's server (opencode.ts), which the TUI runs on this port: only
  # the container reaches it. Claude Code learns where a message comes from by its channels.
  [ "${TG_DAEMON_EXTERNAL:-}" != 1 ] || [ -z "${DEVBOX_TG_PLUGIN:-}" ] \
    || echo '- A prompt inside <channel source="plugin:telegram:telegram" chat_id="..."> comes from the user'"'"'s Telegram chat, and they read only Telegram: answer with the telegram reply tool, passing chat_id back.' >> "$rules"
  OPENCODE_CONFIG_CONTENT="$(DEVBOX_RULES="$([ -s "$rules" ] && echo "$rules" || echo none)" devbox-opencode-config)"; export OPENCODE_CONFIG_CONTENT
  devbox-opencode-config base > /tmp/devbox-opencode-base.json; export OPENCODE_CONFIG=/tmp/devbox-opencode-base.json
  oc=(--port 4096)
  last=""; [ "${DEVBOX_RESUME:-}" != --continue ] || last="$(oc_last "$DEVBOX_PROJECT")"
  [ -z "$last" ] || export DEVBOX_RESUME="--resume $last"
  case "${DEVBOX_RESUME:-}" in --continue) oc+=(--continue) ;; --resume\ *) oc+=(--session "${DEVBOX_RESUME#--resume }") ;; esac
  # Only this OpenCode listens on the port, so only it gets the address: one started by hand elsewhere
  # gets its Telegram messages typed into its pane. Enter starts it again here, on the port.
  tmux new-session -d -s claude -n opencode -c "$DEVBOX_PROJECT" bash -c \
    "${pre}export DEVBOX_OPENCODE_URL=http://127.0.0.1:4096; a=($(printf '%q ' "${oc[@]}"))
    while opencode \"\${a[@]}\"; echo 'opencode stopped. Enter starts it again (its last session), Ctrl+D gives a shell.'; read -r; do
      a=(--port 4096 --continue); export DEVBOX_RESUME=--continue
    done; exec $(printf '%q' "$SHELL") -l"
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
  "${pre}r=(); [ ! -s $rules ] || r=(--append-system-prompt \"\$(cat $rules)\"); SHELL=$(printf '%q' "$claude_shell") $(launcher) $(printf '%q ' "${args[@]}")\"\${r[@]}\"; echo 'claude stopped; this is a shell'; exec $(printf '%q' "$SHELL") -l"

while tmux has-session -t claude 2>/dev/null; do sleep 10; done
