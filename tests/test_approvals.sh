#!/usr/bin/env bash
# APPROVALS: the PermissionRequest hook (devbox-approve allow|deny), the settings audit and what
# `devbox up` passes to the container. Against a stub docker; Claude Code itself is not run.
. "$(dirname "$0")/lib.sh"
echo "test_approvals"

A="$ROOT/devbox-approve.py"
mkdir -p "$T/bin" "$T/proj/.claude/hooks"; (cd "$T/proj" && git init -q)
export DEVBOX_PROJECT="$T/proj"
req() { printf '{"hook_event_name":"PermissionRequest","cwd":"%s","tool_name":"%s","tool_input":%s}' "$T/proj" "$1" "$2"; }

out="$(req Read '{"file_path":"bin/model.pt"}' | python3 -I "$A" allow)"
has "allow: ask rule approved" "$out" '"behavior": "allow"'
out="$(req Bash '{"command":"rm -rf $OUT/*"}' | python3 -I "$A" allow)"
has "allow: flagged rm approved too" "$out" '"behavior": "allow"'
out="$(req Bash '{"command":"./scripts/build.sh"}' | python3 -I "$A" deny)"
has "deny: refused" "$out" '"behavior": "deny"'
has "deny: leave it to the human" "$out" "print the command or change for the human"
eq "questions pass through" "$(req AskUserQuestion '{}' | python3 -I "$A" allow)" ""
log="$(cat "$T/proj/.devbox/logs/approvals.log")"
has "log: approved" "$log" "allow Read: bin/model.pt"
has "log: removal" "$log" 'allow Bash: rm -rf $OUT/*'
has "log: refused" "$log" 'deny  Bash: ./scripts/build.sh'
eq "log: one line per answer" "$(wc -l <<<"$log" | tr -d ' ')" 3
unset DEVBOX_PROJECT   # devbox itself refuses to run inside a container

# Audit: ask rules, a guard hook that answers "ask", settings that break bypass.
cat > "$T/proj/.claude/hooks/guard.py" <<'PY'
print('{"hookSpecificOutput": {"permissionDecision": "ask"}}')
PY
cat > "$T/proj/.claude/settings.json" <<'JSON'
{"permissions": {"ask": ["Bash(./scripts/build.sh:*)"], "deny": ["Bash(aws s3 rm:*)"]},
 "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 \"$CLAUDE_PROJECT_DIR\"/.claude/hooks/guard.py"}]}],
           "Stop": [{"hooks": [{"type": "command", "command": "make check"}]}]}}
JSON
echo '{"permissions": {"disableBypassPermissionsMode": "disable"}}' > "$T/user.json"
rc=0; out="$(python3 -I "$A" audit "$T/proj/.claude/settings.json" "$T/missing.json")" || rc=$?
has "audit: ask rules" "$out" "ask rules: Bash(./scripts/build.sh:*)"
has "audit: guard hook" "$out" 'guard.py'"' can answer \"ask\""
eq "audit: deny rules and Stop hooks don't prompt" "$(grep -cE 'aws s3|make check' <<<"$out" || true)" 0
eq "audit: nothing blocking" "$rc" 0
rc=0; out="$(python3 -I "$A" audit "$T/user.json")" || rc=$?
has "audit: bypass disabled" "$out" "refuses --dangerously-skip-permissions"
eq "audit: blocking exits 1" "$rc" 1

# Audit: hooks of enabled plugins (hooks/hooks.json, plugin.json), ${CLAUDE_PLUGIN_ROOT} resolved.
P="$HOME/.claude/plugins"; mkdir -p "$P/cache/guard/hooks" "$P/cache/inline/.claude-plugin" "$P/cache/off/hooks"
echo "print('{\"hookSpecificOutput\": {\"permissionDecision\": \"ask\"}}')" > "$P/cache/guard/hooks/check.py"
echo '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "python3 ${CLAUDE_PLUGIN_ROOT}/hooks/check.py"}]}]}}' > "$P/cache/guard/hooks/hooks.json"
echo '{"name": "inline", "hooks": {"PermissionRequest": [{"hooks": [{"type": "command", "command": "approve.sh"}]}]}}' > "$P/cache/inline/.claude-plugin/plugin.json"
cp "$P/cache/guard/hooks/hooks.json" "$P/cache/guard/hooks/check.py" "$P/cache/off/hooks/"
printf '{"version": 2, "plugins": {"guard@m": [{"installPath": "%s"}], "inline@m": [{"installPath": "%s"}], "off@m": [{"installPath": "%s"}]}}' \
  "$P/cache/guard" "$P/cache/inline" "$P/cache/off" > "$P/installed_plugins.json"
echo '{"enabledPlugins": {"guard@m": true, "inline@m": true, "off@m": true, "gone@m": true}}' > "$T/user-plugins.json"
echo '{"enabledPlugins": {"off@m": false}}' > "$T/proj-plugins.json"
out="$(python3 -I "$A" audit --plugins "$P/installed_plugins.json" "$T/user-plugins.json" "$T/proj-plugins.json")"
has "plugin: hook script that asks" "$out" "plugin guard@m: PreToolUse hook 'python3 \${CLAUDE_PLUGIN_ROOT}/hooks/check.py' can answer \"ask\""
has "plugin: inline PermissionRequest hook" "$out" "plugin inline@m: PermissionRequest hook 'approve.sh' also answers prompts"
eq "plugin: disabled by the project, or not installed" "$(grep -cE 'off@m|gone@m' <<<"$out" || true)" 0
eq "plugin: one line each" "$(wc -l <<<"$out" | tr -d ' ')" 2

# devbox: auto follows bypass mode; the container gets the mode.
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in "inspect "*) exit 1 ;; esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH" STUB_LOG="$T/docker.log"
cd "$T/proj" || exit 1
upmode() {
  printf 'GPUS=none\nFIREWALL=0\n%s\n' "$1" > .devbox.conf; : > "$STUB_LOG"
  "$DEVBOX" up >/dev/null 2>&1 || true
  grep -- '^docker run -d --name proj ' "$STUB_LOG" | grep -oE 'DEVBOX_(APPROVALS|BYPASS)=[a-z0-9]+' | paste -sd' ' -
}
eq "default: never ask behind the allowlist" "$(upmode 'FIREWALL=1')" "DEVBOX_APPROVALS=allow DEVBOX_BYPASS=1"
has "default: bypass flag passed" "$(grep -- '^docker run -d --name proj ' "$STUB_LOG")" "DEVBOX_CLAUDE_ARGS=--dangerously-skip-permissions "
eq "default with open egress: ask before commands" "$(upmode '')" "DEVBOX_APPROVALS=ask DEVBOX_BYPASS=0"
eq "explicit empty CLAUDE_ARGS kept" "$(upmode 'FIREWALL=1
CLAUDE_ARGS=""')" "DEVBOX_APPROVALS=ask DEVBOX_BYPASS=0"
eq "CLAUDE_ARGS from the environment ignored" "$(CLAUDE_ARGS=--x upmode 'FIREWALL=1')" "DEVBOX_APPROVALS=allow DEVBOX_BYPASS=1"
eq "auto + bypass: allow" "$(upmode 'CLAUDE_ARGS=--dangerously-skip-permissions')" "DEVBOX_APPROVALS=allow DEVBOX_BYPASS=1"
eq "auto + acceptEdits: ask" "$(upmode 'CLAUDE_ARGS="--permission-mode acceptEdits"')" "DEVBOX_APPROVALS=ask DEVBOX_BYPASS=0"
eq "explicit deny" "$(upmode 'APPROVALS=deny')" "DEVBOX_APPROVALS=deny DEVBOX_BYPASS=0"
has "bad value refused" "$(upmode 'APPROVALS=yes'; "$DEVBOX" config 2>&1 || true)" "APPROVALS must be auto, allow, deny or ask"
# A container that never asked, made again with settings that ask: where they're set, how to get back.
upnote() { printf 'GPUS=none\n%s\n' "$1" > .devbox.conf; "$DEVBOX" up 2>&1 >/dev/null </dev/null || true; }
rm -rf "$HOME/.devbox/asks"
eq "asks: first container, no note" "$(upnote 'FIREWALL=0' | grep -c 'ask before acting' || true)" 0
upnote 'FIREWALL=1' >/dev/null
out="$(upnote 'FIREWALL=0')"
has "asks: from never to asking" "$out" "Claude in proj will ask before acting again: CLAUDE_ARGS=\"--permission-mode acceptEdits\" APPROVALS=auto (set in devbox's defaults, FIREWALL=0)."
has "asks: back to never in default.conf" "$out" "put these in ~/.config/devbox/default.conf and run devbox restart:
    CLAUDE_ARGS=\"--dangerously-skip-permissions\"
    APPROVALS=allow"
eq "asks: said once" "$(upnote 'FIREWALL=0' | grep -c 'ask before acting' || true)" 0
mkdir -p "$HOME/.config/devbox"; echo 'CLAUDE_ARGS=--dangerously-skip-permissions' > "$HOME/.config/devbox/default.conf"
eq "asks: never from default.conf, no note" "$(upnote 'FIREWALL=0' | grep -c 'ask before acting' || true)" 0
out="$(upnote 'APPROVALS=ask')"
has "asks: both files named" "$out" "(set in ~/.config/devbox/default.conf, $T/proj/.devbox.conf)."
has "asks: the project's file wins" "$out" "put these in $T/proj/.devbox.conf and run"
rm "$HOME/.config/devbox/default.conf"
printf 'CLAUDE_ARGS=--dangerously-skip-permissions\n' > .devbox.conf
out="$("$DEVBOX" approvals 2>&1)"
has "approvals: mode" "$out" "Approvals: allow"
has "approvals: project rules listed" "$out" "ask rules: Bash(./scripts/build.sh:*)"
has "approvals: last answers" "$out" "deny  Bash: ./scripts/build.sh"
echo '{"enabledPlugins": {"guard@m": true}}' > "$HOME/.claude/settings.json"
has "approvals: enabled plugins' hooks" "$("$DEVBOX" approvals 2>&1)" "plugin guard@m: PreToolUse hook"
# inspect: what Claude loads, with sources.
mkdir -p .claude/skills/lint .claude/commands/db .claude/agents
printf -- '---\nname: lint\ndescription: Run the linters\n---\nbody\n' > .claude/skills/lint/SKILL.md
printf -- '---\ndescription: Reset the dev database\n---\n' > .claude/commands/db/reset.md
printf -- '---\nname: reviewer\ndescription: Reviews diffs\n---\n' > .claude/agents/reviewer.md
echo '{"mcpServers": {"pg": {"command": "pg-mcp", "args": ["--ro"]}}}' > .mcp.json
echo '# rules' > CLAUDE.md
printf 'CLAUDE_ARGS=--dangerously-skip-permissions\nGH_PR=on\n' > .devbox.conf
out="$("$DEVBOX" inspect 2>&1)"
has "inspect: approvals" "$out" "Approvals: allow (PermissionRequest hook devbox-approve"
has "inspect: devbox-gh" "$out" "MCP from devbox: devbox-gh"
has "inspect: settings found" "$out" "found   ~/.claude/settings.json"
has "inspect: plugin enabled" "$out" "Plugins enabled: guard@m"
has "inspect: plugin hook" "$out" "PreToolUse, *: python3 \${CLAUDE_PLUGIN_ROOT}/hooks/check.py — plugin guard@m"
has "inspect: project skill" "$out" "lint: Run the linters — project"
has "inspect: nested command" "$out" "/db:reset: Reset the dev database — project"
has "inspect: agent" "$out" "reviewer: Reviews diffs — project"
has "inspect: project MCP server" "$out" "pg: pg-mcp --ro — .mcp.json"
has "inspect: CLAUDE.md" "$out" "$T/proj/CLAUDE.md (8 chars, ~2 tokens)"
has "inspect: skills size" "$out" "Skills (names and descriptions, loaded at start: 19 chars, ~4 tokens):"
has "inspect: output cap" "$out" "Command output: 10000 characters inline"
outcap() {
  printf 'GPUS=none\nFIREWALL=0\n%s\n' "$1" > .devbox.conf; : > "$STUB_LOG"
  "$DEVBOX" up >/dev/null 2>&1 </dev/null || fail "up: $1"
  grep -- '^docker run -d --name proj ' "$STUB_LOG"
}
has "output cap passed to Claude" "$(outcap '')" "-e BASH_MAX_OUTPUT_LENGTH=10000 "
run="$(outcap 'BASH_MAX_OUTPUT=""')"
has "no cap: container still started" "$run" "--name proj "
eq "no cap: Claude's default" "$(grep -c BASH_MAX_OUTPUT_LENGTH <<<"$run" || true)" 0

# The hook goes to Claude with --settings, not managed settings: an organization's remote managed
# settings make Claude Code ignore /etc/claude-code/managed-settings.json, and the hook with it.
eval "$(grep '^approvals_json()' "$ROOT/entrypoint.sh")"
js="$(approvals_json allow 1)"
eq "settings: hook" "$(jq -r '.hooks.PermissionRequest[0].hooks[0].command' <<<"$js")" "/usr/local/bin/devbox-approve allow"
eq "settings: bypass consent skipped" "$(jq -r .skipDangerousModePermissionPrompt <<<"$js")" true
eq "settings: no consent key without bypass" "$(approvals_json deny 0 | jq -c 'del(.hooks)')" "{}"
grep -qF -- 'args+=(--settings /etc/devbox/approvals.json)' "$ROOT/session.sh" && ok "session passes the hook with --settings" || fail "session passes the hook with --settings"
grep -q 'managed-settings' "$ROOT/entrypoint.sh" && fail "entrypoint still writes managed settings" || ok "entrypoint writes no managed settings"
done_
