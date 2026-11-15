#!/usr/bin/env bash
# Prints the OpenCode config for this container (session.sh passes it as OPENCODE_CONFIG_CONTENT, which
# wins over a project's opencode.json): what the claude flags and managed settings do for Claude Code.
set -euo pipefail

# doom_loop and external_directory ask by default, and nobody sits at the prompt: named explicitly.
case "${DEVBOX_APPROVALS:-allow}" in
  allow) perm='{"*": "allow", "external_directory": "allow", "doom_loop": "allow"}' ;;
  deny)  perm='{"*": "allow", "external_directory": "deny", "doom_loop": "deny"}' ;;
  *)     perm='null' ;;   # ask: OpenCode's own defaults
esac
rules="${DEVBOX_RULES:-/etc/devbox/CLAUDE.md}"; [ "$rules" != none ] || rules=""

# LLM_PROVIDER: words "ID|URL|KEYFILE|CTX|OUT" (- for none), one provider per server, named as its model.
jq -n --argjson perm "$perm" --arg rules "$rules" --arg sock "${DEVBOX_GH_SOCK:-}" \
  --arg url "${DEVBOX_LLM_URL:-}" --arg model "${DEVBOX_LLM_MODEL:-}" --arg small "${DEVBOX_LLM_SMALL_MODEL:-}" \
  --arg servers "${DEVBOX_LLM_SERVERS:-}" --arg agents "${DEVBOX_LLM_AGENTS:-}" '
  ($small | if . == "" then $model else . end) as $small
  | ($servers | split(" ") | map(select(. != "") | split("|")
      | {id: .[0], url: .[1], key: .[2], limit: ({context: .[3], output: .[4]} | map_values(select(. != "-") | tonumber))})) as $srv
  | def ref($m): if any($srv[]; .id == $m) then $m + "/" + $m elif $url == "" then $m else "devbox/" + $m end;
  {autoupdate: false}
  + (if $perm then {permission: $perm} else {} end)
  + (if $rules != "" then {instructions: [$rules]} else {} end)
  + (if $sock != "" then {mcp: {"devbox-gh": {type: "local", command: ["devbox-gh-mcp", "bridge", $sock]}}} else {} end)
  + (if $url != "" then {provider: {devbox: {npm: "@ai-sdk/openai-compatible", name: "devbox",
       options: {baseURL: $url, apiKey: "{env:LLM_API_KEY}"},
       models: ([$model, $small] | unique | map(select(. != "") | {key: ., value: {}}) | from_entries)}}} else {} end)
  + (if $srv != [] then {provider: ($srv | map({key: .id, value: {npm: "@ai-sdk/openai-compatible", name: .id,
       options: ({baseURL: .url} + (if .key != "-" then {apiKey: ("{file:" + .key + "}")} else {} end)),
       models: {(.id): (if (.limit | length) == 2 then {limit: .limit} else {} end)}}}) | from_entries)} else {} end)
  + (if $agents != "" then {agent: ($agents | split(" ") | map(split("=") | {key: .[0], value: {mode: "primary", model: ref(.[1])}}) | from_entries)} else {} end)
  + (if $model != "" then {model: ref($model), small_model: ref($small)} else {} end)'
