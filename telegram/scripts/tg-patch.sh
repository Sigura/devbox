#!/usr/bin/env bash
# Keeps local server.ts changes across telegram plugin updates.
#   save   record the installed server.ts as ours and the matching upstream as base
#   check  exit 0 if the installed plugin has our changes, 1 if not
#   apply  3-way merge ours into the installed server.ts (git merge-file), and copy the modules
#          ours imports (chat-core.ts, opencode.ts, rich.ts) beside it (ours alone has no upstream to merge with)
#   hook   SessionStart: apply when clean, otherwise tell the user
set -euo pipefail
shopt -s inherit_errexit

CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
PLUGINS="$CONFIG_DIR/plugins"
UPSTREAM="$PLUGINS/marketplaces/claude-plugins-official/external_plugins/telegram"
KEEP="$CONFIG_DIR/scripts/telegram-patch"
OURS="$KEEP/ours.ts"
MODULES=(chat-core.ts opencode.ts rich.ts)
BASE="$KEEP/base.ts"
BASE_VERSION="$KEEP/base.version"

step() { echo "tg-patch: $*" >&2; }
fail() { echo "tg-patch: $*" >&2; exit 2; }

command -v git >/dev/null || fail "git not found (needed for git merge-file)"
command -v python3 >/dev/null || fail "python3 not found"

record="$(python3 -c '
import json, sys
p = json.load(open(sys.argv[1]))["plugins"]["telegram@claude-plugins-official"][0]
print(p["version"], p["installPath"])
' "$PLUGINS/installed_plugins.json")" || fail "couldn't read telegram install record from $PLUGINS/installed_plugins.json"
INSTALL_VERSION="${record%% *}"
INSTALL_PATH="${record#* }"
INSTALLED="$INSTALL_PATH/server.ts"
[ -f "$INSTALLED" ] || fail "$INSTALLED missing"

upstream_version() {
  python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$UPSTREAM/.claude-plugin/plugin.json"
}

# A file left with git's conflict markers doesn't parse, and the plugin then dies at start.
merged_or_fail() {
  local f
  for f in "$@"; do
    if grep -qE '^(<<<<<<<|>>>>>>>) ' "$f"; then
      fail "$f has merge conflict markers: resolve them in the devbox checkout, then: devbox tg install"
    fi
  done
}

save() {
  local uv
  uv="$(upstream_version)"
  [ "$uv" = "$INSTALL_VERSION" ] || fail "upstream checkout is $uv but installed is $INSTALL_VERSION; can't pick a base"
  merged_or_fail "$INSTALLED"
  mkdir -p "$KEEP"
  cp "$INSTALLED" "$OURS"
  cp "$UPSTREAM/server.ts" "$BASE"
  echo "$INSTALL_VERSION" > "$BASE_VERSION"
  step "saved ours + base for $INSTALL_VERSION"
}

saved() {
  [ -f "$OURS" ] && [ -f "$BASE" ] || fail "nothing saved yet, run: $0 save"
  local m
  for m in "${MODULES[@]}"; do
    [ -f "$KEEP/$m" ] || fail "$KEEP/$m missing (ours.ts imports it): devbox tg setup"
  done
  merged_or_fail "$OURS" "${MODULES[@]/#/$KEEP/}"
}

check() {
  saved
  local m
  cmp -s "$INSTALLED" "$OURS" || return 1
  for m in "${MODULES[@]}"; do
    cmp -s "$INSTALL_PATH/$m" "$KEEP/$m" || return 1
  done
}

# Prints the conflict count; 0 means the installed plugin now has our changes.
apply() {
  saved
  local conflicts m
  conflicts="$(apply_server)"
  for m in "${MODULES[@]}"; do
    if [ "$conflicts" -eq 0 ] && ! cmp -s "$INSTALL_PATH/$m" "$KEEP/$m"; then
      step "copying $m beside server.ts"
      cp "$KEEP/$m" "$INSTALL_PATH/$m"
    fi
  done
  echo "$conflicts"
}

apply_server() {
  cmp -s "$INSTALLED" "$OURS" && { step "installed $INSTALL_VERSION already has our changes"; echo 0; return; }
  if cmp -s "$INSTALLED" "$BASE"; then
    step "installed file is the unchanged base, copying ours"
    cp "$OURS" "$INSTALLED"
    echo 0
    return
  fi
  # Same plugin version as ours' base: the installed file is our earlier patch (devbox tg setup
  # brought a newer ours), not an upstream change, so ours replaces it. Merging the two
  # versions of our own patch against the base only produces conflicts.
  if [ "$INSTALL_VERSION" = "$(cat "$BASE_VERSION" 2>/dev/null)" ]; then
    step "installed $INSTALL_VERSION is ours' base version with an earlier patch, copying ours"
    cp "$OURS" "$INSTALLED"
    echo 0
    return
  fi
  step "merging ours (base $(cat "$BASE_VERSION")) into $INSTALL_VERSION"
  local merged="$KEEP/merged.ts" conflicts=0
  git merge-file -p -L ours -L base -L "upstream-$INSTALL_VERSION" "$OURS" "$BASE" "$INSTALLED" > "$merged" || conflicts=$?
  if [ "$conflicts" -ne 0 ]; then
    step "$conflicts conflict(s); resolve $merged, copy it to $INSTALLED, then run: $0 save"
    echo "$conflicts"
    return
  fi
  cp "$INSTALLED" "$BASE"
  echo "$INSTALL_VERSION" > "$BASE_VERSION"
  cp "$merged" "$INSTALLED"
  cp "$merged" "$OURS"
  rm -f "$merged"
  step "merged cleanly into $INSTALL_VERSION"
  echo 0
}

hook() {
  [ -f "$OURS" ] || exit 0
  check && exit 0
  local conflicts msg
  conflicts="$(apply)"
  if [ "$conflicts" -eq 0 ]; then
    msg="Telegram plugin updated to $INSTALL_VERSION; local changes were re-applied. Reconnect it with /mcp to load them."
  else
    msg="Telegram plugin updated to $INSTALL_VERSION; re-applying local changes hit $conflicts conflict(s). Resolve $KEEP/merged.ts, copy it to $INSTALLED, then run ~/.claude/scripts/tg-patch.sh save."
  fi
  command -v notify-send >/dev/null && notify-send --app-name="Claude Code" "Telegram plugin" "$msg"
  echo "[tg-patch] $msg Tell the user this in one line."
}

case "${1:-}" in
  save) save ;;
  check) if check; then step "up to date"; else step "installed $INSTALL_VERSION lacks our changes"; exit 1; fi ;;
  apply) [ "$(apply)" -eq 0 ] ;;
  hook) hook ;;
  *) echo "usage: $0 save|check|apply|hook" >&2; exit 2 ;;
esac
