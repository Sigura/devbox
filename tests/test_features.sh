#!/usr/bin/env bash
# The settings overview: devbox features, and up printing it once per settings (stub docker, no daemon).
. "$(dirname "$0")/lib.sh"
echo "test_features"

mkdir -p "$T/bin" "$T/proj"; (cd "$T/proj" && git init -q)
export STUB_LOG="$T/docker.log"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "network inspect") [[ $* != *Gateway* ]] || echo 172.17.0.1; exit 0 ;;
  "inspect "*) exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
mkdir -p "$HOME/.config/devbox"; echo APPROVALS=deny > "$HOME/.config/devbox/default.conf"
printf 'GPUS=none\nFIREWALL=1\nROLE=none\nGH_PR=off\nJOB_MCP=off\n' > .devbox.conf
row() { grep -F -- "$2" <<<"$1" || true; }

out="$("$DEVBOX" up 2>&1)" || fail "up: $out"
has "first up: the overview" "$out" "devbox: settings of proj"
has "first up: an on feature, its value from the machine file" "$(row "$out" Approvals)" "✓ Approvals     refuse (machine)"
has "first up: an on feature's switch" "$(row "$out" Approvals)" "--approvals wait"
has "first up: an off feature and how to turn it on" "$(row "$out" GPUs)" "– GPUs          none"
has "first up: the off feature's switch" "$(row "$out" GPUs)" "--gpus all"
has "first up: a group with its docs" "$out" " Network docs/network.md"
has "first up: Telegram not set up, how to" "$(row "$out" Topic)" "devbox tg setup"
eq "first up: no Telegram-only rows without Telegram" "$(row "$out" Voice)" ""
eq "first up: plain text without a terminal" "$(grep -c $'\e' <<<"$out" || true)" 0
has "first up: the attach line still last" "$(tail -1 <<<"$out")" "devbox: started proj"

out="$("$DEVBOX" up 2>&1)" || fail "second up: $out"
eq "same settings: not shown again" "$(row "$out" "settings of")" ""

echo APPROVALS=ask >> .devbox.conf
out="$("$DEVBOX" up 2>&1)" || fail "changed up: $out"
has "changed settings: shown again" "$out" "devbox: settings of proj"
has "changed settings: the project's value, no (machine)" "$(row "$out" Approvals)" "– Approvals     wait             "
has "changed settings: how to turn it back on" "$(row "$out" Approvals)" "--approvals approve"

out="$("$DEVBOX" features 2>&1)"
has "features: always shows it" "$out" "devbox: settings of proj"
echo FIREWALL=0 >> .devbox.conf
out="$("$DEVBOX" features 2>&1)"
has "features: a risky setting is a warning with its fix" "$(row "$out" Firewall)" "! Firewall      open             no network limits"
has "features: the fix" "$(row "$out" Firewall)" "--network ip"
has "features: Claude asks before commands with an open network" "$(row "$out" "Asks first")" "– Asks first    commands"

out="$(script -qec "$DEVBOX features" /dev/null 2>&1)"
has "terminal: coloured" "$out" $'\e[32m✓'
out="$(NO_COLOR=1 script -qec "$DEVBOX features" /dev/null 2>&1)"
eq "terminal with NO_COLOR: plain" "$(grep -c $'\e\[' <<<"$out" || true)" 0

# Every switch it names is a real setup flag, every key a setting with a default in devbox.
keys="$(sed -n '/^FEATURES=(/,/^)/p' "$ROOT/lib/box.sh" | sed -nE 's/^  "([A-Z_]+);.*/\1/p')"
for k in $keys; do grep -qE "^($k=|unset $k( |$))" "$ROOT/devbox" || fail "table: $k has no default in devbox"; done
for f in $(sed -n '/^FEATURES=(/,/^)/p' "$ROOT/lib/box.sh" | grep -oE -- '--[a-z-]+' | sort -u); do
  grep -qF -- "\`$f " "$ROOT/docs/setup-flags.md" || fail "table: $f is not a setup flag (docs/setup-flags.md)"
done
ok "table: $(wc -w <<<"$keys") settings, their flags real"
done_
