#!/usr/bin/env bash
# Telegram patch: the daemon refuses to start next to a live daemon whose pid it can't see
# (another container), recovers from a dead one, and the hook bridge file name matches.
. "$(dirname "$0")/lib.sh"
echo "test_telegram"
command -v bun >/dev/null || { echo "  skip (no bun; CI runs it)"; exit 0; }

DAEMON="$ROOT/telegram/scripts/tg-daemon.ts"
export TELEGRAM_STATE_DIR="$T/state" TELEGRAM_BOT_TOKEN=test-token
mkdir -p "$TELEGRAM_STATE_DIR"
sock="$TELEGRAM_STATE_DIR/daemon.sock" pidf="$TELEGRAM_STATE_DIR/daemon.pid"
wait_for() { for _ in $(seq 50); do eval "$1" && return 0; sleep 0.1; done; return 1; }

bun "$DAEMON" 2>"$T/a.log" & a=$!
wait_for '[ -S "$sock" ]' && ok "daemon listens" || fail "daemon listens: $(cat "$T/a.log")"

timeout 10 bun "$DAEMON" 2>"$T/b.log"; eq "same-namespace twin exits 0" "$?" 0
has "twin says why" "$(cat "$T/b.log")" "another daemon is running"

echo 999999 > "$pidf"   # holder pid from another pid namespace: not in our /proc
timeout 10 bun "$DAEMON" 2>"$T/c.log"; eq "other-namespace twin exits 0" "$?" 0
has "live socket counts" "$(cat "$T/c.log")" "another daemon is running"
kill -0 "$a" 2>/dev/null && ok "first daemon untouched" || fail "first daemon untouched"

kill "$a"; wait "$a" 2>/dev/null || true
# A killed daemon in a container left its pid, which the next one in a fresh container gets too.
rm -f "$sock"; bash -c 'echo $$ > "$1"; exec bun "$2"' sh "$pidf" "$DAEMON" 2>"$T/s.log" & s=$!
wait_for 'grep -q listening "$T/s.log"' && ok "own pid in a stale pid file: takes over" || fail "own pid in a stale pid file: $(cat "$T/s.log")"
kill "$s" 2>/dev/null; wait "$s" 2>/dev/null || true
echo 999999 > "$pidf"; : > "$sock" 2>/dev/null || true   # dead daemon: stale pid file
bun "$DAEMON" 2>"$T/d.log" & d=$!
wait_for 'grep -q listening "$T/d.log"' && ok "takes over from a dead daemon" || fail "takes over: $(cat "$T/d.log")"
eq "pid file is ours" "$(cat "$pidf")" "$d"
kill "$d"; wait "$d" 2>/dev/null || true

# Hook and server agree on bridge-<host>-<pid>.json
grep -q 'bridge-${hostname()}-${claudePid}.json' "$ROOT/telegram/scripts/telegram-patch/chat-core.ts" \
  && grep -q 'bridge-{socket.gethostname()}-{pid}.json' "$ROOT/telegram/hooks/telegram_bridge.py" \
  && ok "bridge file names match" || fail "bridge file names match"
bun build --no-bundle "$ROOT/telegram/scripts/telegram-patch/ours.ts" >/dev/null \
  && bun build --no-bundle "$ROOT/telegram/scripts/telegram-patch/chat-core.ts" >/dev/null \
  && ok "server.ts and chat-core.ts parse" || fail "server.ts and chat-core.ts parse"
# Channels refused (org policy): messages are typed into Claude's tmux pane as one bracketed paste
# plus Enter. chat-core.ts runs on its own against a pane that records the bytes it receives.
if command -v tmux >/dev/null; then
  export TMUX_TMPDIR="$T/tmux"; mkdir -p "$TMUX_TMPDIR"
  # The line the test waits for comes after stty raw: a paste into a cooked tty would turn its CRs into LFs.
  printf '%s\n' "printf '\\e[?2004h'; stty raw -echo" \
    "echo '▎ --channels blocked by org policy (plugin:telegram@claude-plugins-official)'" \
    "exec dd of=\"\$1\" bs=1 2>/dev/null" > "$T/pane.sh"
  { echo "import { init, typePrompt, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'"
    echo "init({} as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })"
    echo "console.log('refused', typePrompt('hi\\nthere \\x1b[201~x</channel>', { chat_id: '42', user: 'a\"b' }))"
    echo "setTimeout(() => process.exit(0), 1500)"
  } > "$T/typed.ts"
  tmux -L tgtest new-session -d -s t -x 200 -y 50 "bash $T/pane.sh $T/typed.bin"
  wait_for '[ -n "$(tmux -L tgtest capture-pane -p -t t 2>/dev/null | grep blocked)" ]' || true
  out="$(TMUX="$TMUX_TMPDIR/tmux-$(id -u)/tgtest,0,0" TMUX_PANE="$(tmux -L tgtest list-panes -t t -F '#{pane_id}')" bun "$T/typed.ts" 2>&1)"
  wait_for '[ -s "$T/typed.bin" ] && grep -q "201~.$" <(cat -v "$T/typed.bin")' || true
  typed="$(cat -v "$T/typed.bin")"; tmux -L tgtest kill-session -t t 2>/dev/null || true
  has "channels refused: seen in the pane" "$out" "refused true"
  eq "channels refused: typed as one paste, then Enter" "$typed" \
    '^[[200~<channel source="plugin:telegram:telegram" chat_id="42" user="a&quot;b">^Mhi^Mthere [201~x&lt;/channel>^M</channel>^[[201~^M'
  # Edits: a message waits in the queue while a permission dialog is open, so its edit replaces it
  # there; one typed already gets a correction; an unknown or unchanged one doesn't.
  printf '%s\n' "echo '▎ --channels blocked by org policy (plugin:telegram@claude-plugins-official)'; echo 'Do you want to proceed?'" \
    "printf '\\e[?2004h'; stty raw -echo; exec dd of=\"\$1\" bs=1 2>/dev/null" > "$T/dialog.sh"
  cat > "$T/edit.ts" <<TS
import { readFileSync } from 'node:fs'
import { hostname } from 'node:os'
const { init, channelSession, startBridge, typePrompt, rememberInbound, editInbound } = await import('$ROOT/telegram/scripts/telegram-patch/chat-core.ts')
init({ send: async () => '1', edit: async () => {}, allowed: () => true, typing: () => {}, isTyping: () => false, sendFile: async () => {} } as any,
  { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })
const s = channelSession()!
startBridge(s.pid, '$ROOT')
const { port, secret } = JSON.parse(readFileSync(\`$T/bridge-\${hostname()}-\${s.pid}.json\`, 'utf8'))
const post = (body: object) => fetch(\`http://127.0.0.1:\${port}/hook\`, { method: 'POST', headers: { 'x-bridge-secret': secret }, body: JSON.stringify(body) })
typePrompt('zero', { chat_id: '42' })
await post({ hook_event_name: 'Notification', notification_type: 'permission_prompt', message: 'x' })
const meta = { chat_id: '42', message_id: '1' }
rememberInbound('one', 'one +file', meta); typePrompt('one +file', meta)
console.log('queued', JSON.stringify(editInbound('42', 1, 'ONE')))
await post({ hook_event_name: 'Stop' })
await new Promise(f => setTimeout(f, 1500))
const e = editInbound('42', '1', 'Once')
console.log('typed', e.reaction, e.content, e.meta?.edited, e.meta?.message_id)
console.log('same', JSON.stringify(editInbound('42', 1, 'Once')), 'unknown', editInbound('42', 3, 'x').reaction, 'other chat', editInbound('7', 1, 'x').reaction)
process.exit(0)
TS
  tmux -L tgtest new-session -d -s e -x 200 -y 50 "bash $T/dialog.sh $T/edit.bin"
  wait_for '[ -n "$(tmux -L tgtest capture-pane -p -t e 2>/dev/null | grep blocked)" ]' || true
  out="$(cd "$T" && TMUX="$TMUX_TMPDIR/tmux-$(id -u)/tgtest,0,0" TMUX_PANE="$(tmux -L tgtest list-panes -t e -F '#{pane_id}')" \
    bash -c 'exec -a claude bash -c "bun \"\$1\"; :" sh "$1" --channels plugin:telegram@claude-plugins-official' sh "$T/edit.ts" 2>&1)"
  typed="$(cat -v "$T/edit.bin")"; tmux -L tgtest kill-session -t e 2>/dev/null || true
  has "edit of a queued message: replaced in the queue" "$out" 'queued {"reaction":"👌"}'
  has "edit of a typed message: a correction" "$out" "typed ✍ Once +file true 1"
  has "unchanged edit: nothing; unknown message or chat: too late" "$out" "same {} unknown 🤷 other chat 🤷"
  eq "edit of a queued message: only the new text is typed" "$typed" \
    '^[[200~<channel source="plugin:telegram:telegram" chat_id="42">^Mzero^M</channel>^[[201~^M^[[200~<channel source="plugin:telegram:telegram" chat_id="42" message_id="1">^MONE +file^M</channel>^[[201~^M'
  # The status in a private chat is a draft, ⏹ off (STOP_BUTTON); its update still interrupts Claude (Esc in
  # its pane) and ends the turn; the final line comes as a silent message. A group's status stays a message, edited.
  cat > "$T/draft.ts" <<TS
import { readFileSync } from 'node:fs'
import { hostname } from 'node:os'
const { init, channelSession, startBridge, replied, stopTurn } = await import('$ROOT/telegram/scripts/telegram-patch/chat-core.ts')
const calls: string[] = []
let drafted = 0
init({ send: async (c: string, t: string, o: any) => { calls.push(\`send \${c} \${JSON.stringify(t.split('\n')[0])}\${o?.silent ? ' silent' : ''}\`); return 1 },
  edit: async (c: string) => { calls.push(\`edit \${c}\`) }, delete: async () => {}, sendFile: async () => {},
  typing: () => {}, isTyping: () => true, allowed: () => true, draftable: (c: string) => !c.startsWith('-'),
  draft: async (c: string, id: number, t: string, stop: boolean) => { drafted = id; calls.push(\`draft \${c} \${t.split('\n')[0]} \${stop}\`) },
} as any, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })
const s = channelSession()!
startBridge(s.pid, '$T')
const { port, secret } = JSON.parse(readFileSync(\`$T/bridge-\${hostname()}-\${s.pid}.json\`, 'utf8'))
const post = (body: object) => fetch(\`http://127.0.0.1:\${port}/hook\`, { method: 'POST', headers: { 'x-bridge-secret': secret }, body: JSON.stringify(body) })
const sleep = (ms: number) => new Promise(f => setTimeout(f, ms))
const turn = async (chat: string, id: string) => {
  await post({ hook_event_name: 'UserPromptSubmit', prompt: \`<channel source="plugin:telegram:telegram" chat_id="\${chat}">hi</channel>\` })
  await post({ hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_use_id: id, tool_input: { description: 'List files' } })
  await sleep(500)
}
await turn('42', 'a')
stopTurn('42', drafted + 1)
calls.push('wrong draft id')
stopTurn('42', drafted)
await sleep(300)
await turn('42', 'b')
replied('42')
await post({ hook_event_name: 'PostToolUse', tool_name: 'Bash', tool_use_id: 'b', tool_input: {} })
await post({ hook_event_name: 'Stop' })
await sleep(300)
calls.push('group')
await turn('-100', 'c')
await post({ hook_event_name: 'Stop' })
await sleep(300)
console.log(calls.join('\n'))
process.exit(0)
TS
  tmux -L tgtest new-session -d -s d -x 200 -y 50 "stty raw -echo; exec dd of=$T/draft.bin bs=1 2>/dev/null"
  wait_for 'tmux -L tgtest list-panes -t d >/dev/null 2>&1' || true
  out="$(cd "$T" && TG_STATUS_DELAY_MS=100 TMUX="$TMUX_TMPDIR/tmux-$(id -u)/tgtest,0,0" TMUX_PANE="$(tmux -L tgtest list-panes -t d -F '#{pane_id}')" \
    bash -c 'exec -a claude bash -c "bun \"\$1\"; :" sh "$1" --channels plugin:telegram@claude-plugins-official' sh "$T/draft.ts" 2>"$T/draft.err")"
  wait_for '[ -s "$T/draft.bin" ]' || true
  pressed="$(cat -v "$T/draft.bin")"; tmux -L tgtest kill-session -t d 2>/dev/null || true
  eq "status draft: ⏹ off, one stop, the final lines, a group's message" "$out" "$(cat <<'EOT'
draft 42 ⚙️ Bash: List files false
wrong draft id
send 42 "⏹ Stopped after 0:00 · 0 tools" silent
draft 42 ⚙️ Bash: List files false
send 42 "✅ Done in 0:00 · 1 tool" silent
group
send -100 "⚙️ Bash: List files" silent
edit -100
send -100 "✅ Done in 0:00 · 0 tools"
EOT
)"
  eq "status draft: ⏹ is Esc in Claude's pane, once" "$pressed" '^['
  # Claude Code 2.1.316 hides the refusal line ("1 more notice hidden"); the server's MCP log says it.
  { echo "import { init, channelSession, typePrompt, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'"
    echo "init({} as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })"
    echo "console.log('cwd', channelSession()?.cwd, 'refused', typePrompt('hi', { chat_id: '42' }))"
    echo "setTimeout(() => process.exit(0), 1500)"
  } > "$T/log.ts"
  logdir="$T/cache/claude-cli-nodejs/$(realpath "$T" | sed 's/[^A-Za-z0-9]/-/g')/mcp-logs-plugin-telegram-telegram"
  mkdir -p "$logdir"
  for want in registered skipped; do
    rm -f "$logdir"/* "$T/log.bin"
    echo '{"debug":"Channel notifications registered","timestamp":"x"}' > "$logdir/2000-01-01T00-00-00-000Z.jsonl"
    echo "{\"debug\":\"Channel notifications $want: channels not enabled by org policy\",\"timestamp\":\"x\"}" \
      > "$logdir/$(date -u -d '-2 sec' +%Y-%m-%dT%H-%M-%S-000Z).jsonl"
    echo '{"debug":"Channel notifications registered","timestamp":"x"}' > "$logdir/2999-01-01T00-00-00-000Z.jsonl"
    tmux -L tgtest new-session -d -s l -x 200 -y 50 "printf '\\e[?2004h'; stty raw -echo; exec dd of=$T/log.bin bs=1 2>/dev/null"
    wait_for 'tmux -L tgtest list-panes -t l >/dev/null 2>&1' || true
    out="$(cd "$T" && XDG_CACHE_HOME="$T/cache" TMUX="$TMUX_TMPDIR/tmux-$(id -u)/tgtest,0,0" TMUX_PANE="$(tmux -L tgtest list-panes -t l -F '#{pane_id}')" \
      bash -c 'exec -a claude bash -c "bun \"\$1\"; :" sh "$1" --channels plugin:telegram@claude-plugins-official' sh "$T/log.ts" 2>&1)"
    if [ "$want" = skipped ]; then
      wait_for '[ -s "$T/log.bin" ] && grep -q "201~.$" <(cat -v "$T/log.bin")' || true
      has "channels skipped (MCP log): typed" "$out" "cwd $(realpath "$T") refused true"
      eq "channels skipped (MCP log): one paste, then Enter" "$(cat -v "$T/log.bin")" '^[[200~<channel source="plugin:telegram:telegram" chat_id="42">^Mhi^M</channel>^[[201~^M'
    else
      has "channels registered (MCP log): not typed" "$out" "cwd $(realpath "$T") refused false"
    fi
    tmux -L tgtest kill-session -t l 2>/dev/null || true
  done
  # OpenCode as the parent (it starts the server as an MCP server): a session without --channels,
  # whose messages are typed although nothing on the screen says channels are refused.
  { echo "import { init, channelSession, typePrompt, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'"
    echo "init({} as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })"
    echo "console.log('before', typePrompt('x', {}), 'cwd', channelSession()?.cwd, 'typed', typePrompt('hi', { chat_id: '42' }))"
    echo "setTimeout(() => process.exit(0), 1500)"
  } > "$T/oc.ts"
  tmux -L tgtest new-session -d -s o -x 200 -y 50 "printf '\\e[?2004h'; stty raw -echo; exec dd of=$T/oc.bin bs=1 2>/dev/null"
  wait_for 'tmux -L tgtest list-panes -t o >/dev/null 2>&1' || true
  out="$(cd "$T" && TMUX="$TMUX_TMPDIR/tmux-$(id -u)/tgtest,0,0" TMUX_PANE="$(tmux -L tgtest list-panes -t o -F '#{pane_id}')" \
    bash -c 'exec -a opencode bash -c "bun \"\$1\"; :" sh "$1"' sh "$T/oc.ts" 2>&1)"
  wait_for '[ -s "$T/oc.bin" ] && grep -q "201~.$" <(cat -v "$T/oc.bin")' || true
  typed="$(cat -v "$T/oc.bin")"; tmux -L tgtest kill-session -t o 2>/dev/null || true
  has "opencode parent: a session, messages typed" "$out" "before false cwd $(realpath "$T") typed true"
  eq "opencode parent: typed as one paste, then Enter" "$typed" '^[[200~<channel source="plugin:telegram:telegram" chat_id="42">^Mhi^M</channel>^[[201~^M'
  # Its commands: /new and /compact are OpenCode's own, typed; the rest answer that they aren't supported.
  { echo "import { init, channelSession, newSession, terminalCommand, costReport, resumeList, restart, opencodeNo, opencodeHelp, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'"
    echo "init({} as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })"
    echo "const r = async (t: string) => console.log(t)"
    echo "console.log(opencodeNo('login'), opencodeHelp()); channelSession()"
    echo "await newSession('42', r); await new Promise(f => setTimeout(f, 700)); await terminalCommand('compact', '', r)"
    echo "await terminalCommand('compact', 'keep x', r); await terminalCommand('model', 'm', r); await costReport(r); await costReport(r, 'context'); await resumeList(r); await restart('42', 'continue', undefined, r); await restart('42', 'continue', undefined, r, 'mcp')"
    echo "console.log(opencodeNo('login'), opencodeHelp()!.split('\\n')[0]); setTimeout(() => process.exit(0), 1000)"
  } > "$T/occ.ts"
  tmux -L tgtest new-session -d -s c -x 200 -y 50 "printf '\\e[?2004h'; stty raw -echo; exec dd of=$T/occ.bin bs=1 2>/dev/null"
  wait_for 'tmux -L tgtest list-panes -t c >/dev/null 2>&1' || true
  out="$(cd "$T" && TMUX="$TMUX_TMPDIR/tmux-$(id -u)/tgtest,0,0" TMUX_PANE="$(tmux -L tgtest list-panes -t c -F '#{pane_id}')" \
    bash -c 'exec -a opencode bash -c "bun \"\$1\"; :" sh "$1"' sh "$T/occ.ts" 2>&1)"
  wait_for '[ -s "$T/occ.bin" ] && grep -q "compact.*201~.$" <(cat -v "$T/occ.bin")' || true
  typed="$(cat -v "$T/occ.bin")"; tmux -L tgtest kill-session -t c 2>/dev/null || true
  eq "opencode commands: /new and /compact typed" "$typed" '^[[200~/new^[[201~^M^[[200~/compact^[[201~^M'
  eq "opencode commands: the others say what to do instead" "$out" "undefined undefined
Typed /new into OpenCode.
Typed /compact into OpenCode.
OpenCode's /compact takes no instructions.
/model isn't supported with OpenCode yet. Pick a model with /models in its terminal (devbox attach).
/cost isn't supported with OpenCode yet. Its terminal shows the tokens and the context % (devbox attach); opencode stats sums up the cost.
/context isn't supported with OpenCode yet. Its terminal shows the tokens and the context % (devbox attach); opencode stats sums up the cost.
/resume isn't supported with OpenCode yet. Pick a session with /sessions in its terminal (devbox attach).
/restart isn't supported with OpenCode yet. Run devbox restart on the host; /new starts a fresh session.
/mcp isn't supported with OpenCode yet. Run devbox restart on the host: OpenCode connects its MCP servers at start.
/login isn't supported with OpenCode yet. It is a command of Claude Code. Messages you send here are typed into the OpenCode session of this topic; it answers with the reply tool."
else echo "  skip typed prompts (no tmux)"; fi
# The start notice says how full the context is: --continue takes the newest transcript, --resume ID its own.
proj="$T/cfg/projects/$(realpath "$T" | sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$proj"
usage() { echo "{\"type\":\"assistant\",\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":$1,\"cache_read_input_tokens\":0}}}"; }
usage 50000 > "$proj/11111111-1111-1111-1111-111111111111.jsonl"
usage 84000 > "$proj/22222222-2222-2222-2222-222222222222.jsonl"; touch -d '-1 hour' "$proj/11111111-1111-1111-1111-111111111111.jsonl"
{ echo "import { init, channelSession, withContext, costReport, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'"
  echo "init({} as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })"
  echo "const s = channelSession()!"
  echo "if (process.env.CTX_CMD) await costReport(async t => console.log(t), 'context')"
  echo "else console.log(withContext('🟢 Session started', s.pid, s.cwd))"
} > "$T/ctx.ts"
# No `bash -c` in the stub's arguments: -c is claude's --continue.
printf 'bun "%s"; :\n' "$T/ctx.ts" > "$T/ctx.sh"
ctx() { (cd "$T" && CLAUDE_CONFIG_DIR="$T/cfg" bash -c 'exec -a claude bash "$@" --channels plugin:telegram@claude-plugins-official' sh "$T/ctx.sh" "$@" 2>&1); }
eq "start notice: fresh" "$(ctx)" $'🟢 Session started\n🆕 Fresh conversation, empty context.'
eq "start notice: --continue" "$(ctx --continue)" $'🟢 Session started\n📚 Context: 42% (84k/200k), the conversation goes on.'
eq "start notice: --resume ID" "$(ctx --resume 11111111-1111-1111-1111-111111111111)" $'🟢 Session started\n📚 Context: 25% (50k/200k), the conversation goes on.'
eq "start notice: --resume picker" "$(ctx --resume)" '🟢 Session started'
# /context before Claude's first hook event: the same session as the notice.
eq "/context before any hook event: fresh" "$(CTX_CMD=1 ctx)" 'Context: empty, a fresh session.'
has "/context before any hook event: --continue" "$(CTX_CMD=1 ctx --continue)" 'Context: 42% (84000 of 200000 tokens), m'
# OpenCode with its server (DEVBOX_OPENCODE_URL, session.sh): messages and commands are calls of its API.
# A stub of the server records them; nothing is typed, so no pane is needed.
cat > "$T/ocs.ts" <<TS
const calls: string[] = []
let made = 0
const tokens = { input: 1000, output: 5, reasoning: 0, cache: { read: 500, write: 0 } }
// A turn as OpenCode 1.19.5 reports it: the prompt, tools, a permission answered in the terminal and one
// left for the chat, a subagent's session going idle, the chat's own tool, the answer, idle.
const part = (sessionID: string, messageID: string, p: object) => ({ type: 'message.part.updated', properties: { sessionID, part: { messageID, ...p } } })
const tool = (callID: string, name: string, status: string, input: object) => part('ses_a', 'm2', { type: 'tool', tool: name, callID, state: { status, input } })
const events = [
  { type: 'server.connected', properties: {} },
  { type: 'message.updated', properties: {} },
  { type: 'message.updated', properties: { sessionID: 'ses_a', info: { id: 'm1', role: 'user' } } },
  part('ses_a', 'm1', { type: 'text', text: '<channel source="plugin:telegram:telegram" chat_id="42">\\nhi\\n</channel>' }),
  { type: 'message.updated', properties: { sessionID: 'ses_a', info: { id: 'm2', role: 'assistant' } } },
  tool('c1', 'bash', 'pending', {}), tool('c1', 'bash', 'running', { command: 'ls' }), tool('c1', 'bash', 'running', { command: 'ls' }), tool('c1', 'bash', 'completed', { command: 'ls' }),
  tool('c2', 'edit', 'running', { filePath: '/p/a.ts' }), tool('c2', 'edit', 'completed', { filePath: '/p/a.ts' }), tool('c3', 'read', 'running', {}), tool('c3', 'read', 'error', {}),
  { type: 'permission.asked', properties: { id: 'per_2', sessionID: 'ses_a', permission: 'edit', patterns: ['a.ts'], always: [] } },
  { type: 'permission.replied', properties: { sessionID: 'ses_a', requestID: 'per_2', reply: 'reject' } },
  { type: 'permission.asked', properties: { id: 'per_1', sessionID: 'ses_a', permission: 'bash', patterns: ['rm <x>'], always: ['rm *'] } },
  { type: 'session.created', properties: { sessionID: 'ses_b', info: { id: 'ses_b', parentID: 'ses_a' } } },
  { type: 'session.idle', properties: { sessionID: 'ses_b' } },
  tool('c4', 'telegram_react', 'running', {}), tool('c4', 'telegram_react', 'completed', {}),
  part('ses_a', 'm2', { type: 'text', text: 'All <done>.' }),
  { type: 'session.idle', properties: { sessionID: 'ses_a' } },
]
const stub = Bun.serve({ hostname: '127.0.0.1', port: 0, async fetch(req) {
  const u = new URL(req.url), body = req.method === 'POST' ? await req.text() : ''
  calls.push(\`\${req.method} \${u.pathname}\${u.search}\${body && body !== '{}' ? ' ' + body : ''}\`)
  const at = \`\${req.method} \${u.pathname}\`
  if (at === 'GET /session') return Response.json(made ? [{ id: 'ses_' + made, title: 'Latest', time: { created: 1, updated: 1 } }, { id: 'ses_0', title: 'Older <b>', time: { created: 1, updated: Date.now() - 7200_000 } }] : [])
  if (at === 'POST /session') return Response.json({ id: 'ses_' + ++made, time: { created: 1, updated: 1 } })
  if (/^GET .session.ses_\\w+\$/.test(at)) return Response.json({ id: u.pathname.slice(9), title: 'First', cost: 0.5, tokens, time: { created: 1, updated: 1 } })
  if (at.endsWith('/message')) return Response.json([{ info: { role: 'user' } }, { info: { role: 'assistant', providerID: 'p', modelID: 'm', tokens } }])
  if (at === 'GET /config/providers') return Response.json({ providers: [{ id: 'p', models: { m: { limit: { context: 10000 } }, n: {} } }], default: {} })
  if (at === 'GET /mcp') return Response.json({ gh: { status: 'connected' }, x: { status: 'failed', error: 'boom' } })
  if (at.endsWith('/prompt_async')) return new Response(null, { status: 204 })
  if (at === 'GET /event') { calls.pop(); return new Response(events.splice(0).map(e => \`data: \${JSON.stringify(e)}\n\n\`).join(''), { headers: { 'content-type': 'text/event-stream' } }) }
  if (at === 'GET /permission' || at === 'GET /question' || at === 'GET /session/status') { calls.pop(); return Response.json(at.endsWith('status') ? {} : []) }
  return Response.json(true)
} })
process.env.DEVBOX_OPENCODE_URL = \`http://127.0.0.1:\${stub.port}/\`
const { init, channelSession, startBridge, hasAsk, askButton, typePrompt, newSession, terminalCommand, costReport, resumeList, restart, opencodeHelp, SESSION_ID_RE } = await import('$ROOT/telegram/scripts/telegram-patch/chat-core.ts')
let asked = ''
const io = { send: async (c: string, t: string, out?: any) => {
  const buttons = out?.buttons ? JSON.stringify(out.buttons) : ''
  asked = /ask:([0-9a-f]{8}):o0/.exec(buttons)?.[1] ?? asked
  console.log('send', c, t, buttons.replace(/ask:[0-9a-f]{8}/g, 'ask:ID')); return t },
  edit: async (c: string, id: string, t: string) => console.log('edit', t.split('\\n').pop()), allowed: () => true, typing: () => {}, isTyping: () => true }
init(io as any, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })
const r = async (t: string, out?: any) => console.log(t.replace(/· \\d+h\\d+m ago · current/, '· current') + (out?.buttons ? ' ' + JSON.stringify(out.buttons) : ''))
const sent = () => new Promise(f => setTimeout(f, 300))
const session = channelSession()!
startBridge(session.pid, '$T/repo'); await sent()
console.log('permission', hasAsk(asked)); askButton(asked, 'o0'); await sent()
console.log('session', session != null, 'typed', typePrompt('hi', { chat_id: '42' })); await sent()
await costReport(r); await terminalCommand('model', 'zz', r); await terminalCommand('model', 'n', r)
typePrompt('again', { chat_id: '42' }); await sent()
await terminalCommand('compact', '', r); await terminalCommand('compact', 'keep x', r)
await restart('42', 'fresh', undefined, r); await newSession('42', r); await resumeList(r)
await restart('42', 'resume', 'ses_1', r); await restart('42', 'continue', undefined, r); await restart('42', 'continue', undefined, r, 'mcp')
console.log(SESSION_ID_RE.test('ses_e07a38eb3ffef6P0Hz6T8xfHoo'), SESSION_ID_RE.test('ses_x;rm'), opencodeHelp()!.split('\\n')[0])
console.log(calls.join('\\n'))
process.exit(0)
TS
git init -q "$T/repo" && git -C "$T/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
out="$(cd "$T" && env -u TMUX_PANE -u DEVBOX_RESUME bash -c 'exec -a opencode bash -c "bun \"\$1\"; :" sh "$1"' sh "$T/ocs.ts" 2>&1)"
eq "opencode server: messages and commands through its API, the turn and permissions from its events" "$out" "$(cat <<'EOT'
telegram channel: OpenCode event skipped: TypeError: undefined is not an object (evaluating 'p.info.id')
send 42 🔐 <b>OpenCode asks: edit</b>
<blockquote expandable><code>a.ts</code></blockquote> [[{"label":"✅ Allow","data":"ask:ID:ok"},{"label":"❌ Deny","data":"ask:ID:other"}]]
send 42 🔐 <b>OpenCode asks: bash</b>
<blockquote expandable><code>rm &lt;x&gt;</code></blockquote> [[{"label":"✅ Allow","data":"ask:ID:ok"},{"label":"❌ Deny","data":"ask:ID:other"}],[{"label":"♾ Always: rm *","data":"ask:ID:o0"}]]
send 42 ✅ Done in 0:00 · 3 tools · 1 failed · 1 file edited
No reply was sent to Telegram.
<blockquote expandable><code>All &lt;done&gt;.</code></blockquote> 
edit ❌ Denied
permission true
session true typed true
Context: 15% (1500 of 10000 tokens), p/m
This session: 1000 input, 5 output, 500 cache read, 0 cache write tokens
Cost: $0.50
No single model is named zz. /model NAME, one of: p/m, p/n
Messages from here now go to p/n.
Compacting the OpenCode session…
Compacted.
OpenCode's /compact takes no instructions.
Started a fresh OpenCode session. The previous one is kept: /resume here, or ctrl+x l in the terminal (devbox attach).
Started a fresh OpenCode session. The previous one is kept: /resume here, or ctrl+x l in the terminal (devbox attach).
Recent OpenCode sessions of this project:

1. <b>Latest</b> · current
2. <b>Older &lt;b&gt;</b> · 2h0m ago [[{"label":"2. Older <b>","data":"resume:ses_0"}]]
Switched to the session "First".
OpenCode keeps running, and its conversation with it: nothing to restart. /restart starts a fresh session.
OpenCode's MCP servers:
gh: connected
x: failed: boom
true false Messages you send here go to the OpenCode session of this topic; it answers with the reply tool.
POST /permission/per_1/reply {"reply":"always"}
POST /tui/select-session {"sessionID":"ses_a"}
POST /session/ses_a/prompt_async {"parts":[{"type":"text","text":"<channel source=\"plugin:telegram:telegram\" chat_id=\"42\">\nhi\n</channel>"}]}
GET /session/ses_a
GET /session/ses_a/message
GET /config/providers
GET /config/providers
GET /config/providers
POST /tui/select-session {"sessionID":"ses_a"}
POST /session/ses_a/prompt_async {"parts":[{"type":"text","text":"<channel source=\"plugin:telegram:telegram\" chat_id=\"42\">\nagain\n</channel>"}],"model":{"providerID":"p","modelID":"n"}}
GET /session/ses_a/message
POST /session/ses_a/summarize {"providerID":"p","modelID":"n"}
POST /session
POST /tui/select-session {"sessionID":"ses_1"}
POST /session
POST /tui/select-session {"sessionID":"ses_2"}
GET /session?roots=true&limit=8
GET /session/ses_1
POST /tui/select-session {"sessionID":"ses_1"}
GET /mcp
POST /mcp/x/connect
GET /mcp
EOT
)"
# OpenCode's question tool (question.asked, shapes of 1.19.5): the questions come with option buttons and
# the answers go back to /question/ID/reply, a list of labels per question; one answered in the terminal
# closes its message; one handed to the terminal keeps its options in the message.
cat > "$T/ocq.ts" <<TS
const calls: string[] = []
const events = [
  { type: 'message.updated', properties: { sessionID: 'ses_a', info: { id: 'm1', role: 'user' } } },
  { type: 'message.part.updated', properties: { sessionID: 'ses_a', part: { messageID: 'm1', type: 'text', text: '<channel source="plugin:telegram:telegram" chat_id="42">\\nhi\\n</channel>' } } },
  { type: 'question.asked', properties: { id: 'que_1', sessionID: 'ses_a', questions: [
    { question: 'Python <version>?', header: 'Python', options: [{ label: '3.11', description: 'older' }, { label: '3.12', description: 'newer' }] },
    { question: 'Linters?', header: 'Lint', multiple: true, options: [{ label: 'ruff', description: '' }, { label: 'mypy', description: '' }] },
  ] } },
  { type: 'question.asked', properties: { id: 'que_2', sessionID: 'ses_a', questions: [{ question: 'Docs?', header: 'Docs', options: [{ label: 'yes', description: '' }] }] } },
  { type: 'question.replied', properties: { sessionID: 'ses_a', requestID: 'que_2', answers: [['yes']] } },
  { type: 'question.asked', properties: { id: 'que_3', sessionID: 'ses_a', questions: [{ question: 'Add deps?', header: 'Deps', options: [{ label: 'yes', description: 'install' }, { label: 'no', description: '' }] }] } },
]
const stub = Bun.serve({ hostname: '127.0.0.1', port: 0, async fetch(req) {
  const u = new URL(req.url)
  if (u.pathname === '/event') return new Response(events.splice(0).map(e => \`data: \${JSON.stringify(e)}\n\n\`).join(''), { headers: { 'content-type': 'text/event-stream' } })
  if (['/permission', '/question', '/session/status'].includes(u.pathname)) return Response.json(u.pathname.endsWith('status') ? {} : [])
  calls.push(\`\${req.method} \${u.pathname} \${await req.text()}\`)
  return Response.json(true)
} })
process.env.DEVBOX_OPENCODE_URL = \`http://127.0.0.1:\${stub.port}\`
// OpenCode waits for the reply as long as it takes: no question gets AskUserQuestion's 25-minute timeout.
const longTimers: number[] = []
const setTimeout0 = globalThis.setTimeout
globalThis.setTimeout = ((f: any, ms?: number, ...rest: any[]) => { if ((ms ?? 0) >= 20 * 60_000) longTimers.push(ms!); return setTimeout0(f, ms, ...rest) }) as any
const { init, channelSession, startBridge, askButton } = await import('$ROOT/telegram/scripts/telegram-patch/chat-core.ts')
const ids: string[] = []
const io = { send: async (c: string, t: string, out?: any) => {
  const buttons = out?.buttons ? JSON.stringify(out.buttons) : ''
  const id = /ask:([0-9a-f]{8}):/.exec(buttons)?.[1]
  if (id) ids.push(id)
  console.log('send', c, t, buttons.replace(/ask:[0-9a-f]{8}/g, 'ask:ID')); return t },
  edit: async (c: string, id: string, t: string, out?: any) => console.log('edit', t, out?.buttons ? JSON.stringify(out.buttons).replace(/ask:[0-9a-f]{8}/g, 'ask:ID') : ''),
  allowed: () => true, typing: () => {}, isTyping: () => true }
init(io as any, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })
const sent = () => new Promise(f => setTimeout(f, 300))
startBridge(channelSession()!.pid, '$T/repo'); await sent()
askButton(ids[0]!, 'o1'); askButton(ids[0]!, 'o0'); askButton(ids[0]!, 'o1'); askButton(ids[0]!, 'ok'); await sent()
askButton(ids[2]!, 'term'); await sent()
console.log('long timers:', longTimers.length)
console.log(calls.join('\\n'))
process.exit(0)
TS
out="$(cd "$T" && env -u TMUX_PANE -u DEVBOX_RESUME bash -c 'exec -a opencode bash -c "bun \"\$1\"; :" sh "$1"' sh "$T/ocq.ts" 2>&1)"
eq "opencode server: its questions as buttons, answered through its API or in its terminal" "$out" "$(cat <<'EOT'
send 42 ❓ Question 1/2
<b>Python &lt;version&gt;?</b>

1. <b>3.11</b> — older
2. <b>3.12</b> — newer [[{"label":"3.11","data":"ask:ID:o0"}],[{"label":"3.12","data":"ask:ID:o1"}],[{"label":"✏️ Other","data":"ask:ID:other"}],[{"label":"🖥 Answer in terminal","data":"ask:ID:term"}]]
send 42 ❓ OpenCode asks
<b>Docs?</b>

1. <b>yes</b> [[{"label":"yes","data":"ask:ID:o0"}],[{"label":"✏️ Other","data":"ask:ID:other"}],[{"label":"🖥 Answer in terminal","data":"ask:ID:term"}]]
send 42 ❓ OpenCode asks
<b>Add deps?</b>

1. <b>yes</b> — install
2. <b>no</b> [[{"label":"yes","data":"ask:ID:o0"}],[{"label":"no","data":"ask:ID:o1"}],[{"label":"✏️ Other","data":"ask:ID:other"}],[{"label":"🖥 Answer in terminal","data":"ask:ID:term"}]]
edit <b>Docs?</b>
→ yes

🖥 Answered in the terminal 
edit ❓ Question 2/2
<b>Linters?</b>

1. <b>ruff</b>
2. <b>mypy</b>

Pick any, then Submit. [[{"label":"☐ ruff","data":"ask:ID:o0"}],[{"label":"☐ mypy","data":"ask:ID:o1"}],[{"label":"✅ Submit","data":"ask:ID:ok"},{"label":"✏️ Other","data":"ask:ID:other"}],[{"label":"🖥 Answer in terminal","data":"ask:ID:term"}]]
edit ❓ Question 2/2
<b>Linters?</b>

1. <b>ruff</b>
2. <b>mypy</b>

Pick any, then Submit. [[{"label":"☑ ruff","data":"ask:ID:o0"}],[{"label":"☐ mypy","data":"ask:ID:o1"}],[{"label":"✅ Submit","data":"ask:ID:ok"},{"label":"✏️ Other","data":"ask:ID:other"}],[{"label":"🖥 Answer in terminal","data":"ask:ID:term"}]]
edit ❓ Question 2/2
<b>Linters?</b>

1. <b>ruff</b>
2. <b>mypy</b>

Pick any, then Submit. [[{"label":"☑ ruff","data":"ask:ID:o0"}],[{"label":"☑ mypy","data":"ask:ID:o1"}],[{"label":"✅ Submit","data":"ask:ID:ok"},{"label":"✏️ Other","data":"ask:ID:other"}],[{"label":"🖥 Answer in terminal","data":"ask:ID:term"}]]
edit <b>Python &lt;version&gt;?</b>
→ 3.12

<b>Linters?</b>
→ ruff, mypy

✅ Answered 
edit <b>Add deps?</b>
1. <b>yes</b> — install
2. <b>no</b>
→ —

🖥 Handed to the terminal 
long timers: 0
POST /question/que_1/reply {"answers":[["3.12"],["ruff","mypy"]]}
EOT
)"
# OpenCode's turn from its events: two quick messages make one session; a request still pending at
# connect comes once; apply_patch counts its files; a pruned (compacted) tool part, OpenCode's
# synthetic "continue" prompt and another session's tools and idle don't touch the turn; an error
# reported twice is one notice; a question without free text has no Other.
cat > "$T/oct.ts" <<TS
const calls: string[] = []
const part = (sessionID: string, messageID: string, p: object) => ({ type: 'message.part.updated', properties: { sessionID, part: { messageID, sessionID, ...p } } })
const tool = (sessionID: string, callID: string, name: string, status: string, input: object, time: object = {}) =>
  part(sessionID, 'm2', { type: 'tool', tool: name, callID, state: { status, input, time } })
const pending = { id: 'per_9', sessionID: 'ses_1', permission: 'bash', patterns: ['curl x'], always: [] }
const events = [
  { type: 'message.updated', properties: { sessionID: 'ses_1', info: { id: 'm1', role: 'user' } } },
  part('ses_1', 'm1', { type: 'text', text: '<channel source="plugin:telegram:telegram" chat_id="42">\\none\\n</channel>' }),
  { type: 'message.updated', properties: { sessionID: 'ses_1', info: { id: 'm2', role: 'assistant' } } },
  tool('ses_1', 'p1', 'apply_patch', 'running', { patchText: '*** Begin Patch\\n*** Add File: a.py\\n+x\\n*** Update File: b.py\\n@@\\n*** Update File: c.py\\n*** Move to: d.py\\n@@\\n*** End Patch' }),
  tool('ses_1', 'p1', 'apply_patch', 'completed', { patchText: '*** Begin Patch\\n*** Add File: a.py\\n+x\\n*** Update File: b.py\\n@@\\n*** Update File: c.py\\n*** Move to: d.py\\n@@\\n*** End Patch' }),
  tool('ses_1', 'c0', 'edit', 'completed', { filePath: '/p/old.ts' }, { start: 1, end: 2, compacted: 3 }),
  { type: 'message.updated', properties: { sessionID: 'ses_1', info: { id: 'm3', role: 'user' } } },
  part('ses_1', 'm3', { type: 'text', text: 'Continue if you have next steps', synthetic: true }),
  { type: 'permission.asked', properties: pending }, { type: 'permission.asked', properties: pending },
  tool('ses_old', 'c9', 'bash', 'running', { command: 'sleep 9' }),
  { type: 'session.idle', properties: { sessionID: 'ses_old' } },
  { type: 'session.error', properties: { sessionID: 'ses_1', error: { name: 'APIError', data: { message: 'boom' } } } },
  { type: 'session.error', properties: { sessionID: 'ses_1', error: { name: 'APIError', data: { message: 'boom' } } } },
  { type: 'question.asked', properties: { id: 'que_7', sessionID: 'ses_1', questions: [{ question: 'Pick', header: 'P', custom: false, options: [{ label: 'a', description: '' }] }] } },
  part('ses_1', 'm2', { type: 'text', text: 'Done.' }),
  { type: 'session.idle', properties: { sessionID: 'ses_1' } },
]
let made = 0
const stub = Bun.serve({ hostname: '127.0.0.1', port: 0, async fetch(req) {
  const u = new URL(req.url)
  if (u.pathname === '/event') return new Response(events.splice(0).map(e => \`data: \${JSON.stringify(e)}\n\n\`).join(''), { headers: { 'content-type': 'text/event-stream' } })
  if (u.pathname === '/permission') return Response.json([pending])
  if (u.pathname === '/question') return Response.json([])
  if (u.pathname === '/session/status') return Response.json({})
  calls.push(\`\${req.method} \${u.pathname}\`)
  if (req.method === 'POST' && u.pathname === '/session') { await new Promise(r => setTimeout(r, 50)); return Response.json({ id: 'ses_' + ++made, time: { created: 1, updated: 1 } }) }
  return new Response(null, { status: 204 })
} })
process.env.DEVBOX_OPENCODE_URL = \`http://127.0.0.1:\${stub.port}\`
const { init, channelSession, startBridge, typePrompt } = await import('$ROOT/telegram/scripts/telegram-patch/chat-core.ts')
const io = { send: async (c: string, t: string, out?: any) => {
  console.log('send', c, t.split('\\n')[0], out?.buttons ? JSON.stringify(out.buttons).replace(/ask:[0-9a-f]{8}/g, 'ask:ID') : ''); return t },
  edit: async () => {}, allowed: () => true, typing: () => {}, isTyping: () => true }
init(io as any, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })
const sent = () => new Promise(f => setTimeout(f, 300))
const s = channelSession()!
typePrompt('one', { chat_id: '42' }); typePrompt('two', { chat_id: '42' }); await sent()
startBridge(s.pid, '$T/repo'); await sent()
console.log(calls.join('\\n'))
process.exit(0)
TS
out="$(cd "$T" && env -u TMUX_PANE -u DEVBOX_RESUME bash -c 'exec -a opencode bash -c "bun \"\$1\"; :" sh "$1"' sh "$T/oct.ts" 2>&1)"
eq "opencode server: the turn from the current session's events only" "$out" "$(cat <<'EOT'
send 42 🔐 <b>OpenCode asks: bash</b> [[{"label":"✅ Allow","data":"ask:ID:ok"},{"label":"❌ Deny","data":"ask:ID:other"}]]
send 42 🔔 <b>OpenCode</b> 
send 42 ❓ OpenCode asks [[{"label":"a","data":"ask:ID:o0"}],[{"label":"🖥 Answer in terminal","data":"ask:ID:term"}]]
send 42 ✅ Done in 0:00 · 1 tool · 3 files edited 
POST /session
POST /tui/select-session
POST /session/ses_1/prompt_async
POST /tui/select-session
POST /session/ses_1/prompt_async
EOT
)"
# Claude's AskUserQuestion through the hook bridge: a pick, then a multi-select with typed "Other" text,
# come back to the hook as updatedInput.answers.
cat > "$T/cq.ts" <<TS
import { readFileSync } from 'node:fs'
import { hostname } from 'node:os'
const { init, channelSession, startBridge, askButton, answerAskText } = await import('$ROOT/telegram/scripts/telegram-patch/chat-core.ts')
const ids: string[] = []
const io = { send: async (c: string, t: string, out?: any) => {
  const id = /ask:([0-9a-f]{8}):/.exec(out?.buttons ? JSON.stringify(out.buttons) : '')?.[1]
  if (id) ids.push(id)
  return t },
  edit: async (c: string, id: string, t: string) => { if (t.includes('Answered')) console.log('edit', t) },
  allowed: () => true, typing: () => {}, isTyping: () => true, sendFile: async () => {} }
init(io as any, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })
const sent = () => new Promise(f => setTimeout(f, 300))
const s = channelSession()!
startBridge(s.pid, '$T/repo')
const { port, secret } = JSON.parse(readFileSync(\`$T/bridge-\${hostname()}-\${s.pid}.json\`, 'utf8'))
const post = (path: string, body: object) => fetch(\`http://127.0.0.1:\${port}\${path}\`, { method: 'POST', headers: { 'x-bridge-secret': secret }, body: JSON.stringify(body) })
await post('/hook', { hook_event_name: 'UserPromptSubmit', prompt: '<channel source="plugin:telegram:telegram" chat_id="42">\nhi\n</channel>' })
const input = { questions: [
  { question: 'Pick?', options: [{ label: 'A' }, { label: 'B' }], multiSelect: false },
  { question: 'Many?', options: [{ label: 'x' }, { label: 'y' }], multiSelect: true },
] }
const res = post('/ask', { hook_event_name: 'PreToolUse', tool_name: 'AskUserQuestion', tool_input: input }).then(r => r.text())
await sent()
askButton(ids[0]!, 'o1'); askButton(ids[0]!, 'o1'); askButton(ids[0]!, 'other'); answerAskText('42', 'typed')
console.log(await res)
process.exit(0)
TS
out="$(cd "$T" && env -u TMUX_PANE bash -c 'exec -a claude bash -c "bun \"\$1\"; :" sh "$1" --channels plugin:telegram@claude-plugins-official' sh "$T/cq.ts" 2>&1)"
eq "claude: AskUserQuestion answered in the chat goes back to its hook" "$out" "$(cat <<'EOT'
edit <b>Pick?</b>
→ B

<b>Many?</b>
→ y, typed

✅ Answered
{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":{"questions":[{"question":"Pick?","options":[{"label":"A"},{"label":"B"}],"multiSelect":false},{"question":"Many?","options":[{"label":"x"},{"label":"y"}],"multiSelect":true}],"answers":{"Pick?":"B","Many?":"y, typed"}}}}
EOT
)"
# Claude's prompt suggestion, read off its input line after a turn from the chat, comes with ▶ Send and
# 📋 Copy; text typed at the terminal (not dim) is left alone. The input line is as Claude Code draws it.
if command -v tmux >/dev/null; then
  export TMUX_TMPDIR="$T/tmux"; mkdir -p "$TMUX_TMPDIR"
  cat > "$T/sg.ts" <<TS
import { readFileSync } from 'node:fs'
import { hostname } from 'node:os'
const { init, channelSession, startBridge, polishChoice } = await import('$ROOT/telegram/scripts/telegram-patch/chat-core.ts')
const io = { send: async (c: string, t: string, out?: any) => {
  if (t.startsWith('💡')) { console.log('send', c, t, JSON.stringify(out.buttons)); console.log('send gives', polishChoice(/po:send:(\w+)/.exec(JSON.stringify(out.buttons))![1]!, 'send')) }
  return t }, edit: async () => {}, allowed: () => true, typing: () => {}, isTyping: () => true, sendFile: async () => {} }
init(io as any, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })
const s = channelSession()!
startBridge(s.pid, '$T/repo')
const { port, secret } = JSON.parse(readFileSync(\`$T/bridge-\${hostname()}-\${s.pid}.json\`, 'utf8'))
const post = (body: object) => fetch(\`http://127.0.0.1:\${port}/hook\`, { method: 'POST', headers: { 'x-bridge-secret': secret }, body: JSON.stringify(body) })
// Two turns, the second one over before the first one's poll: one suggestion.
for (let i = 0; i < 2; i++) {
  await post({ hook_event_name: 'UserPromptSubmit', prompt: '<channel source="plugin:telegram:telegram" chat_id="42">\nhi\n</channel>' })
  await post({ hook_event_name: 'Stop' })
  await new Promise(f => setTimeout(f, 500))
}
await new Promise(f => setTimeout(f, 2600))
process.exit(0)
TS
  for input in $'\e[2mopen the PR for the doctor fix\e[0m' 'my own words'; do
    printf '%s' "$input" > "$T/sg-input"
    echo "printf '❯ earlier prompt\\n❯\\u00a0%s\\n' \"\$(cat '$T/sg-input')\"; sleep 30" > "$T/sg-pane.sh"
    tmux -L tgtest new-session -d -s sg -x 200 -y 20 "bash $T/sg-pane.sh"
    wait_for '[ -n "$(tmux -L tgtest capture-pane -p -t sg 2>/dev/null | grep earlier)" ]' || true
    out="$(cd "$T" && TMUX="$TMUX_TMPDIR/tmux-$(id -u)/tgtest,0,0" TMUX_PANE="$(tmux -L tgtest list-panes -t sg -F '#{pane_id}')" \
      bash -c 'exec -a claude bash -c "bun \"\$1\"; :" sh "$1" --channels plugin:telegram@claude-plugins-official' sh "$T/sg.ts" 2>&1)"
    tmux -L tgtest kill-session -t sg 2>/dev/null || true
    case "$input" in
      my*) eq "suggestion: typed text at the terminal isn't offered" "$(grep -c '💡' <<<"$out" || true)" 0 ;;
      *) has "suggestion: offered with ▶ Send and 📋 Copy" "$out" \
           'send 42 💡 open the PR for the doctor fix [[{"label":"▶ Send","data":"po:send:'
         has "suggestion: 📋 Copy holds it" "$out" '{"label":"📋 Copy","data":"","copy":"open the PR for the doctor fix"}]]'
         has "suggestion: ▶ Send gives it to Claude" "$out" "send gives open the PR for the doctor fix"
         eq "suggestion: two quick turns, sent once" "$(grep -c '💡' <<<"$out" || true)" 1 ;;
    esac
  done
fi
# /po: code, links and paths reach the model as placeholders and come back as written, list markers
# stay, an answer that lost a placeholder is refused, and the preview's buttons give the text to send.
cat > "$T/po.ts" <<TS
import { init, polish, polishPreview, polishChoice, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'
let seen: any, answer = ''
const server = Bun.serve({ port: 0, async fetch(req) { seen = await req.json(); return Response.json({ choices: [{ message: { content: answer }, finish_reason: 'stop' }] }) } })
process.env.TG_POLISH_URL = \`http://127.0.0.1:\${server.port}/v1/\`
init({ typing() {} } as unknown as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T', restartFile: '$T/restart' })
const src = '- pls fix \`foo()\` in src/a/b.ts, see https://x.io/a?b=1.\\n- ~/work/x thing'
answer = '<text>\\nPlease fix [[P0]] in [[P1]]; see [[P2]].\\n[[P3]] thing.\\n</text>'
console.log(JSON.stringify(await polish(src)))
console.log(JSON.stringify(seen.messages[1].content))
answer = 'Please fix it in [[P1]].\\nthing'
console.log(await polish(src).catch(e => 'refused: ' + e.message))
answer = 'Hello, world.'
let out: any
await polishPreview('1', 'helo world', async (t, o) => { out = o })
console.log(out.buttons.flat().map((b: any) => b.copy ?? b.data.split(':')[1]).join())
const id = out.buttons[0][0].data.split(':')[2]
console.log(polishChoice(id, 'orig'), polishChoice(id, 'send'))
server.stop()
TS
eq "/po: masked, checked, sent on a button" "$(bun "$T/po.ts" 2>&1)" \
'"- Please fix `foo()` in src/a/b.ts; see https://x.io/a?b=1.\n- ~/work/x thing"
"<text>\npls fix [[P0]] in [[P1]], see [[P2]].\n[[P3]] thing\n</text>"
refused: the rewrite damaged protected code, a link or a path
send,orig,drop,Hello, world.
helo world undefined'
# /po without TG_POLISH_URL: the engine of the Telegram container (polish/server.py) at its socket in the
# state folder, here with a fake llama: the tier's model loads on the first request, the timer that
# unloads it is set for an hour, and running it closes the model.
if python3 -c 'import tomllib' 2>/dev/null; then
  mkdir -p "$T/eng/models/gemma4-26b-a4b-imat" "$T/eng/models/gemma3-4b"
  touch "$T/eng/models/gemma4-26b-a4b-imat/gu-q4_0_dn-q4_0.gguf" "$T/eng/models/gemma3-4b/gemma-3-4b-it-Q4_K_M.gguf"
  cat > "$T/po-sock.ts" <<TS
import { init, polish, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'
delete process.env.TG_POLISH_URL
init({ typing() {} } as unknown as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T/eng', restartFile: '$T/restart' })
console.log(await polish('helo \`x\` world', w => console.log('warning: ' + w)).catch(e => 'refused: ' + e.message))
TS
  cat > "$T/engine.py" <<PY
import subprocess, sys, threading
from pathlib import Path
sys.path.insert(0, "$ROOT/telegram/scripts")
from polish.config import load_config
from polish.engine import LlamaEngine
from polish.models import ModelStore
from polish.selector import ModelSelector
from polish.server import serve

log, timers = [], []
class Llama:
    def __init__(self, **kw): log.append("load " + Path(kw["model_path"]).name + f" gpu layers {kw['n_gpu_layers']} on {kw.get('main_gpu')}")
    def create_chat_completion(self, **kw):
        log.append(kw["messages"][1]["content"].replace("\\n", " "))
        return {"choices": [{"message": {"content": "Hello, [[P0]] world."}, "finish_reason": "stop"}]}
    def close(self): log.append("closed")
class Timer:
    def __init__(self, seconds, fn): timers.append((seconds, fn))
    def start(self): pass
    def cancel(self): pass

cfg = load_config(Path("$T/eng/polish.toml"))
engine = LlamaEngine(cfg.engine, ModelStore(cfg), factory=Llama, timer_factory=Timer, gpu_free_mb=lambda gpu: 20000)
free = {0: 17000, 1: 20000, 2: 18000}
selector = ModelSelector(cfg.selection, engine.vram_mb, free_vram_mb=lambda: dict(free))
server = serve(engine, selector, Path("$T/eng/polish.sock"))
threading.Thread(target=server.serve_forever, daemon=True).start()
po = lambda: print(subprocess.run(["bun", "$T/po-sock.ts"], capture_output=True, text=True).stdout.strip())
po(); po()
print(*log, sep="\\n")
seconds, unload = timers[-1]
unload()
print(seconds, log[-1])
# The GPUs fill up: the CPU tier's model, and /po is told.
free.update({0: 3000, 1: 4000, 2: 3500}); selector.invalidate()
po()
print(log[-2])
PY
  eq "/po: the container's engine at its socket: the most free GPU, loaded once, unloaded after an hour; the CPU with a warning" "$(TG_POLISH_MODELS="$T/eng/models" python3 -B "$T/engine.py" 2>&1 | grep -v ' tg-polish [a-z]*: ')" \
'Hello, `x` world.
Hello, `x` world.
load gu-q4_0_dn-q4_0.gguf gpu layers -1 on 1
<text> helo [[P0]] world </text>
<text> helo [[P0]] world </text>
3600 closed
warning: gemma3:4b ran on the CPU: no GPU has room for a GPU model (the most free one: 4000 MiB)
Hello, `x` world.
load gemma-3-4b-it-Q4_K_M.gguf gpu layers 0 on None'
  # Voice at the same socket, here with a fake Whisper: the GPU's model where a card has room for it, the
  # CPU's with a warning where none has; and a /po tier leaves that room beside its model.
  mkdir -p "$T/eng/voice/whisper-distil-large-v3" "$T/eng/voice/whisper-small.en"
  touch "$T/eng/voice/whisper-distil-large-v3/model.bin" "$T/eng/voice/whisper-small.en/model.bin"
  cat > "$T/hear.ts" <<TS
import { init, transcribe, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'
init({ typing() {} } as unknown as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T/eng', restartFile: '$T/restart' })
console.log(await transcribe(new TextEncoder().encode('ogg bytes'), w => console.log('warning: ' + w)).catch(e => 'refused: ' + e.message))
TS
  cat > "$T/voice.py" <<PY
import subprocess, sys, threading
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0, "$ROOT/telegram/scripts")
from polish.config import load_config
from polish.engine import WhisperEngine
from polish.selector import ModelSelector
from polish.server import serve

log = []
class Whisper:
    def __init__(self, path, **kw): log.append(f"load {Path(path).name} {kw}")
    def transcribe(self, audio, **kw):
        log.append(f"{audio.read().decode()} {kw['language']}")
        return iter([SimpleNamespace(text=" Fix the test,"), SimpleNamespace(text=" please. ")]), None
class Timer:
    def __init__(self, seconds, fn): pass
    def start(self): pass
    def cancel(self): pass

cfg = load_config(Path("$T/eng/polish.toml"))
whisper = WhisperEngine(cfg.voice, factory=Whisper, timer_factory=Timer, gpu_free_mb=lambda gpu: 20000)
free = {0: 2000, 1: 20000}
selector = ModelSelector(cfg.selection, whisper.vram_mb, free_vram_mb=lambda: dict(free), reserved_mb=cfg.voice.min_free_vram_mb)
server = serve(None, selector, Path("$T/eng/polish.sock"), whisper)
threading.Thread(target=server.serve_forever, daemon=True).start()
hear = lambda: print(subprocess.run(["bun", "$T/hear.ts"], capture_output=True, text=True).stdout.strip())
hear(); hear()
free.update({0: 2000, 1: 2000})
hear()
print(*log, sep="\\n")
free.update({1: 15600 + cfg.voice.min_free_vram_mb - 1})
print(selector.select().model)
free.update({1: 15600 + cfg.voice.min_free_vram_mb})
selector.invalidate(); print(selector.select().model)
PY
  eq "voice: the container's engine at its socket: Whisper on the GPU with room, loaded once; on the CPU with a warning; /po leaves its room" "$(TG_VOICE_MODELS="$T/eng/voice" python3 -B "$T/voice.py" 2>&1 | grep -v ' tg-polish [a-z]*: ')" \
"Fix the test, please.
Fix the test, please.
warning: whisper-small.en ran on the CPU: no GPU has room for a GPU model (the most free one: 2000 MiB)
Fix the test, please.
load whisper-distil-large-v3 {'device': 'cuda', 'device_index': 1, 'compute_type': 'float16'}
ogg bytes en
ogg bytes en
load whisper-small.en {'device': 'cpu', 'compute_type': 'int8'}
ogg bytes en
gemma4:12b
gemma4:26b-a4b-imat"
  # The weights devbox downloads (weights.tsv) are the models the tiers name, on cards that hold them.
  eq "voice: the manifest's models are the config's, and fit their cards" "$(python3 -B - <<PY 2>&1
import sys
from pathlib import Path
sys.path.insert(0, "$ROOT/telegram/scripts")
from polish.config import load_config
cfg = load_config(Path("/nonexistent"))
rows = [l.split() for l in Path("$ROOT/telegram/scripts/polish/weights.tsv").read_text().splitlines() if l and not l.startswith("#")]
tiers = {t.model.replace(":", "-"): t.min_free_vram_mb + cfg.voice.min_free_vram_mb for t in cfg.selection.gpu_tiers}
need = {**tiers, cfg.voice.gpu_model: cfg.voice.min_free_vram_mb, cfg.voice.cpu_model: 0, cfg.selection.cpu.model.replace(":", "-"): 0}
for kind, name, card, repo, rev, file, sha, size in rows:
    if name not in need: print(name, "is in no tier")
    elif int(card) and int(card) < need[name]: print(name, "needs", need[name], "MiB, more than a card of", card)
    if len(rev) != 40 or len(sha) != 64 or not size.isdigit(): print(name, file, "isn't pinned")
print(sorted({(r[0], r[1]) for r in rows}))
PY
)" "[('polish', 'gemma3-4b'), ('polish', 'gemma4-12b'), ('polish', 'gemma4-26b-a4b'), ('voice', 'whisper-distil-large-v3'), ('voice', 'whisper-small.en')]"
else echo "  skip /po engine (python3 older than 3.11)"; fi
# A voice message with TG_VOICE: its text goes to Claude and back to the user with a Copy button; with
# TG_POLISH it is polished and waits for /po's buttons, as heard when the polish fails; silence sends
# nothing; and without the engine Claude gets the attachment.
cat > "$T/voice.ts" <<TS
import { init, voicePreview, polishChoice, type ChatIO } from '$ROOT/telegram/scripts/telegram-patch/chat-core.ts'
import { mkdirSync } from 'fs'
mkdirSync('$T/vs', { recursive: true })
let heard = 'fix the test pls', polished = 'Fix the test, please.', said: any[] = []
const engine = Bun.serve({ unix: '$T/vs/polish.sock', async fetch(req) {
  if (req.url.endsWith('/audio/transcriptions')) return Response.json({ text: heard && heard + ' ' + (await req.arrayBuffer()).byteLength, warning: null })
  return polished ? Response.json({ choices: [{ message: { content: polished }, finish_reason: 'stop' }] }) : new Response('no model', { status: 503 })
} })
init({ typing() {} } as unknown as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T/vs', restartFile: '$T/restart' })
delete process.env.TG_POLISH_URL
const audio = async () => new Uint8Array(3)
const reply = async (t: string, o: any) => { said.push(t.replace(/<[^>]+>/g, '') + ' [' + (o?.buttons ?? []).flat().map((b: any) => b.copy ?? b.data.split(':')[1]).join() + ']') }
const show = (r: unknown) => { console.log(JSON.stringify(r), said.join(' | ').replace(/\n/g, ' ')); said = [] }
show(await voicePreview('1', 3, audio, '', reply))
show(await voicePreview('1', 3, audio, 'About CI:', reply))
process.env.TG_VOICE_POLISH = 'on'
show(await voicePreview('1', 3, audio, '', reply))
polished = ''
show(await voicePreview('1', 3, audio, '', reply))
heard = ''
show(await voicePreview('1', 3, audio, '', reply))
show(await voicePreview('1', 21 * 1024 * 1024, audio, '', reply))
engine.stop(true)
init({ typing() {} } as unknown as ChatIO, { name: 'telegram', label: 'Telegram', stateDir: '$T/none', restartFile: '$T/restart' })
show(await voicePreview('1', 3, audio, '', reply))
TS
eq "voice: text to Claude with Copy; polished behind /po's buttons; silence; no engine" "$(bun "$T/voice.ts" 2>&1)" \
'"fix the test pls 3" 🎙 Heard, sent to Claude: fix the test pls 3 [fix the test pls 3]
"About CI:\n\nfix the test pls 3" 🎙 Heard, sent to Claude: About CI:  fix the test pls 3 [About CI:  fix the test pls 3]
"" 🎙 Heard, polished: Fix the test, please. [send,orig,drop,Fix the test, please.]
"" ⚠️ /po: the model answered 503: no model 🎙 Heard: fix the test pls 3 [send,drop,fix the test pls 3]
"" 🎙 voice: no speech heard, so nothing is sent to Claude. []
undefined 🎙 voice, not transcribed: the file is over 20 MB, more than a bot may download. Claude gets it as an attachment. []
undefined 🎙 voice, not transcribed: the Telegram container'"'"'s engine isn'"'"'t running (devbox doctor tells why). Claude gets it as an attachment. []'
# devbox mounts the bot's .env and access.json read-only (PROTECT_HOST): the token still loads when
# chmod fails, and the allowlist is read but never written, with pairing downgraded to allowlist.
OURS="$ROOT/telegram/scripts/telegram-patch/ours.ts"
echo 'TELEGRAM_BOT_TOKEN=from-file' > "$T/ro.env"
{ echo "import { readFileSync } from 'fs'"
  echo "const chmodSync = () => { throw Object.assign(new Error('ro'), { code: 'EROFS' }) }"
  echo "const ENV_FILE = process.argv[2]"
  sed -n '/^\/\/ Token is a credential/,/^const TOKEN/p' "$OURS"
  echo "console.log('token', TOKEN)"
} > "$T/env.ts"
eq "read-only .env: token loads" "$(env -u TELEGRAM_BOT_TOKEN bun "$T/env.ts" "$T/ro.env" 2>&1)" "token from-file"
mkdir -p "$T/roacc"
echo '{"dmPolicy":"pairing","allowFrom":["555"],"pending":{"abc123":{"senderId":"7","chatId":"7","createdAt":1,"expiresAt":2}}}' > "$T/roacc/access.json"
{ echo "import { readFileSync, writeFileSync, mkdirSync, renameSync } from 'fs'"
  echo "const STATE_DIR = process.argv[2], ACCESS_FILE = STATE_DIR + '/access.json', STATIC = false, BOOT_ACCESS = null, ACCESS_RO = true"
  sed -n '/^type PendingEntry/,/^function assertSendable/p' "$OURS" | sed '$d'
  sed -n '/^function readAccessFile/,/^const BOOT_ACCESS/p' "$OURS" | sed '$d'
  sed -n '/^function loadAccess/,/^function pruneExpired/p' "$OURS" | sed '$d'
  echo "const a = loadAccess(); console.log(a.dmPolicy, a.allowFrom.join(), Object.keys(a.pending).length); saveAccess(a)"
} > "$T/acc.ts"
before="$(cat "$T/roacc/access.json")"
eq "read-only access.json: pairing off, allowlist kept" "$(bun "$T/acc.ts" "$T/roacc" 2>&1)" "allowlist 555 0"
eq "read-only access.json: not written" "$(cat "$T/roacc/access.json"; ls "$T/roacc")" "$before"$'\n'"access.json"
{ sed '$d' "$T/acc.ts"
  echo "const args: Record<string, unknown> = { chat_id: 555 }"
  sed -n "/typeof args.chat_id === 'number'/p" "$OURS"
  echo "assertAllowedChat(args.chat_id as string); console.log('allowed', typeof args.chat_id)"
} > "$T/numeric.ts"
eq "numeric chat_id (OpenCode's models): passes the allowlist" "$(bun "$T/numeric.ts" "$T/roacc" 2>&1)" "allowed string"
# ⏹ (can_stop), when on, only in a plain chat: with topics Telegram shows it in every one of them.
{ echo "const threads = new Map<string, number>([['77', 5]])"
  echo "const call = async (m: string, p: Record<string, unknown>) => console.log(p.chat_id, 'can_stop' in p)"
  echo "const io = {"; sed -n '/^  draft: async (chat_id, draft_id, text, stoppable) => {/,/^  },/p' "$OURS"; echo "}"
  echo "await io.draft('55', 1, 's', true); await io.draft('77', 1, 's', true); await io.draft('55', 1, 's', false)"
} > "$T/stop.ts"
eq "draft: ⏹ in a plain chat only, not in one with topics" "$(bun "$T/stop.ts" 2>&1)" $'55 true\n77 false\n55 false'
# /projects: devbox-projects closing the connection without a reply is an error, not a wait forever.
{ echo "import { createServer, connect } from 'net'"
  echo "const PROJECTS_SOCK = process.argv[2]"
  echo "const srv = createServer(s => s.end()); await new Promise(r => srv.listen(PROJECTS_SOCK, r))"
  sed -n '/^function projectsCall/,/^const escapeHtml/p' "$ROOT/telegram/scripts/tg-daemon.ts" | sed '$d'
  echo "const t = setTimeout(() => { console.log('hangs'); process.exit(0) }, 3000)"
  echo "await projectsCall('list', {}).catch(e => console.log(e.message)); clearTimeout(t); srv.close()"
} > "$T/projects.ts"
eq "devbox-projects closes without a reply: an error" "$(bun "$T/projects.ts" "$T/projects.sock" 2>&1)" \
  "devbox-projects closed the connection without a reply: devbox tg up restarts it"
# A second getUpdates poller (409s, each side now and then): at 4 within 5 minutes a daemon up less than
# 10 minutes stops reading; one up longer warns once and says when they stopped; a restart's leftover
# poll and 409s spread out don't count.
{ sed -n '/^class Conflicts/,/^const MACHINE/p' "$ROOT/telegram/scripts/tg-daemon.ts" | sed '$d'
  cat <<'TS'
const s = 1000, out: string[] = []
const run = (name: string, steps: [string, number][]) => {
  const c = new Conflicts(0)
  out.push(`${name}: ${steps.map(([k, t]) => (k === '409' ? c.conflict(t * s) : c.ok(t * s)) ?? '-').join(' ')}`)
}
run('newcomer', [['ok', 0], ['409', 30], ['ok', 31], ['409', 75], ['409', 120], ['409', 165]])
run('restart', [['409', 0], ['409', 15], ['ok', 30]])
run('first', [['ok', 3600], ['409', 3630], ['409', 3675], ['409', 3720], ['409', 3765], ['409', 3810], ['ok', 3900], ['ok', 4110]])
run('spread out', [['409', 3600], ['409', 3800], ['409', 4000], ['409', 4200]])
console.log(out.join('\n'))
TS
} > "$T/conflicts.ts"
eq "409s: the newer daemon stops reading, the first warns once and says when it cleared" "$(bun "$T/conflicts.ts" 2>&1)" "$(cat <<'EOT'
newcomer: - - - - - stop
restart: - - -
first: - - - - warn - - clear
spread out: - - - -
EOT
)"
# Topics off: no refusal. Each session start posts a note to the plain chat, which goes to the
# session started last; when it ends, the chat goes back to the previous one. Fake Bot API.
F="$T/fake"; mkdir -p "$F"; export TELEGRAM_STATE_DIR="$T/plain"; mkdir -p "$TELEGRAM_STATE_DIR"
echo '{"allowFrom":["555"]}' > "$TELEGRAM_STATE_DIR/access.json"
cat > "$F/api.ts" <<'TS'
import { appendFileSync, existsSync, readFileSync, rmSync } from 'fs'
const dir = process.argv[2]
const server = Bun.serve({ port: 0, async fetch(req) {
  const method = new URL(req.url).pathname.split('/').pop()
  const body = await req.json().catch(() => ({}))
  appendFileSync(`${dir}/calls.log`, JSON.stringify({ method, ...body }) + '\n')
  if (method === 'getMe') return Response.json({ ok: true, result: { username: 'test_bot', has_topics_enabled: existsSync(`${dir}/topics`) } })
  if (method === 'createForumTopic') return Response.json({ ok: true, result: { message_thread_id: 77 } })
  if (method === 'getUpdates') {
    await Bun.sleep(200)
    if (!existsSync(`${dir}/queue.json`)) return Response.json({ ok: true, result: [] })
    const u = JSON.parse(readFileSync(`${dir}/queue.json`, 'utf8')); rmSync(`${dir}/queue.json`)
    return Response.json({ ok: true, result: [u] })
  }
  return Response.json({ ok: true, result: { message_id: 1 } })
} })
console.log(server.port)
TS
cat > "$F/session.ts" <<'TS'
import { connect } from 'net'
import { appendFileSync } from 'fs'
const [sock, cwd, out] = process.argv.slice(2)
const s = connect(sock, () => s.write(JSON.stringify({ type: 'hello', pid: process.pid, cwd, notice: `🟢 Session started in ${cwd}`, silent: true, commands: [{ command: 'help', description: 'h' }] }) + '\n'))
s.setEncoding('utf8'); s.on('data', d => appendFileSync(out, d))
TS
bun "$F/api.ts" "$F" > "$F/port" & api=$!
wait_for '[ -s "$F/port" ]' || fail "fake API starts"
TG_API_BASE="http://127.0.0.1:$(cat "$F/port")"; export TG_API_BASE
sock="$TELEGRAM_STATE_DIR/daemon.sock"
bun "$DAEMON" 2>"$T/plain.log" & pd=$!
wait_for '[ -S "$sock" ]' || fail "daemon listens (topics off): $(cat "$T/plain.log")"
bun "$F/session.ts" "$sock" /work/alpha "$F/alpha.out" & sa=$!
wait_for 'grep -q "\"threads\":{}" "$F/alpha.out" 2>/dev/null' && ok "topics off: session accepted, no topic" || fail "topics off: session accepted: $(cat "$T/plain.log")"
bun "$F/session.ts" "$sock" /work/beta "$F/beta.out" & sb=$!
wait_for 'grep -q "\"threads\":{}" "$F/beta.out" 2>/dev/null' || fail "second session accepted"
notes="$(grep '"sendMessage"' "$F/calls.log")"
has "topics off: start note with icons" "$notes" "⚠️ Topics are off for @test_bot"
has "topics off: says who gets the chat" "$notes" "💬 This chat goes to the session started last: beta."
has "topics off: how to turn them on" "$notes" "🧵 A topic per project: @BotFather"
eq "topics off: no thread in notes" "$(grep -c message_thread_id <<<"$notes" || true)" 0
echo '{"update_id":1,"message":{"message_id":7,"chat":{"id":555,"type":"private"},"text":"hi"}}' > "$F/queue.json"
wait_for 'grep -q "\"type\":\"update\"" "$F/beta.out" 2>/dev/null' && ok "topics off: plain chat to the latest session" || fail "plain chat to the latest session"
eq "topics off: not to the older one" "$(grep -c '"type":"update"' "$F/alpha.out" || true)" 0
kill "$sb"; wait "$sb" 2>/dev/null || true
wait_for 'grep -q "beta ended; this chat now goes to alpha" "$F/calls.log"' && ok "topics off: handover note" || fail "topics off: handover note"
echo '{"update_id":2,"message":{"message_id":8,"chat":{"id":555,"type":"private"},"text":"again"}}' > "$F/queue.json"
wait_for 'grep -q "\"type\":\"update\"" "$F/alpha.out" 2>/dev/null' && ok "topics off: then to the previous one" || fail "then to the previous one"
kill "$sa" "$pd" 2>/dev/null; wait "$sa" "$pd" 2>/dev/null || true
# Topics on: the command menu is set once, the admin's with /projects; ⏹ under a status draft goes to
# the topic's session; /start NAME (a deep link) and the session list give the topic's link.
export TELEGRAM_STATE_DIR="$T/topics"; mkdir -p "$TELEGRAM_STATE_DIR"; touch "$F/topics"; : > "$F/calls.log"
echo '{"allowFrom":["555"]}' > "$TELEGRAM_STATE_DIR/access.json"
sock="$TELEGRAM_STATE_DIR/daemon.sock"
bun "$DAEMON" 2>"$T/topics.log" & td=$!
wait_for '[ -S "$sock" ]' || fail "daemon listens (topics on): $(cat "$T/topics.log")"
bun "$F/session.ts" "$sock" /work/gamma "$F/gamma.out" & sg=$!
wait_for 'grep -q "\"threads\":{\"555\":77}" "$F/gamma.out" 2>/dev/null' && ok "topics on: session gets its topic" || fail "topics on: session gets its topic: $(cat "$T/topics.log")"
bun "$F/session.ts" "$sock" /work/gamma "$F/gamma2.out" & sg2=$!
wait_for 'grep -q threads "$F/gamma2.out" 2>/dev/null' || fail "second session accepted (topics on)"
cmds="$(grep '"setMyCommands"' "$F/calls.log")"
eq "commands: set once for all chats and once for the admin" "$(wc -l <<<"$cmds" | tr -d ' ')" 2
has "commands: everyone's menu" "$cmds" '"commands":[{"command":"help","description":"h"}],"scope":{"type":"all_private_chats"}'
has "commands: the admin's adds /projects" "$cmds" '"scope":{"type":"chat","chat_id":"555"}'
has "commands: admin's /devbox" "$cmds" '"command":"devbox"'
echo '{"update_id":1,"stopped_message_generation":{"chat":{"id":555,"type":"private"},"message_thread_id":77,"draft_id":9}}' > "$F/queue.json"
wait_for 'cat "$F"/gamma*.out | grep -q stopped_message_generation' && ok "⏹: routed to the topic's session" || fail "⏹: routed to the topic's session"
has "⏹: requested in getUpdates" "$(grep '"getUpdates"' "$F/calls.log" | head -1)" '"stopped_message_generation"'
echo '{"update_id":2,"message":{"message_id":9,"chat":{"id":555,"type":"private"},"from":{"id":555},"text":"/start gamma"}}' > "$F/queue.json"
wait_for 'grep -q "gamma: https://t.me/test_bot/77" "$F/calls.log"' && ok "/start NAME: the topic's link" || fail "/start NAME: $(tail -3 "$F/calls.log")"
echo '{"update_id":3,"message":{"message_id":10,"chat":{"id":555,"type":"private"},"from":{"id":555},"text":"/start nope"}}' > "$F/queue.json"
wait_for 'grep -q "nope has no topic here yet" "$F/calls.log"' && ok "/start NAME without a topic says so" || fail "/start without a topic: $(tail -3 "$F/calls.log")"
echo '{"update_id":4,"message":{"message_id":11,"chat":{"id":555,"type":"private"},"from":{"id":555},"text":"hi"}}' > "$F/queue.json"
wait_for 'grep -q "Running sessions" "$F/calls.log"' || fail "session list"
has "session list: topic links" "$(grep 'Running sessions' "$F/calls.log")" '\n  https://t.me/test_bot/77'
kill "$sg" "$sg2" "$td" "$api" 2>/dev/null; wait "$sg" "$sg2" "$td" "$api" 2>/dev/null || true

# Rich messages: blocks back to text, Markdown split on paragraphs in UTF-8 bytes, the 📋 Copy text,
# and what a reply or a quote refers to.
cat > "$T/rich.ts" <<TS
import { richToText, splitMarkdown, markdownCopy, earlier, messageText } from '$ROOT/telegram/scripts/telegram-patch/rich.ts'
const rich = { blocks: [
  { type: 'heading', size: 1, text: 'Title' },
  { type: 'paragraph', text: ['Hi ', { type: 'bold', text: 'there' }, { type: 'custom_emoji', custom_emoji_id: '1', alternative_text: '🙂' }] },
  { type: 'list', items: [{ label: '1.', blocks: [{ type: 'paragraph', text: 'one' }] }, { label: '•', has_checkbox: true, is_checked: true, blocks: [{ type: 'paragraph', text: 'done' }] }] },
  { type: 'table', cells: [[{ text: 'a', is_header: true }, { text: 'b', is_header: true }], [{ text: '1' }, { text: { type: 'url', text: 'x', url: 'https://x' } }]] },
  { type: 'details', summary: 'Sources', blocks: [{ type: 'pre', text: 'ls', language: 'sh' }] },
  { type: 'photo', photo: [{ file_id: 'SECRET' }] },
] }
console.log(JSON.stringify(richToText(rich)))
console.log(messageText({ rich_message: rich }) === richToText(rich), messageText({ text: 't' }), messageText({ caption: 'c' }))
const para = 'Ж'.repeat(5000)
const md = [para, para, '\`\`\`', 'x\n\n'.repeat(12000) + 'end', '\`\`\`', para].join('\n\n')
const parts = splitMarkdown(md, 32000)
console.log(parts.every(p => Buffer.byteLength(p) <= 32000), parts.every(p => (p.match(/\`\`\`/g) ?? []).length % 2 === 0), parts[0] === para + '\n\n' + para, parts.join('').replace(/\s|\`/g, '') === md.replace(/\s|\`/g, ''))
console.log(JSON.stringify(splitMarkdown('aaaaaaaaaa\n\n<details><summary>s</summary>\n\nb\n\n</details>', 50)))
console.log(splitMarkdown('short').length, markdownCopy('Run:\n\n\`\`\`sh\ndevbox up\n\`\`\`\n'), markdownCopy('\`\`\`\na\n\`\`\`\n\`\`\`\nb\n\`\`\`'), markdownCopy('\`\`\`\n' + 'y'.repeat(300) + '\n\`\`\`'))
const bot = { from: { username: 'test_bot', is_bot: true } }
console.log(JSON.stringify(earlier({ reply_to_message: { message_id: 5, ...bot, rich_message: { blocks: [{ type: 'paragraph', text: 'answer' }] } } }, 'test_bot')))
console.log(JSON.stringify(earlier({ reply_to_message: { message_id: 6, from: { username: 'ann' }, text: 'long text' }, quote: { text: '', rich_texts: ['lo', { type: 'italic', text: 'ng' }], position: 0 } }, 'test_bot')))
console.log(JSON.stringify(earlier({ reply_to_message: { message_id: 1, forum_topic_created: { name: 'p' } } }, 'test_bot')), earlier({ reply_to_message: { message_id: 2, text: 'q'.repeat(2000) } }, 'b')!.text.length)
TS
eq "rich messages: text, split, copy, earlier" "$(bun "$T/rich.ts" 2>&1)" "$(cat <<'EOT'
"Title\n\nHi there🙂\n\n1. one\n• [x] done\n\na | b\n1 | x\n\nSources\nls\n\n[photo]"
true t c
true true true true
["aaaaaaaaaa","<details><summary>s</summary>\n\nb\n\n</details>"]
1 devbox up undefined undefined
{"id":5,"author":"you","text":"answer"}
{"id":6,"author":"ann","text":"long"}
undefined 1501
EOT
)"
done_
