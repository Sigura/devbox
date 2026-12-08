#!/usr/bin/env bash
# Prints the OpenCode config for this container (session.sh passes it as OPENCODE_CONFIG_CONTENT, which
# wins over a project's opencode.json): what the claude flags and managed settings do for Claude Code.
set -euo pipefail

# doom_loop and external_directory ask by default, and nobody sits at the prompt: named explicitly.
# OpenCode's last matching rule wins, in the order keys first appear across its config sources. So
# `opencode-config.sh base` prints devbox's rules for OPENCODE_CONFIG, which loads before the project's
# opencode.json: they come ahead of the project's own rules (also patterns inside one tool's), which
# then still apply. The main config repeats them, so devbox's values win.
# Refused outside the project in deny mode, but for what OpenCode itself reads there: skills (Claude's,
# ~/.agents, its config folders), /tmp/opencode, its tool output.
own="$(jq -cn --arg a "$HOME/.claude/skills/*" --arg b "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/*" \
  --arg c "$HOME/.agents/skills/*" --arg d "${XDG_CONFIG_HOME:-$HOME/.config}/opencode/*" --arg e "${OPENCODE_CONFIG_DIR:+$OPENCODE_CONFIG_DIR/*}" \
  --arg f "${XDG_DATA_HOME:-$HOME/.local/share}/opencode/tool-output/*" \
  '[$a, $b, $c, $d, $e, "/tmp/opencode/*", $f] | map(select(. != "") | {key: ., value: "allow"}) | from_entries')"
case "${DEVBOX_APPROVALS:-allow}" in
  allow) perm='{"*": "allow", "external_directory": "allow", "doom_loop": "allow"}'; first="$perm" ;;
  deny)  perm="$(jq -cn --argjson own "$own" '{"*": "allow", external_directory: ({"*": "deny"} + $own), doom_loop: "deny"}')"; first="$perm" ;;
  # ask: OpenCode's defaults, which allow commands; they ask, as Claude's acceptEdits does.
  *)     first='{"bash": "ask", "webfetch": "ask"}'; perm='null' ;;
esac
if [ "${1:-}" = base ]; then jq -n --argjson first "$first" '{permission: $first}'; exit 0; fi
rules="${DEVBOX_RULES:-/etc/devbox/CLAUDE.md}"; [ "$rules" != none ] || rules=""
# Claude's instruction files, named so they load whatever OpenCode discovers by itself: 1.x reads a
# CLAUDE.md only where there is no AGENTS.md, 2.x not at all. A path it also finds is loaded once, a missing one skipped.
claude_md="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/CLAUDE.md"; project_md="${DEVBOX_PROJECT:-$PWD}/CLAUDE.md"

# LLM_PROVIDER: words "ID|URL|KEYFILE|CTX|OUT" (- for none), one provider per server, named as its model.
# Telegram: the plugin's server as Claude Code starts it (its .mcp.json), with the bot's folder as tg-claude.sh -s names it.
tg=""; [ "${TG_DAEMON_EXTERNAL:-}" != 1 ] || tg="${DEVBOX_TG_PLUGIN:-}"
tg_state=""; [ -z "${DEVBOX_TG_BOT:-}" ] || tg_state="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/channels/telegram-$DEVBOX_TG_BOT"
# OPENCODE_GATE: devbox's plugin (opencode-gate.js); LLM_REVIEWER: the model of its reviewer, an agent it calls by name.
plugin=""; [ "${DEVBOX_OPENCODE_GATE:-on}" = off ] || plugin="${DEVBOX_OPENCODE_PLUGIN:-/usr/local/share/devbox/opencode-gate.js}"
review_prompt='You review code changes written by another model. You get the task and the diff, nothing else.
Report real defects only: wrong behaviour against the task, crashes, edge cases the task implies, security problems,
broken commands. Ignore style, naming and comments. Answer with the single word OK, or at most 10 lines, one per
defect: path:line: problem -> fix'
jq -n --argjson perm "$perm" --arg rules "$rules" --arg claude_md "$claude_md" --arg project_md "$project_md" --arg sock "${DEVBOX_GH_SOCK:-}" --arg jobs "${DEVBOX_JOBS_SOCK:-}" --arg tg "$tg" --arg tg_state "$tg_state" \
  --arg url "${DEVBOX_LLM_URL:-}" --arg model "${DEVBOX_LLM_MODEL:-}" --arg small "${DEVBOX_LLM_SMALL_MODEL:-}" \
  --arg servers "${DEVBOX_LLM_SERVERS:-}" --arg agents "${DEVBOX_LLM_AGENTS:-}" \
  --arg plugin "$plugin" --arg reviewer "${DEVBOX_LLM_REVIEWER:-}" --arg review_prompt "$review_prompt" '
  ($small | if . == "" then $model else . end) as $small
  | ($servers | split(" ") | map(select(. != "") | split("|")
      | {id: .[0], url: .[1], key: .[2], limit: ({context: .[3], output: .[4]} | map_values(select(. != "-") | tonumber))})) as $srv
  | def ref($m): if any($srv[]; .id == $m) then $m + "/" + $m elif $url == "" then $m else "devbox/" + $m end;
  {autoupdate: false}
  + (if $perm then {permission: $perm} else {} end)
  + (if $plugin != "" then {plugin: [$plugin]} else {} end)
  + {instructions: ([$rules, $claude_md, $project_md] | map(select(. != "")))}
  + ({mcp: ((if $sock != "" then {"devbox-gh": {type: "local", command: ["devbox-gh-mcp", "bridge", $sock]}} else {} end)
       + (if $jobs != "" then {"devbox-jobs": {type: "local", command: ["devbox-gh-mcp", "bridge", "--name", "devbox-jobs", $jobs]}} else {} end)
       + (if $tg != "" then {telegram: ({type: "local", command: ["bun", "run", "--cwd", $tg, "--shell=bun", "--silent", "start"]}
           + (if $tg_state != "" then {environment: {TELEGRAM_STATE_DIR: $tg_state}} else {} end))} else {} end))}
     | if .mcp == {} then {} else . end)
  + (if $url != "" then {provider: {devbox: {npm: "@ai-sdk/openai-compatible", name: "devbox",
       options: {baseURL: $url, apiKey: "{env:LLM_API_KEY}"},
       models: ([$model, $small, $reviewer] | unique | map(select(. != "") | {key: ., value: {}}) | from_entries)}}} else {} end)
  + (if $srv != [] then {provider: ($srv | map({key: .id, value: {npm: "@ai-sdk/openai-compatible", name: .id,
       options: ({baseURL: .url} + (if .key != "-" then {apiKey: ("{file:" + .key + "}")} else {} end)),
       models: {(.id): (if (.limit | length) == 2 then {limit: .limit} else {} end)}}}) | from_entries)} else {} end)
  + ((if $agents != "" then ($agents | split(" ") | map(split("=") | {key: .[0], value: {mode: "primary", model: ref(.[1])}}) | from_entries) else {} end)
     + (if $reviewer != "" and $plugin != "" then {"devbox-review": {mode: "subagent", hidden: true, model: ref($reviewer),
         description: "devbox: reviews the diff after a turn (OPENCODE_GATE)", prompt: $review_prompt, permission: {"*": "deny"}}} else {} end)
     | if . == {} then {} else {agent: .} end)
  + (if $model != "" then {model: ref($model), small_model: ref($small)} else {} end)'
