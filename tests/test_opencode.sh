#!/usr/bin/env bash
# AGENT=opencode: the config devbox generates for it, and what `devbox up` gives its container (stub docker).
. "$(dirname "$0")/lib.sh"
echo "test_opencode"
command -v jq >/dev/null || { echo "  skip: no jq"; exit 0; }
C="$ROOT/opencode-config.sh"
unset DEVBOX_APPROVALS DEVBOX_RULES DEVBOX_GH_SOCK DEVBOX_LLM_URL DEVBOX_LLM_MODEL DEVBOX_LLM_SMALL_MODEL   # run inside a devbox too
q() { jq -c "$1" <<<"$2"; }

out="$(DEVBOX_APPROVALS=allow "$C")"
eq "allow: nobody is asked, the ask-by-default rules named" "$(q .permission "$out")" '{"*":"allow","external_directory":"allow","doom_loop":"allow"}'
eq "rules: the container's by default" "$(q .instructions "$out")" '["/etc/devbox/CLAUDE.md"]'
eq "no update notices" "$(q .autoupdate "$out")" false
eq "no MCP, no model unasked" "$(q '[.mcp, .model, .provider]' "$out")" '[null,null,null]'
eq "deny" "$(q .permission.external_directory "$(DEVBOX_APPROVALS=deny "$C")")" '"deny"'
eq "ask: OpenCode's defaults" "$(q .permission "$(DEVBOX_APPROVALS=ask "$C")")" null
eq "rules none" "$(q .instructions "$(DEVBOX_RULES=none "$C")")" null
eq "devbox-gh" "$(q '.mcp["devbox-gh"].command' "$(DEVBOX_GH_SOCK=/s/sock "$C")")" '["devbox-gh-mcp","bridge","/s/sock"]'
eq "a provider's model as given" "$(q '[.model, .small_model, .provider]' "$(DEVBOX_LLM_MODEL=anthropic/x "$C")")" '["anthropic/x","anthropic/x",null]'
out="$(DEVBOX_LLM_URL=http://gpu:8000/v1 DEVBOX_LLM_MODEL=big DEVBOX_LLM_SMALL_MODEL=small "$C")"
eq "LLM_URL: the models under its provider" "$(q '[.model, .small_model]' "$out")" '["devbox/big","devbox/small"]'
eq "LLM_URL: endpoint" "$(q .provider.devbox.options.baseURL "$out")" '"http://gpu:8000/v1"'
eq "LLM_URL: both models known" "$(q '.provider.devbox.models | keys' "$out")" '["big","small"]'

mkdir -p "$T/bin" "$T/proj"; (cd "$T/proj" && git init -q && touch README.md)
export STUB_LOG="$T/docker.log"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "inspect "*) exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
# Telegram set up on this machine: Claude's containers would use it.
mkdir -p "$HOME/.claude/scripts" "$HOME/.claude/channels/telegram"
touch "$HOME/.claude/scripts/tg-daemon.ts"; echo 'TELEGRAM_BOT_TOKEN=1:x' > "$HOME/.claude/channels/telegram/.env"

printf 'GPUS=none\nFIREWALL=1\nAGENT=opencode\nLLM_URL=http://localhost:8000/v1\nLLM_MODEL=big\n' > .devbox.conf
out="$("$DEVBOX" up 2>&1)"; prj="$(grep -- '--name proj ' "$STUB_LOG")"; d="$HOME/.devbox/opencode/proj"
has "up: the agent" "$prj" "-e DEVBOX_AGENT=opencode "
has "up: logins per container, same path" "$prj" "-e XDG_DATA_HOME=$d -v $d:$d "
eq "up: that folder is yours only" "$(stat -c %a "$d")" 700
has "up: its model" "$prj" "-e DEVBOX_LLM_MODEL=big "
has "up: its endpoint" "$prj" "-e DEVBOX_LLM_URL=http://localhost:8000/v1 "
has "up: the endpoint let through" "$prj" "-e DEVBOX_LLM_ALLOW=127.0.0.1:8000 "
eq "up: nothing for Claude's API" "$(grep -c ANTHROPIC_BASE_URL <<<"$prj" || true)" 0
has "up: its hosts on the allowlist" "$prj" "models.dev"
has "up: says there is no Telegram" "$out" "no Telegram in proj: with AGENT=opencode"
eq "up: no Telegram daemon" "$(grep -c 'devbox-tg\|TG_DAEMON_EXTERNAL' "$STUB_LOG" || true)" 0
has "inspect: the agent" "$("$DEVBOX" inspect 2>&1)" "Agent: opencode"
has "doctor: no Claude login wanted" "$("$DEVBOX" doctor 2>&1 || true)" "agent: OpenCode (AGENT=opencode)"

: > "$STUB_LOG"; printf 'GPUS=none\n' > .devbox.conf; "$DEVBOX" up >/dev/null 2>&1; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "default: Claude" "$prj" "-e DEVBOX_AGENT=claude "
eq "default: nothing of OpenCode's" "$(grep -c 'XDG_DATA_HOME\|models.dev' <<<"$prj" || true)" 0
echo 'AGENT=gemini' >> .devbox.conf
has "another agent refused" "$("$DEVBOX" up 2>&1 || true)" "AGENT must be claude or opencode"
done_
