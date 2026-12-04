#!/usr/bin/env bash
# devbox-projects (gh-mcp.py serve-projects) against a stub docker and devbox, and the daemon's
# /projects and /devbox NAME through it (fake Bot API): admin only, outside topics.
. "$(dirname "$0")/lib.sh"
echo "test_projects"

R="$T/root"; mkdir -p "$T/bin" "$R/alpha" "$R/work/beta" "$R/work/beta/deep/x" "$R/.hidden" "$R/plain" "$R/other/beta"
for d in alpha work/beta work/beta/deep/x .hidden other/beta; do : > "$R/$d/.devbox.conf"; done
ln -s "$R/alpha" "$R/linked"
export STUB_RUNNING="$R/alpha" STUB_UP="$T/up.log"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
[ "$1" = ps ] && [[ $* == *label=devbox=1* ]] && printf '%s\n' "$STUB_RUNNING"
STUB
cat > "$T/bin/devbox" <<'STUB'
#!/usr/bin/env bash
echo "$PWD $*" >> "$STUB_UP"
case "$1" in up) echo "devbox: started ${PWD##*/}" ;; stop) echo "devbox: stopped ${PWD##*/}" ;; restart) echo "devbox: made ${PWD##*/} again" ;; esac
[ "${PWD##*/}" != broken ] || { echo "devbox: no image"; exit 3; }
[ "${PWD##*/}" != slow ] || sleep 2
STUB
chmod +x "$T/bin/docker" "$T/bin/devbox"; export PATH="$T/bin:$PATH"

GHMCP="$ROOT/gh-mcp.py"; S="$T/s"; mkdir -p "$S"
python3 -I "$GHMCP" serve-projects --root "$R" --sock "$S/sock" --devbox "$T/bin/devbox" >"$T/serve.log" 2>&1 & srv=$!
for _ in $(seq 50); do python3 -I "$GHMCP" ping "$S/sock" && break; sleep 0.1; done
call() {   # call TOOL ARGS_JSON → the tool's text, prefixed "ERROR: " when it failed
  { echo '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    echo "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}"
  } | python3 -I "$GHMCP" bridge --name devbox-projects "${SOCK:-$S/sock}" | python3 -c 'import json,sys
for l in sys.stdin:
    m = json.loads(l)
    if m.get("id") == 1:
        r = m.get("result") or {"isError": True, "content": [{"text": m["error"]["message"]}]}
        print(("ERROR: " if r["isError"] else "") + r["content"][0]["text"])'
}
out="$(call list_projects '{}')"
has "list: running one marked" "$out" "▶ alpha (running)"
has "list: two levels deep" "$out" "· work/beta"
has "list: a symlinked folder is the same project" "$out" "▶ linked (running)"
eq "list: not three levels, hidden or without .devbox.conf" "$(grep -c 'deep\|hidden\|plain' <<<"$out" || true)" 0
has "start: a running one isn't started again" "$(call start_project '{"name":"alpha"}')" "alpha is already running"
eq "start: no devbox up for it" "$(cat "$STUB_UP" 2>/dev/null)" ""
has "start: an ambiguous folder name" "$(call start_project '{"name":"beta"}')" "ERROR: beta is more than one project: other/beta, work/beta"
has "start: only listed folders" "$(call start_project '{"name":"../plain"}')" "ERROR: no project ../plain"
has "start: devbox up's output" "$(call start_project '{"name":"work/beta"}')" "work/beta: started"$'\n'"devbox: started beta"
eq "start: devbox up in its folder" "$(cat "$STUB_UP")" "$R/work/beta up"
mkdir -p "$R/broken"; : > "$R/broken/.devbox.conf"
has "start: a failed devbox up is the tool's error" "$(call start_project '{"name":"broken"}')" "ERROR: broken: devbox up failed (3):"
has "start: log in the project" "$(cat "$R/broken/.devbox/logs/projects-up.log")" "devbox: no image"
: > "$STUB_UP"
has "stop: a stopped one" "$(call stop_project '{"name":"work/beta"}')" "work/beta isn't running"
eq "stop: no devbox stop for it" "$(cat "$STUB_UP")" ""
has "stop: devbox stop's output" "$(call stop_project '{"name":"alpha"}')" "alpha: devbox: stopped alpha"
eq "stop: devbox stop in its folder" "$(cat "$STUB_UP")" "$R/alpha stop"
: > "$STUB_UP"; has "restart: devbox restart's output" "$(call restart_project '{"name":"alpha"}')" "alpha: restarted"$'\n'"devbox: made alpha again"
eq "restart: devbox restart in its folder" "$(cat "$STUB_UP")" "$R/alpha restart"
python3 -I "$GHMCP" serve-projects --root "$R" --sock "$S/own" --devbox "$T/bin/devbox" --own "$R/alpha" >"$T/own.log" 2>&1 & own=$!
for _ in $(seq 50); do python3 -I "$GHMCP" ping "$S/own" && break; sleep 0.1; done
ocall() { SOCK="$S/own" call "$@"; }
: > "$STUB_UP"; has "own project: no stop" "$(ocall stop_project '{"name":"alpha"}')" "ERROR: alpha is this session's own project"
has "own project: no restart" "$(ocall restart_project '{"name":"linked"}')" "ERROR: linked is this session's own project"
eq "own project: no devbox run" "$(cat "$STUB_UP")" ""
mkdir -p "$R/slow"; : > "$R/slow/.devbox.conf"
call start_project '{"name":"slow"}' > "$T/slow.out" & first=$!; sleep 0.5
has "start: one devbox up at a time, across servers" "$(ocall restart_project '{"name":"slow"}')" "ERROR: slow: a devbox up or restart is still going there"
wait "$first"; has "start: the first one ends" "$(cat "$T/slow.out")" "slow: started"
eq "start: devbox ran once" "$(cat "$STUB_UP")" "$R/slow up"
: > "$STUB_UP"; has "start: free again once it ended" "$(ocall restart_project '{"name":"slow"}')" "slow: restarted"
kill "$own"; wait "$own" 2>/dev/null || true
has "tools: nothing else" "$(call stop '{}')" "ERROR: unknown tool stop"

if command -v bun >/dev/null; then
  F="$T/fake"; mkdir -p "$F"; export TELEGRAM_STATE_DIR="$T/state" TELEGRAM_BOT_TOKEN=test-token DEVBOX_PROJECTS_SOCK="$S/sock"
  mkdir -p "$TELEGRAM_STATE_DIR"; echo '{"allowFrom":["555","777"]}' > "$TELEGRAM_STATE_DIR/access.json"
  cat > "$F/api.ts" <<'TS'
import { appendFileSync, existsSync, readFileSync, rmSync } from 'fs'
const dir = process.argv[2]
const server = Bun.serve({ port: 0, async fetch(req) {
  const method = new URL(req.url).pathname.split('/').pop()
  const body = await req.json().catch(() => ({}))
  appendFileSync(`${dir}/calls.log`, JSON.stringify({ method, ...body }) + '\n')
  if (method === 'getMe') return Response.json({ ok: true, result: { username: 'test_bot', has_topics_enabled: true } })
  if (method === 'getUpdates') {
    await Bun.sleep(200)
    // A killed daemon's poll still ends here: it must not take the update meant for the next one.
    if (req.signal.aborted || !existsSync(`${dir}/queue.json`)) return Response.json({ ok: true, result: [] })
    const u = JSON.parse(readFileSync(`${dir}/queue.json`, 'utf8')); rmSync(`${dir}/queue.json`)
    return Response.json({ ok: true, result: [u] })
  }
  return Response.json({ ok: true, result: { message_id: 1 } })
} })
console.log(server.port)
TS
  wait_for() { for _ in $(seq 100); do eval "$1" && return 0; sleep 0.1; done; return 1; }
  send() {  # send UPDATE_ID FROM TEXT [THREAD]
    echo "{\"update_id\":$1,\"message\":{\"message_id\":$1,${4:+\"message_thread_id\":$4,}\"chat\":{\"id\":$2,\"type\":\"private\"},\"from\":{\"id\":$2},\"text\":\"$3\"}}" > "$F/queue.json"
    wait_for '[ ! -e "$F/queue.json" ]' || fail "update $1 taken"
  }
  said() { wait_for "grep -qF -- \"$1\" \"\$F/calls.log\"" && ok "$2" || fail "$2: no [$1] in: $(grep sendMessage "$F/calls.log")"; }
  bun "$F/api.ts" "$F" > "$F/port" & api=$!
  wait_for '[ -s "$F/port" ]' || fail "fake API starts"
  TG_API_BASE="http://127.0.0.1:$(cat "$F/port")"; export TG_API_BASE
  daemon() { bun "$ROOT/telegram/scripts/tg-daemon.ts" 2>"$T/d.log" & d=$!; wait_for '[ -S "$TELEGRAM_STATE_DIR/daemon.sock" ]' || fail "daemon listens: $(cat "$T/d.log")"; }
  mkdir -p "$R/a&b"; : > "$R/a&b/.devbox.conf"
  daemon
  send 1 555 /projects; said '▶ alpha (running)' "/projects: the first paired account is the admin"
  said '<code>/devbox alpha restart</code>\n<code>/devbox alpha stop</code>' "/projects: restart and stop for a running one"
  said '<code>/devbox broken</code>' "/projects: just /devbox NAME for a stopped one"
  said '· a&amp;b\n▶ alpha' "/projects: the list is escaped for HTML"
  said '<code>/devbox a&amp;b</code>' "/projects: so are the commands"
  pl="$(grep 'Tap to copy' "$F/calls.log")"
  has "/projects: sent as HTML" "$pl" '"parse_mode":"HTML"'
  eq "/projects: four commands at most" "$(grep -o '<code>' <<<"$pl" | wc -l)" 4
  send 2 777 /projects; said '/projects is for the bot' "/projects: anyone else is refused"
  : > "$STUB_UP"; send 3 555 '/devbox other/beta'; said 'other/beta: started' "/devbox NAME: started"
  eq "/devbox: devbox up in its folder" "$(cat "$STUB_UP")" "$R/other/beta up"
  send 4 555 /devbox; said '/devbox NAME [start|restart|stop]: starts' "/devbox without a name: how to use it"
  : > "$STUB_UP"; send 41 555 '/devbox alpha stop'; said 'alpha: devbox: stopped alpha' "/devbox NAME stop"
  eq "/devbox NAME stop: devbox stop in its folder" "$(cat "$STUB_UP")" "$R/alpha stop"
  : > "$STUB_UP"; send 43 555 '/devbox work/beta restart'; said 'work/beta: restarted' "/devbox NAME restart"
  eq "/devbox NAME restart: devbox restart in its folder" "$(cat "$STUB_UP")" "$R/work/beta restart"
  send 42 555 '/devbox alpha constructor'; said '/devbox NAME [start|restart|stop]: starts' "/devbox NAME WHAT: only start, restart and stop"
  send 5 555 '/devbox nosuch'; said '/devbox: no project nosuch' "/devbox: the server's refusal"
  : > "$STUB_UP"; send 6 555 '/devbox alpha' 42; sleep 1
  eq "/devbox in a topic: not ours" "$(cat "$STUB_UP")$(grep -c 'alpha is already' "$F/calls.log" || true)" "0"
  kill "$d"; wait "$d" 2>/dev/null || true
  TG_ADMIN=777 daemon
  send 7 777 /projects; said '· work/beta' "TG_ADMIN: that account is the admin"
  send 8 555 /devbox@test_bot; said '/devbox is for the bot' "TG_ADMIN: the first paired one isn't then"
  kill "$d"; wait "$d" 2>/dev/null || true
  kill "$srv"; wait "$srv" 2>/dev/null || true
  rm -f "$TELEGRAM_STATE_DIR/daemon.pid"; daemon
  send 9 555 /projects; said "devbox-projects isn't running on the host" "/projects: says when the host's server is down"
  kill "$d" "$api"; wait "$d" "$api" 2>/dev/null || true
else
  echo "  skip the daemon part (no bun; CI runs it)"
  kill "$srv"; wait "$srv" 2>/dev/null || true
fi
done_
