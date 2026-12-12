#!/usr/bin/env bash
# AGENT=opencode: the config devbox generates for it, and what `devbox up` gives its container (stub docker).
. "$(dirname "$0")/lib.sh"
echo "test_opencode"
command -v jq >/dev/null || { echo "  skip: no jq"; exit 0; }
C="$ROOT/opencode-config.sh"
unset DEVBOX_APPROVALS DEVBOX_RULES DEVBOX_GH_SOCK DEVBOX_LLM_URL DEVBOX_LLM_MODEL DEVBOX_LLM_SMALL_MODEL DEVBOX_LLM_SERVERS DEVBOX_LLM_AGENTS DEVBOX_LLM_USE \
  DEVBOX_JOBS_SOCK DEVBOX_OPENCODE_GATE DEVBOX_OPENCODE_PLUGIN DEVBOX_LLM_REVIEWER   # run inside a devbox too
q() { jq -c "$1" <<<"$2"; }

out="$(DEVBOX_APPROVALS=allow CLAUDE_CONFIG_DIR=/h/.claude DEVBOX_PROJECT=/p "$C")"
eq "allow: nobody is asked, the ask-by-default rules named" "$(q .permission "$out")" '{"*":"allow","external_directory":"allow","doom_loop":"allow"}'
eq "rules: the container's by default, then Claude's own and the project's" "$(q .instructions "$out")" '["/etc/devbox/CLAUDE.md","/h/.claude/CLAUDE.md","/p/CLAUDE.md"]'
eq "no update notices" "$(q .autoupdate "$out")" false
eq "no MCP, no model unasked" "$(q '[.mcp, .model, .provider]' "$out")" '[null,null,null]'
eq "deny: outside the project refused, but for skills and OpenCode's own files" \
  "$(q .permission.external_directory "$(env -u OPENCODE_CONFIG_DIR DEVBOX_APPROVALS=deny HOME=/u CLAUDE_CONFIG_DIR=/h/.claude XDG_CONFIG_HOME=/c XDG_DATA_HOME=/d "$C")")" \
  '{"*":"deny","/u/.claude/skills/*":"allow","/h/.claude/skills/*":"allow","/u/.agents/skills/*":"allow","/c/opencode/*":"allow","/tmp/opencode/*":"allow","/d/opencode/tool-output/*":"allow"}'
eq "ask: OpenCode's defaults" "$(q .permission "$(DEVBOX_APPROVALS=ask "$C")")" null
eq "ask: base asks before commands and fetches" "$(q .permission "$(DEVBOX_APPROVALS=ask "$C" base)")" '{"bash":"ask","webfetch":"ask"}'
eq "allow: base holds devbox's rules" "$(q .permission "$(DEVBOX_APPROVALS=allow "$C" base)")" '{"*":"allow","external_directory":"allow","doom_loop":"allow"}'
eq "rules none: the CLAUDE.md files stay" "$(q .instructions "$(DEVBOX_RULES=none CLAUDE_CONFIG_DIR=/h/.claude DEVBOX_PROJECT=/p "$C")")" '["/h/.claude/CLAUDE.md","/p/CLAUDE.md"]'
eq "devbox-gh" "$(q '.mcp["devbox-gh"].command' "$(DEVBOX_GH_SOCK=/s/sock "$C")")" '["devbox-gh-mcp","bridge","/s/sock"]'
eq "devbox-jobs" "$(q '.mcp["devbox-jobs"].command' "$(DEVBOX_JOBS_SOCK=/j/sock "$C")")" '["devbox-gh-mcp","bridge","--name","devbox-jobs","/j/sock"]'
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
out="$(TG_DAEMON_EXTERNAL=1 DEVBOX_TG_PLUGIN=/p/tg DEVBOX_TG_BOT=two CLAUDE_CONFIG_DIR=/c DEVBOX_GH_SOCK=/s "$C")"
eq "telegram: the plugin's server, beside devbox-gh" "$(q '[(.mcp | keys), .mcp.telegram.command]' "$out")" '[["devbox-gh","telegram"],["bun","run","--cwd","/p/tg","--shell=bun","--silent","start"]]'
eq "telegram: a named bot's folder" "$(q .mcp.telegram.environment "$out")" '{"TELEGRAM_STATE_DIR":"/c/channels/telegram-two"}'
eq "gate: devbox's plugin by default" "$(q .plugin "$("$C")")" '["/usr/local/share/devbox/opencode-gate.js"]'
eq "gate off: no plugin" "$(q .plugin "$(DEVBOX_OPENCODE_GATE=off "$C")")" null
out="$(DEVBOX_LLM_SERVERS='big|http://h:1/v1|-|-|- rev|http://h:2/v1|-|-|-' DEVBOX_LLM_MODEL=big DEVBOX_LLM_AGENTS=deep=big DEVBOX_LLM_REVIEWER=rev "$C")"
eq "reviewer: an agent on its server, beside the primary ones" "$(q '.agent | map_values(.model)' "$out")" '{"deep":"big/big","devbox-review":"rev/rev"}'
eq "reviewer: only called by the plugin, no tools" "$(q '.agent["devbox-review"] | [.mode, .hidden, .permission]' "$out")" '["subagent",true,{"*":"deny"}]'
eq "reviewer: none with the gate off" "$(q .agent "$(DEVBOX_OPENCODE_GATE=off DEVBOX_LLM_REVIEWER=rev "$C")")" null
eq "reviewer: LLM_URL knows its model" "$(q '.provider.devbox.models | keys' "$(DEVBOX_LLM_URL=http://gpu:8000/v1 DEVBOX_LLM_MODEL=big DEVBOX_LLM_REVIEWER=rev "$C")")" '["big","rev"]'
eq "telegram: none without the daemon" "$(q .mcp "$(TG_DAEMON_EXTERNAL="" DEVBOX_TG_PLUGIN=/p/tg "$C")")" null
# LLM_CONFIG_DIR: OpenCode itself merges the folder's opencode.json under devbox's config, key by key.
CD="$T/occonf"; mkdir -p "$CD/agent" "$CD/commands" "$T/tools"
echo '{"permission": {"*": "ask", "external_directory": "deny"}, "mcp": {"devbox-gh": {"type": "local", "command": ["other"]}, "own": {"type": "local", "command": ["x"]}}, "model": "other/other"}' > "$CD/opencode.json"
printf -- '---\ndescription: reviews\nmode: primary\nmodel: big/big\n---\nYou review.\n' > "$CD/agent/review.md"
printf -- '---\ndescription: hi\n---\nSay hi\n' > "$CD/commands/hi.md"
printf '#!/bin/sh\n' > "$T/tools/ask-big"; chmod +x "$T/tools/ask-big"
if command -v opencode >/dev/null; then
  mkdir -p "$T/ocp" "$T/ocdata"
  out="$(cd "$T/ocp" && XDG_DATA_HOME="$T/ocdata" OPENCODE_CONFIG_DIR="$CD" \
    OPENCODE_CONFIG_CONTENT="$(DEVBOX_APPROVALS=allow DEVBOX_GH_SOCK=/s/sock DEVBOX_LLM_SERVERS='big|http://llm-local:8080/v1|-|-|-' DEVBOX_LLM_MODEL=big "$C")" \
    opencode debug config 2>&1)"
  eq "config dir: devbox's permissions win" "$(q '[.permission["*"], .permission.external_directory]' "$out")" '["allow","allow"]'
  eq "config dir: devbox's MCP server wins, the folder's own stays" "$(q '[.mcp["devbox-gh"].command[0], .mcp.own.command[0]]' "$out")" '["devbox-gh-mcp","x"]'
  eq "config dir: devbox's model wins" "$(q .model "$out")" '"big/big"'
  eq "config dir: its agent on a server's model, its command" "$(q '[.agent.review.model, (.command | has("hi"))]' "$out")" '["big/big",true]'
  # The last matching rule wins: with the base file, devbox's rules come before the project's own, also
  # inside one tool's patterns, and keep devbox's values.
  echo '{"permission": {"bash": {"*": "ask", "ls *": "allow"}, "external_directory": {"/data/*": "allow"}, "doom_loop": "allow"}}' > "$T/ocp/opencode.json"
  DEVBOX_APPROVALS=deny XDG_DATA_HOME="$T/ocdata" "$C" base > "$T/ocbase.json"
  main="$(DEVBOX_APPROVALS=deny XDG_DATA_HOME="$T/ocdata" "$C")"
  out="$(cd "$T/ocp" && XDG_DATA_HOME="$T/ocdata" OPENCODE_CONFIG="$T/ocbase.json" OPENCODE_CONFIG_CONTENT="$main" opencode debug config 2>&1)"
  eq "base: devbox's rules first, the project's own after them" "$(q '.permission | keys_unsorted' "$out")" '["*","external_directory","doom_loop","bash"]'
  eq "base: a project's pattern after devbox's * in the same tool" "$(q '.permission.external_directory | keys_unsorted | [first, last]' "$out")" '["*","/data/*"]'
  eq "base: devbox's values win" "$(q '[.permission["*"], .permission.doom_loop]' "$out")" '["allow","deny"]'
  rm "$T/ocp/opencode.json"
else echo "  skip: no opencode (config dir precedence)"; fi

mkdir -p "$T/bin" "$T/proj"; (cd "$T/proj" && git init -q && touch README.md)
export STUB_LOG="$T/docker.log"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "network inspect") [[ $* != *Gateway* ]] || { [[ $* == *devbox-net* ]] && echo 172.18.0.1 || echo 172.17.0.1; }; exit 0 ;;
  "inspect "*) exit 1 ;;
  "ps -a") [[ $* != *devbox.serve=1* ]] || [ -z "${STUB_SERVE:-}" ] || printf '%b\n' "$STUB_SERVE"; exit 0 ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
# Telegram set up on this machine: OpenCode gets the plugin's server and the daemon, as Claude's containers do.
mkdir -p "$HOME/.claude/scripts" "$HOME/.claude/channels/telegram" "$HOME/.claude/plugins/tg"
echo "{\"plugins\": {\"telegram@claude-plugins-official\": [{\"installPath\": \"$HOME/.claude/plugins/tg\"}]}}" > "$HOME/.claude/plugins/installed_plugins.json"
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
has "up: Telegram's daemon is used" "$prj" "-e TG_DAEMON_EXTERNAL=1 "
has "up: the plugin for OpenCode's config" "$prj" "-e DEVBOX_TG_PLUGIN=$HOME/.claude/plugins/tg "
has "up: the daemon container" "$(cat "$STUB_LOG")" "--name devbox-tg "
has "inspect: the agent" "$("$DEVBOX" inspect 2>&1)" "Agent: opencode"
has "doctor: no Claude login wanted" "$("$DEVBOX" doctor 2>&1 || true)" "agent: OpenCode (AGENT=opencode)"

# LLM_PROVIDER: a provider file of the machine gives the servers; their keys never enter the environment.
L="$HOME/.config/devbox/llm"; K="$T/kf/big.txt"; mkdir -p "$L" "$T/kf"; echo dummy > "$K"
printf '%s\n' "LLM_SERVERS=(\"big http://llm-local:8080/v1 key=$K ctx=131072 out=32768\" \"fast http://llm-local:8085/v1\")" \
  LLM_MODEL=fast "LLM_AGENTS=(deep=big)" "LLM_CONFIG_DIR=$CD" "LLM_TOOLS_DIR=$T/tools" > "$L/local.conf"
: > "$STUB_LOG"; printf 'GPUS=none\nFIREWALL=1\nLLM_PROVIDER=local\nLLM_SMALL_MODEL=big\nLLM_REVIEWER=big\n' > .devbox.conf
out="$("$DEVBOX" up 2>&1)" || fail "provider: up: $out"; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "provider: OpenCode" "$prj" "-e DEVBOX_AGENT=opencode "
has "provider: llm-local is the network's gateway" "$prj" "--add-host llm-local:172.17.0.1 "
has "provider: only its ports let through" "$prj" "-e DEVBOX_LLM_ALLOW=172.17.0.1:8080 172.17.0.1:8085 "
has "provider: the key file read-only at its path" "$prj" "-v $K:$K:ro "
has "provider: the servers for the config" "$prj" "-e DEVBOX_LLM_SERVERS=big|http://llm-local:8080/v1|$K|131072|32768 fast|http://llm-local:8085/v1|-|-|- "
has "provider: its default model, the project's small one" "$prj" "-e DEVBOX_LLM_MODEL=fast -e DEVBOX_LLM_SMALL_MODEL=big "
has "provider: its agents" "$prj" "-e DEVBOX_LLM_AGENTS=deep=big "
has "provider: the gate and the project's reviewer" "$prj" "-e DEVBOX_OPENCODE_GATE=on -e DEVBOX_LLM_REVIEWER=big "
has "provider: labelled for devbox llm" "$prj" "--label devbox.llm=local "
has "provider: each server's URL for tools" "$prj" "-e LLM_SERVER_BIG_URL=http://llm-local:8080/v1 -e LLM_SERVER_BIG_KEY=$K "
has "provider: a server without a key" "$prj" "-e LLM_SERVER_FAST_URL=http://llm-local:8085/v1 -e DEVBOX_LLM_SERVERS"
has "provider: its config folder read-only, OpenCode's" "$prj" "-v $CD:$CD:ro -e OPENCODE_CONFIG_DIR=$CD "
has "provider: its tools read-only, for PATH" "$prj" "-v $T/tools:$T/tools:ro -e DEVBOX_LLM_TOOLS=$T/tools "
eq "tools: on PATH in every shell, once" "$(DEVBOX_LLM_TOOLS="$T/tools" HOME="$T" bash -c ". '$ROOT/profile.sh'; __devbox_profiled=; . '$ROOT/profile.sh'; echo \"\$PATH\"" | tr : '\n' | grep -cx "$T/tools")" 1
has "inspect: the provider" "$("$DEVBOX" inspect 2>&1)" "LLM_PROVIDER=local"
out="$("$DEVBOX" llm 2>&1)"
has "llm: the provider and its servers" "$out" "http://llm-local:8085/v1"
has "llm: this project's" "$out" "local (this project)"
has "llm: the config folder's agents and commands" "$out" "config $CD: agents: review; commands: hi; opencode.json"
has "llm: the tools" "$out" "tools $T/tools: ask-big"
out="$("$DEVBOX" doctor 2>&1 || true)"
has "doctor: its models" "$out" "model big (local)"
has "doctor: its folders" "$out" "model provider local: config $CD: agents: review"
has "doctor: its tools counted, not named" "$out" "model provider local: tools $T/tools: 1 command(s) (devbox llm names them)"
has "doctor: no service on the port, how to serve it" "$out" "no devbox service publishes port 8085: serve it in the model's project: devbox serve NAME --port 8085 --shared -- CMD"
has "doctor: and a prompt for Claude there" "$out" "\"Serve the model fast with devbox serve --port 8085 --shared, so that http://llm-local:8085/v1 answers on /health.\""
srv='%s-serve-%s\t%s\t/m/llm\t%s\t127.0.0.1:%s:%s 172.17.0.1:%s:%s'
out="$(STUB_SERVE="$(printf "$srv" llm big running big 8080 8080 8080 8080)" "$DEVBOX" doctor 2>&1 || true)"
has "doctor: a running service, its log" "$out" "service big of /m/llm runs; a model still loading answers once it's up, its log says: cd /m/llm && devbox serve logs big"
has "doctor: only the one on its port" "$out" "no devbox service publishes port 8085"
out="$(STUB_SERVE="$(printf "$srv" llm big exited big 8080 8080 8080 8080)" "$DEVBOX" doctor 2>&1 || true)"
has "doctor: a stopped service, its restart" "$out" "service big of /m/llm is exited: cd /m/llm && devbox serve restart big"
echo ROLE=none >> .devbox.conf; : > "$STUB_LOG"; "$DEVBOX" serve router --llm local -- true >"$T/serve.out" 2>&1 || fail "serve --llm: $(cat "$T/serve.out")"; svc="$(grep -- '--name proj-serve-router ' "$STUB_LOG")"
has "serve --llm: the servers' URLs and key paths" "$svc" "-e LLM_SERVER_BIG_URL=http://llm-local:8080/v1 -e LLM_SERVER_BIG_KEY=$K "
eq "serve --llm: no agent folders" "$(grep -c 'OPENCODE_CONFIG_DIR\|DEVBOX_LLM_TOOLS' <<<"$svc" || true)" 0
echo "OPENCODE_CONFIG_DIR=/x" > "$T/env"; echo "ENV_FILE=$T/env" >> .devbox.conf
has "the project's own OPENCODE_CONFIG_DIR refused" "$("$DEVBOX" restart 2>&1 || true)" "are both set"
sed -i '/^ENV_FILE=/d' .devbox.conf
sed -i "s|^LLM_TOOLS_DIR=.*|LLM_TOOLS_DIR=$T/nope|" "$L/local.conf"
has "a missing folder refused" "$("$DEVBOX" restart 2>&1 || true)" "LLM_TOOLS_DIR ($L/local.conf): no folder $T/nope"
has "doctor: a missing folder" "$("$DEVBOX" doctor 2>&1 || true)" "LLM_TOOLS_DIR $T/nope: no such folder, so devbox up stops"
sed -i "s|^LLM_TOOLS_DIR=.*|LLM_TOOLS_DIR=$T/tools|" "$L/local.conf"
cp "$L/local.conf" "$T/local.conf"; echo 'LLM_SERVERS+=("BIG http://llm-local:8081/v1")' >> "$L/local.conf"
has "IDs that give the same variable refused" "$("$DEVBOX" restart 2>&1 || true)" "gives the same variable, LLM_SERVER_BIG_URL"
cp "$T/local.conf" "$L/local.conf"
# The machine's names are pinned to the gateway of the container's own network, which the firewall allows.
for h in llm-local host.docker.internal; do
  : > "$STUB_LOG"; printf 'GPUS=none\nFIREWALL=proxy\nAGENT=opencode\nLLM_URL=http://%s:8000/v1\nLLM_MODEL=big\n' "$h" > .devbox.conf
  out="$("$DEVBOX" up 2>&1)" || fail "proxy: up with $h: $out"; prj="$(grep -- '--name proj ' "$STUB_LOG")"
  has "proxy: $h is devbox-net's gateway" "$prj" "--add-host $h:172.18.0.1 "
  has "proxy: $h let through there" "$prj" "-e DEVBOX_LLM_ALLOW=172.18.0.1:8000 "
done
# A hosted API goes by name, like ALLOW_DOMAINS: no address resolved and pinned at start.
cp "$L/local.conf" "$T/local.conf"; echo 'LLM_SERVERS+=("deepseek-chat https://api.deepseek.invalid/v1")' >> "$L/local.conf"
: > "$STUB_LOG"; printf 'GPUS=none\nFIREWALL=1\nLLM_PROVIDER=local\n' > .devbox.conf
out="$("$DEVBOX" up 2>&1)" || fail "hosted: up: $out"; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "hosted: on the allowlist by name" "$prj" "registry.npmjs.org api.deepseek.invalid -e "
eq "hosted: not pinned" "$(grep -c 'add-host api.deepseek' <<<"$prj" || true)" 0
has "hosted: in the config" "$prj" "deepseek-chat|https://api.deepseek.invalid/v1|-|-|-"
out="$("$DEVBOX" doctor 2>&1 || true)"
has "doctor: hosted, its model list" "$out" "model deepseek-chat (local): hosted, no answer from https://api.deepseek.invalid/v1/models: check its key file"
cp "$T/local.conf" "$L/local.conf"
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
printf 'GPUS=none\nAGENT=opencode\n' > .devbox.conf
has "llm off: a pinned AGENT is named" "$("$DEVBOX" llm off 2>&1)" "AGENT=opencode in"
printf 'GPUS=none\n' > .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" agent opencode 2>&1)" || fail "agent opencode: $out"
has "agent: restarts with it" "$(grep -- '--name proj ' "$STUB_LOG")" "-e DEVBOX_AGENT=opencode "
eq "agent: not saved" "$(grep -c '^AGENT=' .devbox.conf || true)" 0
: > "$STUB_LOG"; "$DEVBOX" -s oc agent opencode >/dev/null 2>&1 || fail "-s oc agent opencode"
has "agent -s: that session's container" "$(grep -- '--name proj-oc ' "$STUB_LOG")" "-e DEVBOX_AGENT=opencode "
"$DEVBOX" llm use --keep local >/dev/null 2>&1 || fail "llm use --keep before agent claude"
: > "$STUB_LOG"; "$DEVBOX" agent claude --keep >/dev/null 2>&1 || fail "agent claude --keep"
has "agent claude --keep: Claude" "$(grep -- '--name proj ' "$STUB_LOG")" "-e DEVBOX_AGENT=claude "
has "agent claude --keep: saved" "$(cat .devbox.conf)" "AGENT=claude"
eq "agent claude --keep: the provider dropped" "$(grep -c LLM_PROVIDER .devbox.conf || true)" 0
has "agent: only claude or opencode" "$("$DEVBOX" agent gemini 2>&1 || true)" "agent claude|opencode [--keep]"

: > "$STUB_LOG"; printf 'GPUS=none\n' > .devbox.conf; "$DEVBOX" up >/dev/null 2>&1; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "default: Claude" "$prj" "-e DEVBOX_AGENT=claude "
eq "default: nothing of OpenCode's" "$(grep -c 'XDG_DATA_HOME\|models.dev' <<<"$prj" || true)" 0
echo 'AGENT=gemini' >> .devbox.conf
has "another agent refused" "$("$DEVBOX" up 2>&1 || true)" "AGENT must be claude or opencode"
printf 'GPUS=none\nOPENCODE_GATE=maybe\n' > .devbox.conf
has "gate: on or off" "$("$DEVBOX" up 2>&1 || true)" "OPENCODE_GATE must be on or off"
printf 'GPUS=none\nFIREWALL=1\nLLM_PROVIDER=local\nLLM_REVIEWER=nope\n' > .devbox.conf
has "reviewer: a server of the provider" "$("$DEVBOX" up 2>&1 || true)" "has no server 'nope'"
done_
