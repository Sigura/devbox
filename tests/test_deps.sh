#!/usr/bin/env bash
# devbox deps and deps install against a stub docker, curl, sudo and apt-get, on a PATH without jq.
. "$(dirname "$0")/lib.sh"
echo "test_deps"

mkdir -p "$T/bin" "$T/sys" "$T/proj"; (cd "$T/proj" && git init -q)
# The machine's commands, less the ones deps looks for, so the test doesn't depend on what this host has.
for f in /usr/local/bin/* /usr/bin/* /bin/*; do
  n="${f##*/}"; case "$n" in jq|gh|curl|apt-get|sudo|docker|nvidia-smi|nvidia-ctk|nvidia-container-cli) continue ;; esac
  [ -e "$T/sys/$n" ] || [ -L "$T/sys/$n" ] || ln -s "$f" "$T/sys/$n"
done
export STUB_LOG="$T/docker.log" STUB_INPUTS=""
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "version "*) echo 27.0 ;;
  "info "*)    echo "Ubuntu 24.04" ;;
  "image inspect") [ -n "$STUB_INPUTS" ] || exit 1; case "$*" in *devbox.inputs*) echo "$STUB_INPUTS" ;; esac ;;
  "run "*)     case "$*" in *devbox-conda*) mkdir -p "$HOME/.devbox/tg-polish/.devbox"; touch "$HOME/.devbox/tg-polish/.devbox/conda-env.sha256" ;; esac ;;
  "inspect "*) exit 1 ;;
esac
exit 0
STUB
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" != -o ] || { printf hello > "$2"; shift; }; shift; done
STUB
printf '#!/bin/sh\necho "sudo $*" >> "$STUB_LOG"\n' > "$T/bin/sudo"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/apt-get"
chmod +x "$T/bin/"*
export PATH="$T/bin:$T/sys"
export DEVBOX_TG_WEIGHTS="$T/weights.tsv"
printf 'voice whisper-tiny 0 org/repo abc model.bin %s 5\n' 2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824 > "$DEVBOX_TG_WEIGHTS"
cd "$T/proj" || exit 1
printf 'GPUS=none\nGH_PR=off\nTG_VOICE=on\n' > .devbox.conf

out="$("$DEVBOX" deps 2>&1)" || true
grep -q "voice weights\|engine" <<<"$out" && fail "no bot: no weights or engine" || ok "no bot: no weights or engine"
has "no bot: tg setup offered" "$out" "Telegram: optional, no bot yet: devbox tg setup"
mkdir -p "$HOME/.claude/channels/telegram"; echo TELEGRAM_BOT_TOKEN=x > "$HOME/.claude/channels/telegram/.env"

out="$("$DEVBOX" deps 2>&1)" && fail "missing deps: exit 1" || ok "missing deps: exit 1"
has "docker" "$out" "ok   docker 27.0"
has "jq missing" "$out" "FAIL jq: missing, for reading Claude's JSON (without it: a container per read): devbox deps install (apt package jq)"
has "image not built" "$out" "FAIL image devbox-claude:latest: not built: devbox deps install builds it"
has "voice weights to download" "$out" "FAIL voice weights: whisper-tiny, 1 MB of 1 MB to download into $HOME/.devbox/tg-models: devbox deps install"
has "engine env missing" "$out" "FAIL voice and /po engine: no env in $HOME/.devbox/tg-polish yet"
grep -q '^gh ' <<<"$out" && fail "no gh line with GH_PR=off" || ok "no gh line with GH_PR=off"
echo TG_DAEMON=off >> .devbox.conf
out="$("$DEVBOX" deps 2>&1)" || true
has "TG_DAEMON=off: says so" "$out" "info Telegram: off (TG_DAEMON=off)"
grep -qE "voice weights|engine|Telegram: (scripts|the patch|plugin)" <<<"$out" && fail "TG_DAEMON=off: no bot, weights or engine checks" || ok "TG_DAEMON=off: no bot, weights or engine checks"
sed -i '/^TG_DAEMON=off$/d' .devbox.conf

# Declining apt: nothing is installed, the rest goes on.
"$DEVBOX" build >/dev/null
STUB_INPUTS="$(sed -n 's/.*--label devbox.inputs=\([0-9a-f]*\) .*/\1/p' "$STUB_LOG")"; export STUB_INPUTS
out="$(echo n | "$DEVBOX" deps install 2>&1)" || true
has "apt line shown" "$out" "sudo apt-get install -y jq"
has "apt skipped" "$out" "devbox: deps: skipped"
grep -q '^sudo' "$STUB_LOG" && fail "no sudo after n" || ok "no sudo after n"
eq "weights downloaded" "$(cat "$HOME/.devbox/tg-models/whisper-tiny/model.bin")" hello
has "engine env made" "$(cat "$STUB_LOG")" "devbox-claude:latest devbox-conda install"
has "weights ok after" "$out" "ok   voice weights: whisper-tiny (1 MB)"
has "engine ok after" "$out" "ok   voice and /po engine: its env in $HOME/.devbox/tg-polish"

# No terminal and no -y: apt isn't run.
"$DEVBOX" deps install </dev/null >/dev/null 2>&1 || true
grep -q '^sudo' "$STUB_LOG" && fail "no sudo without a terminal" || ok "no sudo without a terminal"
# -y: apt runs without asking, whatever the answer would be.
echo n | "$DEVBOX" deps install -y >/dev/null 2>&1 || true
has "apt update with -y" "$(cat "$STUB_LOG")" "sudo apt-get update"
has "apt with -y" "$(cat "$STUB_LOG")" "sudo apt-get install -y jq"

# A file whose SHA-256 differs is deleted, not kept.
rm -rf "$HOME/.devbox/tg-models"; printf 'voice whisper-tiny 0 org/repo abc model.bin %064d 5\n' 0 > "$DEVBOX_TG_WEIGHTS"
out="$(echo n | "$DEVBOX" deps install 2>&1)" && fail "bad sha: exit 1" || ok "bad sha: exit 1"
has "bad sha said" "$out" "its SHA-256 isn't the one in"
[ ! -e "$HOME/.devbox/tg-models/whisper-tiny/model.bin.part" ] && ok "bad sha: part removed" || fail "bad sha: part removed"
done_
