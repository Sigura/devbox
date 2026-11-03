#!/usr/bin/env bash
# telegram/tg-setup.sh end to end with scripted answers, a fake Telegram API (curl stub) and a
# fake claude CLI: plugin install, token retry, topics wait, pairing, allowlist, hooks merge, re-run.
. "$(dirname "$0")/lib.sh"
echo "test_tg_setup"
command -v jq >/dev/null || { echo "  skip (no jq; CI runs it)"; exit 0; }

mkdir -p "$T/bin" "$HOME/.claude"
export STUB_DIR="$T/stub"; mkdir -p "$STUB_DIR"
cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
echo "claude $*" >> "$STUB_DIR/claude.log"
case "$*" in
  "plugin list") [ -f "$STUB_DIR/installed" ] && echo "telegram@claude-plugins-official" ;;
  "plugin marketplace list") echo "anthropic-plugin-directory" ;;
  "plugin install"*) touch "$STUB_DIR/installed" ;;
esac
exit 0
EOF
# Fake Bot API: token "1:good" works; topics turn on at the 2nd getMe; one DM from user 555 arrives.
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
url="${*: -1}"; method="${url##*/}"; token="${url%/*}"; token="${token##*/bot}"
body=""; while [ $# -gt 0 ]; do [ "$1" = -d ] && body="$2"; shift; done
echo "$method $body" >> "$STUB_DIR/api.log"
[ "$token" = 1:good ] || { echo '{"ok":false,"error_code":401,"description":"Unauthorized"}'; exit 0; }
case "$method" in
  getMe)
    n=$(( $(cat "$STUB_DIR/getme" 2>/dev/null || echo 0) + 1 )); echo $n > "$STUB_DIR/getme"
    t=$([ $n -ge 2 ] && echo true || echo false)
    echo "{\"ok\":true,\"result\":{\"username\":\"test_bot\",\"has_topics_enabled\":$t}}" ;;
  getUpdates)
    if [[ $body == *'"offset":-1'* ]]; then echo '{"ok":true,"result":[{"update_id":10}]}'
    elif [[ $body == *'"timeout":25'* ]] && [ -n "${STUB_SLOW:-}" ]; then sleep 20; echo '{"ok":true,"result":[]}'
    elif [[ $body == *'"timeout":25'* ]] && [ ! -f "$STUB_DIR/sent" ]; then touch "$STUB_DIR/sent"
      echo '{"ok":true,"result":[{"update_id":11,"message":{"chat":{"id":555,"type":"private"},"from":{"id":555,"first_name":"Ada","username":"ada"}}}]}'
    else echo '{"ok":true,"result":[]}'; fi ;;
  sendMessage) echo '{"ok":true}' ;;
esac
EOF
chmod +x "$T/bin/"*; export PATH="$T/bin:$PATH"
printf '{\n  "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "mine.sh"}]}]},\n  "permissions": {"allow": ["Bash(ls)"]}\n}\n' > "$HOME/.claude/settings.json"
export TG_SETTINGS_SNIPPET="$ROOT/telegram/settings.telegram.json" TG_PAIR_TIMEOUT=20
eq "not the real Claude home" "${CLAUDE_CONFIG_DIR:-}${TELEGRAM_STATE_DIR:-}" ""
STATE="$HOME/.claude/channels/telegram"

# token: not a token, bad, then good · topics: Enter · pair Ada: y · done pairing: Enter (Y) · allowlist: Enter (Y) · hooks: Enter (Y)
out="$(printf 'nope\n1:bad\n1:good\n\ny\n\n\n\n' | bash "$ROOT/telegram/tg-setup.sh" 2>&1)" || fail "setup exit: $out"
has "plugin installed" "$(cat "$STUB_DIR/claude.log")" "plugin install telegram@claude-plugins-official"
has "marketplace added" "$(cat "$STUB_DIR/claude.log")" "marketplace add anthropics/claude-plugins-official"
has "non-token refused locally" "$out" "That isn't a bot token"
has "bad token retried" "$out" "Telegram rejected that token (Unauthorized)"
eq "token saved" "$(cat "$STATE/.env")" "TELEGRAM_BOT_TOKEN=1:good"
eq ".env private" "$(stat -c %a "$STATE/.env")" 600
has "topics waited for" "$out" "Topics are off"
eq "Ada paired" "$(jq -c .allowFrom "$STATE/access.json")" '["555"]'
eq "allowlist policy" "$(jq -r .dmPolicy "$STATE/access.json")" allowlist
has "backlog skipped" "$(cat "$STUB_DIR/api.log")" '"offset":11'
has "confirmation sent" "$(grep sendMessage "$STUB_DIR/api.log")" '"chat_id":"555"'
eq "own hook kept" "$(jq -r '.hooks.Stop[0].hooks[0].command' "$HOME/.claude/settings.json")" mine.sh
eq "bridge hook added" "$(jq '[.hooks.Stop[].hooks[].command] | map(select(test("telegram_bridge"))) | length' "$HOME/.claude/settings.json")" 1
has "ask hook added" "$(jq -c .hooks.PreToolUse "$HOME/.claude/settings.json")" "telegram_bridge.py ask"
eq "permissions merged" "$(jq -r '.permissions.allow | length' "$HOME/.claude/settings.json")" 4
[ -f "$HOME/.claude/settings.json.bak" ] && ok "settings backup" || fail "settings backup"

# Re-run: keep bot (Y), keep the paired accounts (Y) → nothing duplicated, no new install.
before="$(cat "$HOME/.claude/settings.json")"
out="$(printf '\n\n' | bash "$ROOT/telegram/tg-setup.sh" 2>&1)" || fail "re-run exit: $out"
eq "re-run: one install only" "$(grep -c 'plugin install' "$STUB_DIR/claude.log")" 1
eq "re-run: settings unchanged" "$(cat "$HOME/.claude/settings.json")" "$before"
has "re-run: hooks already there" "$out" "already there"
eq "re-run: no waiting" "$(grep -c "waiting up to" <<<"$out" || true)" 0
# Pair another (n to keeping them), but the account that writes is paired already: says so and stops waiting.
rm -f "$STUB_DIR/sent"
out="$(printf '\nn\n' | bash "$ROOT/telegram/tg-setup.sh" 2>&1)" || fail "re-pair exit: $out"
has "paired account: stops waiting" "$out" "Ada (@ada) is paired already; stopped waiting"
has "waiting: Ctrl-C explained" "$out" "Ctrl-C stops waiting; setup goes on"
eq "paired account: not added twice" "$(jq -c .allowFrom "$STATE/access.json")" '["555"]'
has "paired account: setup finished" "$out" "already there"
# Ctrl-C while waiting ends only the wait: setup finishes (hooks step, exit 0).
out="$(printf '\nn\n' | STUB_SLOW=1 timeout --preserve-status -s INT 3 bash "$ROOT/telegram/tg-setup.sh" 2>&1)" && ok "Ctrl-C: setup exits 0" || fail "Ctrl-C: setup exits 0: $out"
has "Ctrl-C: says so" "$out" "stopped waiting"
has "Ctrl-C: hooks step still runs" "$out" "already there"
eq "Ctrl-C: no timeout message" "$(grep -c 'timed out' <<<"$out" || true)" 0
# A second bot (TG_BOT=work): token pasted with quotes · copy the pairing: Enter (Y) · Start pressed:
# Enter · keep the paired accounts: Enter (Y) · allowlist: Enter (Y). Hooks are there already.
WORK="$HOME/.claude/channels/telegram-work"; : > "$STUB_DIR/api.log"
out="$(printf '"1:good"\n\n\n\n\n' | TELEGRAM_STATE_DIR="$WORK" bash "$ROOT/telegram/tg-setup.sh" 2>&1)" || fail "second bot exit: $out"
eq "second bot: quotes stripped" "$(cat "$WORK/.env")" "TELEGRAM_BOT_TOKEN=1:good"
eq "second bot: Ada copied" "$(jq -c .allowFrom "$WORK/access.json")" '["555"]'
has "second bot: told to press Start" "$out" "press Start"
has "second bot: test message" "$out" "paired 555: it got a test message"
eq "second bot: no polling for pairing" "$(grep -c '"timeout":25' "$STUB_DIR/api.log" || true)" 0
eq "first bot untouched" "$(jq -c .allowFrom "$STATE/access.json")" '["555"]'
done_
