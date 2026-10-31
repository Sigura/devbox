#!/usr/bin/env bash
# First-run Telegram setup, run by `devbox tg setup` in a one-off container (or on a host with
# claude, curl and jq): installs the official plugin, applies the topic-mode patch, asks for the
# bot token, checks topics, pairs your Telegram account and merges the hooks into settings.json.
# Every step is skipped when already done, so it is safe to re-run.
set -euo pipefail

CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
STATE="${TELEGRAM_STATE_DIR:-$CONFIG_DIR/channels/telegram}"
PLUGIN=telegram@claude-plugins-official
SNIPPET="${TG_SETTINGS_SNIPPET:-/usr/local/share/devbox/settings.telegram.json}"
API=https://api.telegram.org

say()  { if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then printf '\n\033[1m%s\033[0m\n' "$*"; else printf '\n%s\n' "$*"; fi; }
info() { printf '  %s\n' "$*"; }
yes_no() {  # yes_no "question" Y|N
  local a; read -r -p "  $1 [$([ "$2" = Y ] && echo Y/n || echo y/N)] " a || a=""
  case "${a:-$2}" in [Yy]*) return 0 ;; *) return 1 ;; esac
}
tg() {  # tg METHOD [json]
  local body="${2:-}"; [ -n "$body" ] || body='{}'
  curl -sS -m 40 -H 'content-type: application/json' -d "$body" "$API/bot$TOKEN/$1"
}

say "1/6  Telegram plugin"
if claude plugin list 2>/dev/null | grep -q "$PLUGIN"; then
  info "installed"
else
  claude plugin marketplace list 2>/dev/null | grep -q claude-plugins-official \
    || claude plugin marketplace add anthropics/claude-plugins-official
  claude plugin install "$PLUGIN"
fi

say "2/6  Topic-mode patch"
if [ -f "$CONFIG_DIR/scripts/tg-patch.sh" ]; then
  bash "$CONFIG_DIR/scripts/tg-patch.sh" check 2>/dev/null && info "applied" \
    || { bash "$CONFIG_DIR/scripts/tg-patch.sh" apply && info "applied"; }
else
  info "skipped: $CONFIG_DIR/scripts/tg-patch.sh missing (devbox tg setup copies it)"
fi

say "3/6  Bot token"
mkdir -p "$STATE"; chmod 700 "$STATE"
TOKEN="$(sed -n 's/^TELEGRAM_BOT_TOKEN=//p' "$STATE/.env" 2>/dev/null || true)"
me=""; [ -z "$TOKEN" ] || me="$(tg getMe || true)"
if [ -n "$TOKEN" ] && [ "$(jq -r .ok <<<"$me" 2>/dev/null)" = true ] \
   && yes_no "Keep bot @$(jq -r .result.username <<<"$me")?" Y; then :
else
  info "Create a bot in Telegram (phone or desktop):"
  info "  1. Open https://t.me/BotFather and send /newbot."
  info "  2. Send a display name (anything, e.g. \"Claude $(hostname)\"), then a username ending in"
  info "     'bot' (e.g. claude_$(id -un)_bot); BotFather says when a username is taken."
  info "  3. Copy the token from its reply: digits, a colon, then ~35 characters (123456789:AAE…)."
  info "  Lost a token? BotFather: /mybots → your bot → API Token. Leaked? Same place → Revoke."
  info "  One bot per machine: a colleague's workstation needs its own bot."
  while :; do
    read -r -s -p "  Bot token (hidden, paste and press Enter): " TOKEN; echo
    TOKEN="$(tr -d " \t\r\"'" <<<"$TOKEN")"; TOKEN="${TOKEN#TELEGRAM_BOT_TOKEN=}"   # pasted with quotes or as KEY=value
    if ! [[ $TOKEN =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
      info "That isn't a bot token (expected 123456789:AAE…; nothing pasted?); try again."; continue
    fi
    me="$(tg getMe || true)"
    [ "$(jq -r .ok <<<"$me" 2>/dev/null)" = true ] && break
    info "Telegram rejected that token ($(jq -r '.description // "no answer: network?"' <<<"$me" 2>/dev/null)); copy it again from BotFather."
  done
  (umask 077; printf 'TELEGRAM_BOT_TOKEN=%s\n' "$TOKEN" > "$STATE/.env")
fi
BOT="$(jq -r .result.username <<<"$me")"
info "bot @$BOT"

say "4/6  Topics"
until [ "$(jq -r .result.has_topics_enabled <<<"$me")" = true ]; do
  info "Topics are off. With them on, each project gets its own topic in your chat with @$BOT;"
  info "without them the chat goes to the session started last. To turn them on:"
  info "  In @BotFather: /mybots → @$BOT → Bot Settings → enable topics (Threaded Mode)."
  info "  Not in the menu? Update the Telegram app, or use BotFather's mini app (the Open button)."
  read -r -p "  Press Enter when done (s to skip) " a || a=s
  [ "$a" = s ] && { info "skipped: the chat goes to the session started last (one conversation), until topics are on"; break; }
  me="$(tg getMe)"
done
[ "$(jq -r .result.has_topics_enabled <<<"$me")" = true ] && info "on"

say "5/6  Pair your Telegram account"
ACCESS="$STATE/access.json"
[ -f "$ACCESS" ] || echo '{"dmPolicy":"pairing","allowFrom":[],"groups":{},"pending":{}}' > "$ACCESS"
paired="$(jq -r '.allowFrom | length' "$ACCESS")"
# A second bot (TG_BOT=name): offer the accounts already paired with your other bots.
if [ "$paired" -eq 0 ]; then
  others="$(find "$CONFIG_DIR/channels" -mindepth 2 -maxdepth 2 -path '*/telegram*/access.json' ! -path "$ACCESS" -print0 2>/dev/null \
    | xargs -0r jq -r '.allowFrom[]?' 2>/dev/null | sort -u | paste -sd' ' -)"
  if [ -n "$others" ] && yes_no "Your other bot(s) have $(wc -w <<<"$others") paired account(s) ($others). Pair them with @$BOT too?" Y; then
    jq --arg ids "$others" '.allowFrom = (.allowFrom + ($ids | split(" ")) | unique)' "$ACCESS" > "$ACCESS.tmp" && mv "$ACCESS.tmp" "$ACCESS"
    paired="$(jq -r '.allowFrom | length' "$ACCESS")"
    info "A bot can't write to you before you start it: open https://t.me/$BOT and press Start."
    read -r -p "  Press Enter when done " _ || true
    for id in $others; do
      r="$(tg sendMessage "$(jq -nc --arg c "$id" --arg h "$(hostname)" '{chat_id:$c, text:("Paired with " + $h + ".")}')" || true)"
      if [ "$(jq -r .ok <<<"$r" 2>/dev/null)" = true ]; then info "paired $id: it got a test message"
      else info "paired $id, but Telegram says: $(jq -r '.description // "no answer"' <<<"$r" 2>/dev/null) (press Start in https://t.me/$BOT)"; fi
    done
  fi
fi
# y (and Enter) keeps the paired accounts as they are; n pairs another one.
if [ "$paired" -eq 0 ] || ! yes_no "$paired account(s) paired. Keep them as they are (n: pair another account)?" Y; then
  # We read updates ourselves, so nothing else may poll this bot right now.
  last="$(tg getUpdates '{"offset":-1,"timeout":0}')"
  if [ "$(jq -r .error_code <<<"$last")" = 409 ]; then
    info "Another program is reading @$BOT's messages, and Telegram allows only one. Likely:"
    info "  - a Claude session on the host started with Telegram (--channels): quit it;"
    info "  - another workstation using the same token: give it its own bot;"
    info "  - a devbox-tg daemon from another TG_BOT setting: devbox tg status, then devbox tg down."
    info "Then re-run: devbox tg setup"; exit 1
  fi
  offset=$(( $(jq -r '.result[-1].update_id // 0' <<<"$last") + 1 ))
  wait_s="${TG_PAIR_TIMEOUT:-300}"
  info "Open https://t.me/$BOT in Telegram, press Start (or send any message) from the account that"
  info "should drive Claude. Its name shows up here to confirm (waiting up to $((wait_s / 60)) min)…"
  info "  Nothing shows up? Check you wrote to @$BOT itself (not BotFather, not a group)."
  info "  Ctrl-C stops waiting; setup goes on (accounts paired already stay paired)."
  deadline=$(( SECONDS + wait_s )) done_pairing="" stop="" noted=$SECONDS
  # Ctrl-C ends only the wait: the hooks step and the daemon's restart still run.
  trap 'stop=1' INT
  while [ -z "$done_pairing$stop" ] && [ $SECONDS -lt $deadline ]; do
    if [ $(( SECONDS - noted )) -ge 60 ]; then
      noted=$SECONDS; info "  still waiting ($(( deadline - SECONDS )) s left; Ctrl-C stops waiting)"
    fi
    # The fallback outside $(…): a Ctrl-C makes the substitution itself fail, which set -e would end on.
    upd="$(tg getUpdates "{\"offset\":$offset,\"timeout\":25,\"allowed_updates\":[\"message\"]}")" || upd='{}'
    # Updates come in on fd 3 so the yes/no questions below still read the keyboard.
    while read -r u <&3; do
      [ -n "$u" ] || continue
      offset=$(( $(jq -r .update_id <<<"$u") + 1 ))
      [ "$(jq -r '.message.chat.type // ""' <<<"$u")" = private ] || continue
      id="$(jq -r .message.from.id <<<"$u")"
      who="$(jq -r '.message.from | [.first_name, .last_name] | map(select(.)) | join(" ")' <<<"$u")"
      handle="$(jq -r '.message.from.username // empty' <<<"$u")"
      if jq -e --arg id "$id" '.allowFrom | index($id)' "$ACCESS" >/dev/null; then
        info "$who${handle:+ (@$handle)} is paired already; stopped waiting"; done_pairing=1; break
      fi
      if yes_no "Pair $who${handle:+ (@$handle)}, id $id?" N; then
        jq --arg id "$id" '.allowFrom = (.allowFrom + [$id] | unique)' "$ACCESS" > "$ACCESS.tmp" && mv "$ACCESS.tmp" "$ACCESS"
        tg sendMessage "$(jq -nc --arg c "$id" --arg h "$(hostname)" \
          '{chat_id:$c, text:("Paired with " + $h + ". Start a session (devbox up) and its project topic appears here.")}')" >/dev/null
        info "paired $who"
        yes_no "Done pairing (n: pair another account)?" Y && done_pairing=1
      fi
    done 3< <(jq -c '.result[]?' <<<"$upd")
  done
  trap - INT
  [ -z "$stop" ] || { echo >&2; info "stopped waiting"; }
  tg getUpdates "{\"offset\":$offset,\"timeout\":0}" >/dev/null || true   # acknowledge what we read
  [ -n "$done_pairing$stop" ] || [ "$(jq -r '.allowFrom | length' "$ACCESS")" -gt "$paired" ] \
    || info "no account paired (timed out); re-run devbox tg setup when you have Telegram at hand"
fi
if [ "$(jq -r .dmPolicy "$ACCESS")" != allowlist ] && [ "$(jq -r '.allowFrom | length' "$ACCESS")" -gt 0 ] \
   && yes_no "Only paired accounts may use the bot (recommended)?" Y; then
  jq '.dmPolicy = "allowlist"' "$ACCESS" > "$ACCESS.tmp" && mv "$ACCESS.tmp" "$ACCESS"
fi
chmod 600 "$ACCESS" "$STATE/.env"

say "6/6  Hooks in $CONFIG_DIR/settings.json"
SETTINGS="$CONFIG_DIR/settings.json"
if [ ! -f "$SNIPPET" ]; then
  info "skipped: $SNIPPET missing"
else
  [ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
  # Append the snippet's hook entries, permissions and plugins that aren't there yet.
  merged="$(jq -s '.[0] as $a | .[1] as $b
    | $a
    | .permissions.allow = (((.permissions.allow // []) + ($b.permissions.allow // [])) | unique)
    | .enabledPlugins = ((.enabledPlugins // {}) + ($b.enabledPlugins // {}))
    | .hooks = (reduce ($b.hooks | keys[]) as $k ((.hooks // {});
        .[$k] = ((.[$k] // []) + [ $b.hooks[$k][] | select(. as $e | (($a.hooks[$k] // []) | any(. == $e)) | not) ])))' \
    "$SETTINGS" "$SNIPPET")"
  if [ "$merged" = "$(jq . "$SETTINGS")" ]; then
    info "already there"
  elif yes_no "Add the Telegram hooks and permissions (a backup goes to settings.json.bak)?" Y; then
    cp -p "$SETTINGS" "$SETTINGS.bak"; printf '%s\n' "$merged" > "$SETTINGS"; info "merged"
  else
    info "skipped; merge $SNIPPET by hand later"
  fi
fi

say "Telegram is set up: @$BOT, $(jq -r '.allowFrom | length' "$ACCESS") paired account(s), policy $(jq -r .dmPolicy "$ACCESS")."
info "Next: devbox up in a project. Its topic (named after the folder) appears in your chat with @$BOT;"
info "write there to talk to that project's Claude. /new, /resume and /restart work in a topic."
info "Something off? devbox tg check, then the Troubleshooting part of telegram/README.md."
