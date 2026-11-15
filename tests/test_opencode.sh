#!/usr/bin/env bash
# AGENT=opencode: the config devbox generates for it, and what `devbox up` gives its container (stub docker).
. "$(dirname "$0")/lib.sh"
echo "test_opencode"
command -v jq >/dev/null || { echo "  skip: no jq"; exit 0; }
C="$ROOT/opencode-config.sh"
unset DEVBOX_APPROVALS DEVBOX_RULES DEVBOX_GH_SOCK DEVBOX_LLM_URL DEVBOX_LLM_MODEL DEVBOX_LLM_SMALL_MODEL DEVBOX_LLM_SERVERS DEVBOX_LLM_AGENTS DEVBOX_LLM_USE   # run inside a devbox too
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
out="$(DEVBOX_LLM_SERVERS='big|http://llm-local:8080/v1|/k/big.txt|131072|32768 fast|http://llm-local:8085/v1|-|-|-' \
  DEVBOX_LLM_MODEL=fast DEVBOX_LLM_AGENTS="deep=big" "$C")"
eq "servers: a provider each" "$(q '.provider | keys' "$out")" '["big","fast"]'
eq "servers: endpoint, key read from its file" "$(q .provider.big.options "$out")" '{"baseURL":"http://llm-local:8080/v1","apiKey":"{file:/k/big.txt}"}'
eq "servers: limits" "$(q .provider.big.models.big.limit "$out")" '{"context":131072,"output":32768}'
eq "servers: no key, no limits" "$(q '[.provider.fast.options, .provider.fast.models]' "$out")" '[{"baseURL":"http://llm-local:8085/v1"},{"fast":{}}]'
eq "servers: models, small defaults to the main" "$(q '[.model, .small_model]' "$out")" '["fast/fast","fast/fast"]'
eq "servers: a primary agent on its model" "$(q .agent "$out")" '{"deep":{"mode":"primary","model":"big/big"}}'

mkdir -p "$T/bin" "$T/proj"; (cd "$T/proj" && git init -q && touch README.md)
export STUB_LOG="$T/docker.log"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "network inspect") [[ $* != *Gateway* ]] || { [[ $* == *devbox-net* ]] && echo 172.18.0.1 || echo 172.17.0.1; }; exit 0 ;;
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

# LLM_PROVIDER: a provider file of the machine gives the servers; their keys never enter the environment.
L="$HOME/.config/devbox/llm"; K="$T/kf/big.txt"; mkdir -p "$L" "$T/kf"; echo dummy > "$K"
printf '%s\n' "LLM_SERVERS=(\"big http://llm-local:8080/v1 key=$K ctx=131072 out=32768\" \"fast http://llm-local:8085/v1\")" \
  LLM_MODEL=fast "LLM_AGENTS=(deep=big)" > "$L/local.conf"
: > "$STUB_LOG"; printf 'GPUS=none\nFIREWALL=1\nLLM_PROVIDER=local\nLLM_SMALL_MODEL=big\n' > .devbox.conf
out="$("$DEVBOX" up 2>&1)" || fail "provider: up: $out"; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "provider: OpenCode" "$prj" "-e DEVBOX_AGENT=opencode "
has "provider: llm-local is the network's gateway" "$prj" "--add-host llm-local:172.17.0.1 "
has "provider: only its ports let through" "$prj" "-e DEVBOX_LLM_ALLOW=172.17.0.1:8080 172.17.0.1:8085 "
has "provider: the key file read-only at its path" "$prj" "-v $K:$K:ro "
has "provider: the servers for the config" "$prj" "-e DEVBOX_LLM_SERVERS=big|http://llm-local:8080/v1|$K|131072|32768 fast|http://llm-local:8085/v1|-|-|- "
has "provider: its default model, the project's small one" "$prj" "-e DEVBOX_LLM_MODEL=fast -e DEVBOX_LLM_SMALL_MODEL=big "
has "provider: its agents" "$prj" "-e DEVBOX_LLM_AGENTS=deep=big "
has "provider: labelled for devbox llm" "$prj" "--label devbox.llm=local "
has "inspect: the provider" "$("$DEVBOX" inspect 2>&1)" "LLM_PROVIDER=local"
out="$("$DEVBOX" llm 2>&1)"
has "llm: the provider and its servers" "$out" "http://llm-local:8085/v1"
has "llm: this project's" "$out" "local (this project)"
has "doctor: its models" "$("$DEVBOX" doctor 2>&1 || true)" "model big (local)"
# The machine's names are pinned to the gateway of the container's own network, which the firewall allows.
for h in llm-local host.docker.internal; do
  : > "$STUB_LOG"; printf 'GPUS=none\nFIREWALL=proxy\nAGENT=opencode\nLLM_URL=http://%s:8000/v1\nLLM_MODEL=big\n' "$h" > .devbox.conf
  out="$("$DEVBOX" up 2>&1)" || fail "proxy: up with $h: $out"; prj="$(grep -- '--name proj ' "$STUB_LOG")"
  has "proxy: $h is devbox-net's gateway" "$prj" "--add-host $h:172.18.0.1 "
  has "proxy: $h let through there" "$prj" "-e DEVBOX_LLM_ALLOW=172.18.0.1:8000 "
done
printf 'GPUS=none\nFIREWALL=1\nLLM_PROVIDER=local\nLLM_SMALL_MODEL=big\n' > .devbox.conf
echo LLM_MODEL=nope >> .devbox.conf
has "unknown model refused" "$("$DEVBOX" restart 2>&1 || true)" "has no server 'nope'"
printf 'GPUS=none\nLLM_PROVIDER=nope\n' > .devbox.conf
has "unknown provider refused" "$("$DEVBOX" up 2>&1 || true)" "no $L/nope.conf"
printf 'GPUS=none\n' > .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" llm use local 2>&1)" || fail "llm use: $out"
has "llm use: restarts with the provider" "$(grep -- '--name proj ' "$STUB_LOG")" "--label devbox.llm=local "
eq "llm use: not saved" "$(grep -c LLM_PROVIDER .devbox.conf || true)" 0
"$DEVBOX" llm use --keep local >/dev/null 2>&1 || fail "llm use --keep"
has "llm use --keep: saved" "$(cat .devbox.conf)" "LLM_PROVIDER=local"
: > "$STUB_LOG"; "$DEVBOX" llm off >/dev/null 2>&1 || fail "llm off"
eq "llm off: removed from the settings" "$(grep -c LLM_PROVIDER .devbox.conf || true)" 0
has "llm off: Claude again" "$(grep -- '--name proj ' "$STUB_LOG")" "-e DEVBOX_AGENT=claude "
has "llm use: unknown name" "$("$DEVBOX" llm use nope 2>&1 || true)" "no $L/nope.conf"

: > "$STUB_LOG"; printf 'GPUS=none\n' > .devbox.conf; "$DEVBOX" up >/dev/null 2>&1; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "default: Claude" "$prj" "-e DEVBOX_AGENT=claude "
eq "default: nothing of OpenCode's" "$(grep -c 'XDG_DATA_HOME\|models.dev' <<<"$prj" || true)" 0
echo 'AGENT=gemini' >> .devbox.conf
has "another agent refused" "$("$DEVBOX" up 2>&1 || true)" "AGENT must be claude or opencode"
done_
