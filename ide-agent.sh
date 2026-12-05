#!/usr/bin/env bash
# devbox-ide-agent (in the image; session.sh runs it at each start with IDE_AGENT=on): VS Code chat in
# this container gets devbox's rules and MCP tools. Writes
#   ~/.copilot/instructions/devbox.instructions.md   the rules (/tmp/devbox-rules.md), for every file
#   ~/.copilot/mcp-config.json                        devbox's MCP servers, for the Copilot runtime
#   ~/.vscode-server/data/User/mcp.json               the same for VS Code's own chat; other servers kept
# ~/.copilot is the container's own; ~/.vscode-server is one volume for all your containers, so its
# entries name no socket: the bridge reads the path from this container's env (--env) and has no tools
# where it is unset. Never the project's .vscode/.
#   devbox-ide-agent              write them
#   devbox-ide-agent --note TEXT  append a line to the rules (the conda install failed)
set -euo pipefail
[ "${DEVBOX_IDE_AGENT:-off}" = on ] || exit 0
instr="$HOME/.copilot/instructions/devbox.instructions.md"
if [ "${1:-}" = --note ]; then
  [ ! -f "$instr" ] || printf '%s\n' "$2" >> "$instr"
  exit 0
fi

rules="${DEVBOX_IDE_RULES:-/tmp/devbox-rules.md}"
mkdir -p "${instr%/*}"
if [ -s "$rules" ]; then { printf -- '---\napplyTo: "**"\n---\n'; cat "$rules"; } > "$instr"; else rm -f "$instr"; fi

# name → the variable with its socket (session.sh gives Claude the same servers).
servers='{"devbox-gh": "DEVBOX_GH_SOCK", "devbox-jobs": "DEVBOX_JOBS_SOCK", "devbox-projects": "DEVBOX_PROJECTS_SOCK"}'
entries() { jq -n --argjson s "$servers" --arg type "$1" \
  '$s | with_entries(.value = {type: $type, command: "devbox-gh-mcp", args: ["bridge", "--name", .key, "--env", .value]})'; }

jq -n --argjson e "$(entries local)" '{mcpServers: ($e | map_values(. + {tools: ["*"]}))}' > "$HOME/.copilot/mcp-config.json"

vs="$HOME/.vscode-server/data/User/mcp.json"
mkdir -p "${vs%/*}"
[ -s "$vs" ] || echo '{}' > "$vs"
tmp="$vs.devbox.$(hostname).$$"
if ! jq --argjson e "$(entries stdio)" '.servers = ((.servers // {}) + $e)' "$vs" > "$tmp" 2>/dev/null; then
  rm -f "$tmp"
  echo "devbox-ide-agent: $vs isn't plain JSON (comments?), left alone: VS Code chat lacks devbox's tools" >&2
  exit 1
fi
if cmp -s "$tmp" "$vs"; then rm -f "$tmp"; else mv "$tmp" "$vs"; fi
