#!/usr/bin/env bash
# OPENCODE_GATE: devbox's plugin in the real OpenCode (the image's version), driven by a scripted model
# (fake_openai.py) through OpenCode's server, as the TUI drives it. Each case checks what reached the model.
. "$(dirname "$0")/lib.sh"
echo "test_opencode_gate"
want="$(sed -n 's/^ARG OPENCODE_VERSION=//p' "$ROOT/Dockerfile")"
command -v opencode >/dev/null && [ "$(opencode --version 2>/dev/null)" = "$want" ] \
  || { echo "  skip (no opencode $want here; the image has it)"; exit 0; }
command -v jq >/dev/null && command -v curl >/dev/null || { echo "  skip: no jq or curl"; exit 0; }

port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# run_case NAME SCRIPT_JSON [REVIEWER]: a fresh project and OpenCode server, one user message, then waits until
# the model has had no request for 4 s. Leaves $L (the requests, one JSON line each), $M (the session's messages)
# and $P (the project).
run_case() {
  local name="$1" script="$2" reviewer="${3:-}" model="${MODEL:-coder}" fp op cfg sid
  P="$T/$name/proj" L="$T/$name/requests.jsonl"; mkdir -p "$P" "$T/$name/x"
  ( cd "$P" && git init -q && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init )
  [ -z "${CHECK_SH:-}" ] || { mkdir -p "$P/scripts"; printf '%s\n' "$CHECK_SH" > "$P/scripts/check.sh"; }
  printf '%s' "$script" > "$T/$name/script.json"; : > "$L"
  fp="$(port)"; op="$(port)"
  python3 -I "$ROOT/tests/fake_openai.py" "$fp" "$T/$name/script.json" "$L" & FAKE=$!
  cfg="$(DEVBOX_APPROVALS=allow DEVBOX_RULES=none DEVBOX_PROJECT="$P" CLAUDE_CONFIG_DIR="$T/none" \
    DEVBOX_OPENCODE_PLUGIN="$ROOT/opencode-gate.js" DEVBOX_LLM_MODEL="$model" DEVBOX_LLM_REVIEWER="$reviewer" \
    DEVBOX_LLM_SERVERS="$model|http://127.0.0.1:$fp/v1|-|-|- rev|http://127.0.0.1:$fp/v1|-|-|-" \
    bash "$ROOT/opencode-config.sh")"
  ( cd "$P" && XDG_CONFIG_HOME="$T/$name/x/c" XDG_DATA_HOME="$T/$name/x/d" XDG_STATE_HOME="$T/$name/x/s" \
      XDG_CACHE_HOME="$T/$name/x/k" OPENCODE_CONFIG_CONTENT="$cfg" exec opencode serve --port "$op" ) \
    >"$T/$name/serve.log" 2>&1 & SERVE=$!
  for _ in $(seq 150); do curl -sf -m 2 "http://127.0.0.1:$op/config" >/dev/null && break; sleep 0.4; done   # ~25 s cold
  sid="$(curl -sf -m 30 -X POST "http://127.0.0.1:$op/session" -H 'Content-Type: application/json' -d '{}' | jq -r .id)"
  curl -sf -m 120 -X POST "http://127.0.0.1:$op/session/$sid/message" -H 'Content-Type: application/json' \
    -d '{"parts":[{"type":"text","text":"make app.sh print hello"}]}' >/dev/null || fail "$name: the message was taken"
  local n=-1 quiet=0
  for _ in $(seq 120); do
    if [ "$(wc -l < "$L")" = "$n" ]; then quiet=$((quiet + 1)); [ "$quiet" -ge 8 ] && break
    else n="$(wc -l < "$L")"; quiet=0; fi
    sleep 0.5
  done
  curl -sf -m 10 "http://127.0.0.1:$op/session/$sid/message" > "$T/$name/messages.json" || fail "$name: the session's messages"
  M="$T/$name/messages.json"
  kill "$SERVE" "$FAKE" 2>/dev/null; wait "$SERVE" "$FAKE" 2>/dev/null || true
}
req() { sed -n "${1}p" "$L"; }                                  # request N, as JSON
said() { req "$1" | jq -r '[.messages[] | select(.role == "user") | .content | if type == "string" then . else map(.text // empty) | join(" ") end] | last'; }
tool_out() { req "$1" | jq -r '[.messages[] | select(.role == "tool") | .content | if type == "string" then . else map(.text // empty) | join(" ") end] | last'; }
w() { jq -nc --arg c "$1" '{tool: "write", args: {filePath: "app.sh", content: $c}}'; }

# Syntax check in the edit's result, then scripts/check.sh at the end of the turn, back to the model, fixed.
CHECK_SH='if grep -q TODO app.sh; then echo "TODO left in app.sh"; exit 1; fi'
run_case gate "[$(w 'echo "hello'), $(w 'echo hello # TODO'), {\"text\": \"done\"}, $(w 'echo hello'), {\"text\": \"fixed\"}]"
has "edit: the syntax error is in the tool's result" "$(tool_out 2)" "Syntax check failed for app.sh"
has "edit: with bash's message" "$(tool_out 2)" "unexpected EOF"
eq "edit: a good file gets no note" "$(tool_out 3 | grep -c 'Syntax check failed' || true)" 0
has "turn end: check.sh's failure goes to the model" "$(said 4)" "TODO left in app.sh"
has "turn end: named as the check's" "$(said 4)" "scripts/check.sh failed (exit 1)"
eq "fixed: the check passes and nothing more is sent" "$(wc -l < "$L")" 5
eq "the file is the fixed one" "$(cat "$P/app.sh")" "echo hello"

# A check that never passes: two rounds, then the model is left alone.
CHECK_SH='echo "always broken"; exit 1'
run_case cap "[$(w 'echo a'), {\"text\": \"done\"}, $(w 'echo b'), {\"text\": \"done\"}, $(w 'echo c'), {\"text\": \"done\"}]"
eq "cap: two fix rounds, then stop" "$(wc -l < "$L")" 6
has "cap: the session says the gate gave up" "$(jq -r '[.[].parts[]? | .text // empty] | join(" ")' "$M")" "still fails after 2 fix rounds"
eq "cap: two failures sent" "$(req 6 | jq '[.messages[] | select(.role == "user") | .content | tostring | select(contains("always broken"))] | length')" 2

# No edits in the turn: no check.
run_case quiet '[{"text": "nothing to change"}]'
eq "no edit: no check" "$(wc -l < "$L")" 1

# gpt- models edit with apply_patch, which names its files in the patch: checked the same.
patch="$(jq -nc --arg p $'*** Begin Patch\n*** Add File: app.sh\n+echo "hello\n*** End Patch' '{tool: "apply_patch", args: {patchText: $p}}')"
CHECK_SH='exit 0'
MODEL=gpt-5 run_case patch "[$patch, {\"text\": \"done\"}]"
has "apply_patch: the syntax error is in the tool's result" "$(tool_out 2)" "Syntax check failed for app.sh"

# JSON with comments where its tools allow them (tsconfig.json): not an error; elsewhere it is.
jw() { jq -nc --arg f "$1" --arg c "$2" '{tool: "write", args: {filePath: $f, content: $c}}'; }
run_case jsonc "[$(jw tsconfig.json $'{\n  // strict\n  "strict": true,\n}'), $(jw data.json '{"a": 1,}'), {\"text\": \"done\"}]"
eq "jsonc: tsconfig.json with comments passes" "$(tool_out 2 | grep -c 'Syntax check failed' || true)" 0
has "jsonc: a plain .json file still checked" "$(tool_out 3)" "Syntax check failed for data.json"

# Reviewer: another model, the task and the diff only; its findings back to the coder until it says OK.
CHECK_SH=""
run_case review "[$(w 'echo ok'), {\"text\": \"done\"}, {\"text\": \"app.sh:1: prints ok -> print hello\"}, $(w 'echo hello'), {\"text\": \"fixed\"}, {\"text\": \"OK\"}]" rev
eq "review: on the reviewer's model" "$(req 3 | jq -r .model)" rev
has "review: sees the task" "$(said 3)" "make app.sh print hello"
has "review: sees the change" "$(said 3)" "echo ok"
eq "review: not the coder's conversation" "$(req 3 | jq '[.messages[] | select(.role == "assistant")] | length')" 0
eq "review: no tools" "$(req 3 | jq '.tools | length')" 0
has "review: findings go to the coder" "$(said 4)" "app.sh:1: prints ok -> print hello"
eq "review: the coder on its own model" "$(req 4 | jq -r .model)" coder
has "review: again after the fix, with the new diff" "$(said 6)" "echo hello"
eq "review: OK ends it" "$(wc -l < "$L")" 6

done_
