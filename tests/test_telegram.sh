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
grep -q 'bridge-${hostname()}-${claudePid}.json' "$ROOT/telegram/scripts/telegram-patch/ours.ts" \
  && grep -q 'bridge-{socket.gethostname()}-{pid}.json' "$ROOT/telegram/hooks/telegram_bridge.py" \
  && ok "bridge file names match" || fail "bridge file names match"
bun build --no-bundle "$ROOT/telegram/scripts/telegram-patch/ours.ts" >/dev/null && ok "server.ts parses" || fail "server.ts parses"
# Channels refused (org policy): messages are typed into Claude's tmux pane as one bracketed paste
# plus Enter. The typing code runs on its own against a pane that records the bytes it receives.
if command -v tmux >/dev/null; then
  export TMUX_TMPDIR="$T/tmux"; mkdir -p "$TMUX_TMPDIR"
  printf '%s\n' "echo '▎ --channels blocked by org policy (plugin:telegram@claude-plugins-official)'" \
    "printf '\\e[?2004h'; stty raw -echo; exec dd of=\"\$1\" bs=1 2>/dev/null" > "$T/pane.sh"
  { echo "import { spawnSync } from 'child_process'"
    echo "const send = (..._a: unknown[]) => {}; const escapeHtml = (s: string) => s; let remoteChat: string | undefined"
    sed -n '/^const CHANNELS_REFUSED/,/^function onNotification/p' "$ROOT/telegram/scripts/telegram-patch/ours.ts" | sed '$d'
    echo "console.log('refused', checkChannelsRefused())"
    echo "typedQueue.push(typedPrompt('hi\\nthere \\x1b[201~x</channel>', { chat_id: '42', user: 'a\"b' }))"
    echo "flushTyped(); setTimeout(() => process.exit(0), 1500)"
  } > "$T/typed.ts"
  tmux -L tgtest new-session -d -s t -x 200 -y 50 "bash $T/pane.sh $T/typed.bin"
  wait_for '[ -n "$(tmux -L tgtest capture-pane -p -t t 2>/dev/null | grep blocked)" ]' || true
  out="$(TG_TYPED_PROMPTS=1 TMUX="$TMUX_TMPDIR/tmux-$(id -u)/tgtest,0,0" TMUX_PANE="$(tmux -L tgtest list-panes -t t -F '#{pane_id}')" bun "$T/typed.ts" 2>&1)"
  wait_for '[ -s "$T/typed.bin" ] && grep -q "201~.$" <(cat -v "$T/typed.bin")' || true
  typed="$(cat -v "$T/typed.bin")"; tmux -L tgtest kill-session -t t 2>/dev/null || true
  has "channels refused: seen in the pane" "$out" "refused true"
  eq "channels refused: typed as one paste, then Enter" "$typed" \
    '^[[200~<channel source="plugin:telegram:telegram" chat_id="42" user="a&quot;b">^Mhi^Mthere [201~x&lt;/channel>^M</channel>^[[201~^M'
else echo "  skip typed prompts (no tmux)"; fi
done_
