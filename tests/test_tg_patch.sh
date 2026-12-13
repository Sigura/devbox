#!/usr/bin/env bash
# tg-patch.sh apply: a newer ours on the same plugin version replaces the earlier patch;
# a new plugin version gets a 3-way merge (clean, or conflicts left for the user).
# chat-core.ts, which ours imports, is copied beside server.ts whenever ours is there.
. "$(dirname "$0")/lib.sh"
echo "test_tg_patch"
PATCH="$ROOT/telegram/scripts/tg-patch.sh"
export CLAUDE_CONFIG_DIR="$T/claude"
P="$CLAUDE_CONFIG_DIR/plugins" K="$CLAUDE_CONFIG_DIR/scripts/telegram-patch"
mkdir -p "$P/marketplaces/claude-plugins-official/external_plugins/telegram/.claude-plugin" "$K"
installed() {   # installed() VERSION: the plugin record and its cache folder
  mkdir -p "$P/cache/telegram/$1"
  printf '{"plugins":{"telegram@claude-plugins-official":[{"version":"%s","installPath":"%s"}]}}\n' "$1" "$P/cache/telegram/$1" > "$P/installed_plugins.json"
  printf '{"version":"%s"}\n' "$1" > "$P/marketplaces/claude-plugins-official/external_plugins/telegram/.claude-plugin/plugin.json"
}
printf 'a\nb\nc\nd\ne\nf\ng\n' > "$K/base.ts"; echo 1.0 > "$K/base.version"
printf 'a\nB2\nc\nd\ne\nf\ng\n' > "$K/ours.ts"   # devbox's newer patch
echo core1 > "$K/chat-core.ts"; echo oc1 > "$K/opencode.ts"; echo rich1 > "$K/rich.ts"

# Same version, the installed file is our earlier patch (same line changed): ours replaces it.
installed 1.0; printf 'a\nB1\nc\nd\ne\nf\ng\n' > "$P/cache/telegram/1.0/server.ts"
bash "$PATCH" apply 2>"$T/a.log" && ok "same version: applied" || fail "same version: $(cat "$T/a.log")"
eq "same version: ours installed" "$(cat "$P/cache/telegram/1.0/server.ts")" "$(cat "$K/ours.ts")"
[ ! -f "$K/merged.ts" ] && ok "same version: no conflict file" || fail "same version: no conflict file"
eq "same version: modules beside server.ts" "$(cat "$P/cache/telegram/1.0/chat-core.ts" "$P/cache/telegram/1.0/opencode.ts" "$P/cache/telegram/1.0/rich.ts" | paste -sd' ')" "core1 oc1 rich1"
bash "$PATCH" check 2>/dev/null && ok "check: up to date" || fail "check: up to date"

# A newer module alone: check sees it, apply copies it and leaves server.ts.
echo core2 > "$K/chat-core.ts"
bash "$PATCH" check 2>/dev/null && fail "newer module: check sees it" || ok "newer module: check sees it"
bash "$PATCH" apply 2>"$T/m.log" && ok "newer module: applied" || fail "newer module: $(cat "$T/m.log")"
eq "newer module: copied" "$(cat "$P/cache/telegram/1.0/chat-core.ts")" core2
eq "newer module: server.ts as it was" "$(cat "$P/cache/telegram/1.0/server.ts")" "$(cat "$K/ours.ts")"

# New upstream version changing another line: merged cleanly, base moves on.
installed 1.1; printf 'a\nb\nc\nd\ne\nf\nG\n' > "$P/cache/telegram/1.1/server.ts"
bash "$PATCH" apply 2>"$T/b.log" && ok "new version: merged" || fail "new version: $(cat "$T/b.log")"
eq "new version: both changes" "$(cat "$P/cache/telegram/1.1/server.ts" | paste -sd' ')" "a B2 c d e f G"
eq "new version: base version" "$(cat "$K/base.version")" 1.1
eq "new version: module beside server.ts" "$(cat "$P/cache/telegram/1.1/chat-core.ts")" core2

# New upstream version changing our line: conflicts, the installed file stays as it was.
installed 1.2; printf 'a\nBX\nc\nd\ne\nf\nG\n' > "$P/cache/telegram/1.2/server.ts"
bash "$PATCH" apply 2>"$T/c.log" && fail "conflict: reported" || ok "conflict: reported"
has "conflict: says how to resolve" "$(cat "$T/c.log")" "conflict(s); resolve"
eq "conflict: installed untouched" "$(sed -n 2p "$P/cache/telegram/1.2/server.ts")" BX
[ ! -f "$P/cache/telegram/1.2/chat-core.ts" ] && ok "conflict: no module without ours" || fail "conflict: no module without ours"

# An ours left unmerged in the checkout (git stash pop) is never installed.
installed 1.0; printf 'a\nB1\nc\n' > "$P/cache/telegram/1.0/server.ts"
printf 'a\n<<<<<<< Updated upstream\nB2\n=======\nB3\n>>>>>>> Stashed changes\nc\n' > "$K/ours.ts"
bash "$PATCH" apply 2>"$T/u.log" && fail "unmerged ours: refused" || ok "unmerged ours: refused"
has "unmerged ours: says why" "$(cat "$T/u.log")" "ours.ts has merge conflict markers"
has "unmerged ours: says what to run" "$(cat "$T/u.log")" "then: devbox tg install"
eq "unmerged ours: installed untouched" "$(sed -n 2p "$P/cache/telegram/1.0/server.ts")" B1
done_
