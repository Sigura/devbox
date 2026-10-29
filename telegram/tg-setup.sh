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

say()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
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
  info "Create a bot: @BotFather → /newbot → pick a name and a username ending in 'bot' → copy the token."
  while :; do
    read -r -s -p "  Bot token: " TOKEN; echo
    me="$(tg getMe || true)"
    [ "$(jq -r .ok <<<"$me" 2>/dev/null)" = true ] && break
    info "Telegram rejected that token ($(jq -r '.description // "no answer"' <<<"$me" 2>/dev/null)); try again."
  done
  (umask 077; printf 'TELEGRAM_BOT_TOKEN=%s\n' "$TOKEN" > "$STATE/.env")
fi
BOT="$(jq -r .result.username <<<"$me")"
info "bot @$BOT"

say "4/6  Topics"
until [ "$(jq -r .result.has_topics_enabled <<<"$me")" = true ]; do
  info "Topics are off. In @BotFather: /mybots → @$BOT → Bot Settings → enable topics (Threaded Mode)."
  read -r -p "  Press Enter when done (s to skip) " a || a=s
  [ "$a" = s ] && { info "skipped: no session will receive messages until topics are on"; break; }
  me="$(tg getMe)"
done
[ "$(jq -r .result.has_topics_enabled <<<"$me")" = true ] && info "on"

say "5/6  Pair your Telegram account"
ACCESS="$STATE/access.json"
[ -f "$ACCESS" ] || echo '{"dmPolicy":"pairing","allowFrom":[],"groups":{},"pending":{}}' > "$ACCESS"
paired="$(jq -r '.allowFrom | length' "$ACCESS")"
if [ "$paired" -eq 0 ] || yes_no "$paired account(s) paired. Pair another?" N; then
  # We read updates ourselves, so nothing else may poll this bot right now.
  last="$(tg getUpdates '{"offset":-1,"timeout":0}')"
  if [ "$(jq -r .error_code <<<"$last")" = 409 ]; then
    info "Another program is polling @$BOT (a Claude session with Telegram?). Stop it, then re-run."; exit 1
  fi
  offset=$(( $(jq -r '.result[-1].update_id // 0' <<<"$last") + 1 ))
  wait_s="${TG_PAIR_TIMEOUT:-300}"
  info "Send any message to https://t.me/$BOT from your Telegram account (waiting up to $((wait_s / 60)) min)…"
  deadline=$(( SECONDS + wait_s )) done_pairing=""
  while [ -z "$done_pairing" ] && [ $SECONDS -lt $deadline ]; do
    upd="$(tg getUpdates "{\"offset\":$offset,\"timeout\":25,\"allowed_updates\":[\"message\"]}" || echo '{}')"
    # Updates come in on fd 3 so the yes/no questions below still read the keyboard.
    while read -r u <&3; do
      [ -n "$u" ] || continue
      offset=$(( $(jq -r .update_id <<<"$u") + 1 ))
      [ "$(jq -r '.message.chat.type // ""' <<<"$u")" = private ] || continue
      id="$(jq -r .message.from.id <<<"$u")"
      who="$(jq -r '.message.from | [.first_name, .last_name] | map(select(.)) | join(" ")' <<<"$u")"
      handle="$(jq -r '.message.from.username // empty' <<<"$u")"
      if yes_no "Pair $who${handle:+ (@$handle)}, id $id?" N; then
        jq --arg id "$id" '.allowFrom = (.allowFrom + [$id] | unique)' "$ACCESS" > "$ACCESS.tmp" && mv "$ACCESS.tmp" "$ACCESS"
        tg sendMessage "$(jq -nc --arg c "$id" --arg h "$(hostname)" \
          '{chat_id:$c, text:("Paired with " + $h + ". Start a session (devbox up) and its project topic appears here.")}')" >/dev/null
        info "paired $who"
        yes_no "Pair another account?" N || done_pairing=1
      fi
    done 3< <(jq -c '.result[]?' <<<"$upd")
  done
  tg getUpdates "{\"offset\":$offset,\"timeout\":0}" >/dev/null || true   # acknowledge what we read
  [ -n "$done_pairing" ] || [ "$(jq -r '.allowFrom | length' "$ACCESS")" -gt "$paired" ] || info "no account paired (timed out)"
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
