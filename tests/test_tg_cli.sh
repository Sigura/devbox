#!/usr/bin/env bash
# devbox tg + up wiring against a stub docker: daemon container args, project container env,
# read-only protections, Claude rules, and tg install into ~/.claude.
. "$(dirname "$0")/lib.sh"
echo "test_tg_cli"

mkdir -p "$T/bin" "$T/proj"; (cd "$T/proj" && git init -q && touch README.md)   # not empty: no role template
export STUB_LOG="$T/docker.log"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;   # image exists
  "logs -f") trap '' INT; exec sleep 30 ;;   # a CLI that doesn't exit on Ctrl+C
  "inspect "*) exit 1 ;;       # no containers yet
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
echo GPUS=none > .devbox.conf

# Without telegram/ installed: no daemon, no external flag.
"$DEVBOX" up >/dev/null
eq "no daemon without tg install" "$(grep -c 'devbox-tg' "$STUB_LOG" || true)" 0

# Installed + configured: daemon container first, then the project with TG_DAEMON_EXTERNAL.
mkdir -p "$HOME/.claude/scripts" "$HOME/.claude/channels/telegram" "$HOME/.claude/plugins" "$HOME/.claude/hooks"
touch "$HOME/.claude/scripts/tg-daemon.ts" "$HOME/.claude/settings.json"
echo 'TELEGRAM_BOT_TOKEN=1:x' > "$HOME/.claude/channels/telegram/.env"
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null
tg="$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)"; prj="$(grep -- '--name proj ' "$STUB_LOG" || true)"
has "daemon container started" "$tg" "--restart unless-stopped"
has "daemon runs tg-daemon.ts" "$tg" "tg-daemon.ts"
has "daemon names this machine in its 409 notes" "$tg" "-e DEVBOX_HOST=$(hostname) "
has "daemon reads the bot's settings first" "$tg" 'set -a; . "$TELEGRAM_STATE_DIR/'
has "daemon sees only the state dir" "$tg" "-v $HOME/.claude/channels/telegram:$HOME/.claude/channels/telegram "
eq "daemon has no full ~/.claude" "$(grep -c -- "-v $HOME/.claude:" <<<"$tg" || true)" 0
has "project uses external daemon" "$prj" "TG_DAEMON_EXTERNAL=1"
has "the commit it was made from" "$prj" "--label devbox.commit=$(git -C "$ROOT" rev-parse --short HEAD) "
eq "daemon started before project" "$(grep -n -- '--name devbox-tg \|--name proj ' "$STUB_LOG" | cut -d: -f1 | tr '\n' ' ')" "$(grep -n -- '--name devbox-tg ' "$STUB_LOG" | cut -d: -f1) $(grep -n -- '--name proj ' "$STUB_LOG" | cut -d: -f1) "
for m in scripts plugins hooks settings.json; do
  has "claude $m read-only" "$prj" "$HOME/.claude/$m:$HOME/.claude/$m:ro"
done

: > "$STUB_LOG"; printf 'TG_DAEMON=off\nPROTECT_PLUGINS=0\nCLAUDE_RULES=none\n' >> .devbox.conf; "$DEVBOX" up >/dev/null
prj="$(cat "$STUB_LOG")"
eq "TG_DAEMON=off" "$(grep -c 'devbox-tg\|TG_DAEMON_EXTERNAL' <<<"$prj" || true)" 0
eq "PROTECT_PLUGINS=0" "$(grep -c "plugins:ro" <<<"$prj" || true)" 0
has "CLAUDE_RULES=none" "$prj" "DEVBOX_RULES=none"

# Claude home: default "devbox" = ~/.claude-devbox/shared, apart from the host; shared bits mounted on top.
sed -i '/CLAUDE_RULES=none/d' .devbox.conf
echo "# my prefs" > "$HOME/.claude/CLAUDE.md"
mkdir -p "$HOME/.config/devbox"; echo 'CLAUDE_CODE_OAUTH_TOKEN=x' > "$HOME/.config/devbox/claude.env"
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "devbox home mounted as ~/.claude" "$prj" "-v $HOME/.claude-devbox/shared:$HOME/.claude "
eq "host ~/.claude not mounted whole" "$(grep -c -- "-v $HOME/.claude:$HOME/.claude " <<<"$prj" || true)" 0
has "your CLAUDE.md shared read-only" "$prj" "$HOME/.claude/CLAUDE.md:$HOME/.claude/CLAUDE.md:ro"
has "telegram state shared" "$prj" "-v $HOME/.claude/channels:$HOME/.claude/channels "
st="$HOME/.claude/channels/telegram"
has "telegram: its folder a mount point (can't be swapped)" "$prj" "-v $st:$st "
has "telegram: token read-only" "$prj" "-v $st/.env:$st/.env:ro"
has "telegram: allowlist read-only" "$prj" "-v $st/access.json:$st/access.json:ro"
has "telegram: a missing allowlist made first" "$(cat "$st/access.json")" '"allowFrom":[]'
eq "telegram: allowlist yours only" "$(stat -c %a "$st/access.json")" 600
has "login token passed" "$prj" "--env-file $HOME/.config/devbox/claude.env"
has "onboarding seeded" "$(cat "$HOME/.claude-devbox/shared/.claude.json")" "hasCompletedOnboarding"
eq "no duplicate mount targets" "$(grep -o -- '-v [^ ]*' <<<"$prj" | awk -F: '{print $2}' | sort | uniq -d)" ""
echo 'CLAUDE_HOME=container' >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null
has "container mode: own home" "$(cat "$STUB_LOG")" "-v $HOME/.claude-devbox/proj:$HOME/.claude "
sed -i 's/^CLAUDE_HOME=container/CLAUDE_HOME=host/' .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "host mode: your ~/.claude" "$prj" "-v $HOME/.claude:$HOME/.claude "
eq "host mode: no login env-file" "$(grep -c -- '--env-file' <<<"$prj" || true)" 0
eq "host mode: no duplicate mount targets" "$(grep -o -- '-v [^ ]*' <<<"$prj" | awk -F: '{print $2}' | sort | uniq -d)" ""
sed -i '/^CLAUDE_HOME=/d' .devbox.conf
# A folder named twice is mounted once, writable when any of its entries is: read-only and writable,
# twice read-only, and the project itself as a read-only folder.
mkdir -p "$T/both" "$T/data2"
printf 'RO_MOUNTS=(%s %s %s %s)\nRW_MOUNTS=(%s)\n' "$T/both" "$T/data2" "$T/data2" "$PWD" "$T/both" >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null; prj="$(grep -- '--name proj ' "$STUB_LOG")"
eq "mounted twice: no duplicate mount targets" "$(grep -o -- '-v [^ ]*' <<<"$prj" | awk -F: '{print $2}' | sort | uniq -d)" ""
has "mounted twice: writable wins" "$prj" "-v $T/both:$T/both "
has "mounted twice: read-only stays read-only" "$prj" "-v $T/data2:$T/data2:ro "
has "mounted twice: the project stays writable" "$prj" "-v $PWD:$PWD "
sed -i '/^RO_MOUNTS=/d; /^RW_MOUNTS=/d' .devbox.conf
# A folder that isn't there: a warning, the container starts without it and with the others.
printf 'RO_MOUNTS=(%s %s)\nRW_MOUNTS=(%s)\n' "$T/gone" "$T/data2" "$T/gone-rw" >> .devbox.conf
: > "$STUB_LOG"; rc=0; out="$("$DEVBOX" up 2>&1 >/dev/null)" || rc=$?; prj="$(grep -- '--name proj ' "$STUB_LOG")"
eq "missing mount: up goes on" "$rc" 0
has "missing mount: a warning" "$out" "devbox: warning: no $T/gone (RO_MOUNTS/RW_MOUNTS in .devbox.conf): not mounted"
has "missing mount: the writable one too" "$out" "devbox: warning: no $T/gone-rw "
eq "missing mount: not mounted" "$(grep -c -- "-v $T/gone" <<<"$prj" || true)" 0
has "missing mount: the others are" "$prj" "-v $T/data2:$T/data2:ro "
sed -i '/^RO_MOUNTS=/d; /^RW_MOUNTS=/d' .devbox.conf
# ~/.claude as the project: mounted once, as the host's home, whatever CLAUDE_HOME says.
(cd "$HOME/.claude" && printf 'GPUS=none\nROLE=none\nCLAUDE_HOME=devbox\n' > .devbox.conf && : > "$STUB_LOG" && "$DEVBOX" up >/dev/null 2>&1) || fail "up in ~/.claude"
prj="$(grep -- '--name claude ' "$STUB_LOG")"
has "the Claude folder as the project: mounted" "$prj" "-v $HOME/.claude:$HOME/.claude "
eq "the Claude folder as the project: no duplicate mount targets" "$(grep -o -- '-v [^ ]*' <<<"$prj" | awk -F: '{print $2}' | sort | uniq -d)" ""
has "the Claude folder as the project: settings stay read-only" "$prj" "-v $HOME/.claude/settings.json:$HOME/.claude/settings.json:ro"
rm -f "$HOME/.claude/.devbox.conf"

# session.sh passes the rules file to claude
grep -qF -- '--append-system-prompt \"\$(cat $rules)\"' "$ROOT/session.sh" && ok "session appends rules" || fail "session appends rules"
grep -q 'COPY devbox-rules.md /etc/devbox/CLAUDE.md' "$ROOT/Dockerfile" && ok "image ships rules" || fail "image ships rules"
# Window 0: tg-claude.sh only with the Telegram daemon; plain claude before tg setup or with TG_DAEMON=off
eval "$(grep '^launcher()' "$ROOT/session.sh")"
eq "launch: no Telegram, plain claude" "$(TG_DAEMON_EXTERNAL='' DEVBOX_TG_BOT=b launcher)" claude
eq "launch: with the daemon" "$(TG_DAEMON_EXTERNAL=1 DEVBOX_TG_BOT='' launcher)" tg-claude.sh
eq "launch: its own bot" "$(TG_DAEMON_EXTERNAL=1 DEVBOX_TG_BOT=b launcher)" "tg-claude.sh -s b"
# --continue only when this Claude home has a session of the folder
eval "$(grep '^has_session()' "$ROOT/session.sh")"
mkdir -p "$T/ch/projects/-home-u-my-proj"
eq "no session: no --continue" "$(CLAUDE_CONFIG_DIR="$T/ch" has_session /home/u/my_proj && echo yes || echo no)" no
touch "$T/ch/projects/-home-u-my-proj/a.jsonl"
eq "session: --continue" "$(CLAUDE_CONFIG_DIR="$T/ch" has_session /home/u/my_proj && echo yes || echo no)" yes
# OpenCode: the folder's latest top-level session, read before OpenCode starts (its first start after
# the folder's first commit gives all of them one update time, and --continue then opens the oldest)
eval "$(grep '^oc_last()' "$ROOT/session.sh")"
eq "opencode: no database, no session" "$(XDG_DATA_HOME="$T/oc" oc_last /p)" ""
mkdir -p "$T/oc/opencode"
python3 -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create table session (id text, parent_id text, directory text, time_created int, time_updated int, time_archived int)")
c.executemany("insert into session values (?,?,?,?,?,?)", [("ses_old", None, "/p", 1, 5, None), ("ses_new", None, "/p", 3, 9, None),
  ("ses_child", "ses_new", "/p", 4, 20, None), ("ses_archived", None, "/p", 5, 30, 31), ("ses_other", None, "/q", 6, 40, None)])
c.commit()' "$T/oc/opencode/opencode.db"
eq "opencode: the folder's latest session" "$(XDG_DATA_HOME="$T/oc" oc_last /p)" ses_new
eq "opencode: none for another folder" "$(XDG_DATA_HOME="$T/oc" oc_last /r)" ""
# devbox plugin's project config: its enabled plugins, each by its folder
eval "$(grep '^project_plugins()' "$ROOT/session.sh")"
eq "project plugins: none installed" "$(project_plugins "$T/pp")" ""
mkdir -p "$T/pp/plugins"
echo '{"version": 2, "plugins": {"a@m": [{"installPath": "/x/a"}], "b@m": [{"installPath": "/x/b"}]}}' > "$T/pp/plugins/installed_plugins.json"
echo '{"enabledPlugins": {"a@m": true, "b@m": false}}' > "$T/pp/settings.json"
eq "project plugins: the enabled ones" "$(project_plugins "$T/pp")" /x/a

# tg install: copies scripts + hooks, keeps a changed file as .bak, fails cleanly without the plugin
echo old > "$HOME/.claude/scripts/tg-claude.sh"
out="$("$DEVBOX" tg install 2>&1 || true)"
eq "install copies daemon" "$(cmp -s "$ROOT/telegram/scripts/tg-daemon.ts" "$HOME/.claude/scripts/tg-daemon.ts" && echo same)" same
[ -x "$HOME/.claude/scripts/tg-claude.sh" ] && ok "wrapper executable" || fail "wrapper executable"
eq "changed file kept as .bak" "$(cat "$HOME/.claude/scripts/tg-claude.sh.bak")" old
[ -f "$HOME/.claude/hooks/telegram_bridge.py" ] && ok "hook installed" || fail "hook installed"
has "install only copies" "$out" "copied into ~/.claude"

# tg install from a checkout with an unmerged patch (git stash pop): refused before anything is copied
mkdir "$T/co"; cp -r "$ROOT/devbox" "$ROOT"/*.sh "$ROOT/lib" "$ROOT/telegram" "$T/co/"
printf '<<<<<<< Updated upstream\na\n=======\nb\n>>>>>>> Stashed changes\n' >> "$T/co/telegram/scripts/telegram-patch/ours.ts"
echo newer >> "$T/co/telegram/scripts/tg-daemon.ts"
out="$("$T/co/devbox" tg install 2>&1)" && fail "unmerged patch: install refused" || ok "unmerged patch: install refused"
has "unmerged patch: names the file" "$out" "merge conflict markers in $T/co/telegram/scripts/telegram-patch/ours.ts"
has "unmerged patch: says what to run" "$out" "then: devbox tg install"
eq "unmerged patch: nothing copied" "$(cmp -s "$ROOT/telegram/scripts/tg-daemon.ts" "$HOME/.claude/scripts/tg-daemon.ts" && echo same)" same

# tg setup: one-off interactive container with ~/.claude writable, then the daemon
sed -i '/TG_DAEMON=off/d' .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" tg setup >/dev/null 2>&1 || true
setup="$(grep -- '--name devbox-tg-setup ' "$STUB_LOG" || true)"
has "setup runs tg-setup.sh" "$setup" "tg-setup.sh"
has "setup is a --rm container" "$setup" "run --rm -i"
has "setup writes ~/.claude" "$setup" "-v $HOME/.claude:$HOME/.claude"
has "old daemon stopped first" "$(sed '/--name devbox-tg-setup /q' "$STUB_LOG")" "rm -f devbox-tg"
has "daemon started after setup" "$(tail -1 "$STUB_LOG")" "--name devbox-tg "

# Plugins dir read-only, but the telegram plugin gets a private writable copy per container
plug="$HOME/.claude/plugins/cache/claude-plugins-official/telegram/0.0.7"; mkdir -p "$plug"; echo upstream > "$plug/server.ts"
printf '{"plugins":{"telegram@claude-plugins-official":[{"installPath":"%s","version":"0.0.7"}]}}\n' "$plug" \
  > "$HOME/.claude/plugins/installed_plugins.json"
sed -i '/PROTECT_PLUGINS=0/d' .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null
prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "plugin copy mounted over install path" "$prj" "-v $HOME/.devbox/plugins/proj/telegram:$plug "
eq "copy has the plugin" "$(cat "$HOME/.devbox/plugins/proj/telegram/server.ts")" upstream
echo changed > "$HOME/.devbox/plugins/proj/telegram/server.ts"; : > "$STUB_LOG"; "$DEVBOX" up >/dev/null
eq "copy refreshed on up" "$(cat "$HOME/.devbox/plugins/proj/telegram/server.ts")" upstream
eq "host plugin untouched" "$(cat "$plug/server.ts")" upstream
# tg install with the plugin there: a stale or broken patch in it is replaced by the checkout's
echo broken > "$plug/server.ts"; out="$("$DEVBOX" tg install 2>&1)"
eq "install re-applies the patch" "$(cmp -s "$ROOT/telegram/scripts/telegram-patch/ours.ts" "$plug/server.ts" && echo same)" same
eq "install brings the modules" "$(cmp -s "$ROOT/telegram/scripts/telegram-patch/chat-core.ts" "$plug/chat-core.ts" && cmp -s "$ROOT/telegram/scripts/telegram-patch/opencode.ts" "$plug/opencode.ts" && cmp -s "$ROOT/telegram/scripts/telegram-patch/rich.ts" "$plug/rich.ts" && echo same)" same
has "install says the patch is applied" "$out" "patch applied to the plugin"
# An earlier patch in the host's plugin: the container's copy gets the checkout's, the host's stays
echo earlier > "$plug/chat-core.ts"; "$DEVBOX" up >/dev/null 2>&1
eq "copy gets the checkout's patch" "$(cmp -s "$ROOT/telegram/scripts/telegram-patch/chat-core.ts" "$HOME/.devbox/plugins/proj/telegram/chat-core.ts" && echo same)" same
eq "host's earlier patch untouched" "$(cat "$plug/chat-core.ts")" earlier
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$ROOT/telegram/settings.telegram.json" && ok "settings snippet is JSON" || fail "settings snippet is JSON"
# TG_BOT=name without its own setup: up says so instead of silently running without Telegram.
echo 'TG_BOT=work' >> .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" up 2>&1)"
has "TG_BOT not set up: hint" "$out" "TG_BOT=work isn't set up yet"
eq "TG_BOT not set up: no daemon" "$(grep -c 'devbox-tg' "$STUB_LOG" || true)" 0
sed -i '/^TG_BOT=/d' .devbox.conf

# Git signing: the host config is kept; a signing config gets a notice; GIT_SIGNING=off turns it off in containers only.
git config -f "$HOME/.gitconfig" commit.gpgsign true
: > "$STUB_LOG"; out="$("$DEVBOX" up 2>&1)"; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "signing: notice" "$out" "signing keys never enter the container"
has "signing: host config mounted" "$prj" "-v $HOME/.gitconfig:$HOME/.gitconfig:ro"
eq "signing: host config as is" "$(grep -c GIT_CONFIG_COUNT <<<"$prj" || true)" 0
echo 'GIT_SIGNING=off' >> .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" up 2>&1)"; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "signing off: env config" "$prj" "-e GIT_CONFIG_KEY_0=commit.gpgsign -e GIT_CONFIG_VALUE_0=false"
eq "signing off: no notice" "$(grep -c 'signs commits' <<<"$out" || true)" 0
eq "signing: host file untouched" "$(git config -f "$HOME/.gitconfig" commit.gpgsign)" true
sed -i '/^GIT_SIGNING=/d' .devbox.conf; rm "$HOME/.gitconfig"

# LLM_URL: Claude Code gets the endpoint and models; the host is pinned and its one port let through.
printf 'LLM_URL=http://localhost:4000\nLLM_MODEL=local-coder\n' >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "llm: endpoint" "$prj" "-e ANTHROPIC_BASE_URL=http://localhost:4000 "
has "llm: model" "$prj" "-e ANTHROPIC_MODEL=local-coder -e ANTHROPIC_SMALL_FAST_MODEL=local-coder "
has "llm: host pinned" "$prj" "--add-host localhost:127.0.0.1 "
has "llm: firewall opening" "$prj" "-e DEVBOX_LLM_ALLOW=127.0.0.1:4000 "
sed -i 's#^LLM_URL=.*#LLM_URL=https://10.1.2.3/v1#' .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "llm: an address, default https port" "$prj" "-e DEVBOX_LLM_ALLOW=10.1.2.3:443 "
eq "llm: an address needs no pin" "$(grep -c -- '--add-host' <<<"$prj" || true)" 0
sed -i 's#^LLM_URL=.*#LLM_URL=gpu-box:4000#' .devbox.conf
has "llm: a bad URL refused" "$("$DEVBOX" up 2>&1 || true)" "LLM_URL must be http(s)://HOST[:PORT][/PATH]"
sed -i '/^LLM_/d' .devbox.conf
# TG_POLISH_URL: the plugin in the container gets /po's model, let through the firewall as LLM_URL's is.
printf 'TG_POLISH=on\nTG_POLISH_URL=http://localhost:8080/v1\nTG_POLISH_MODEL=gemma\n' >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1; prj="$(grep -- '--name proj ' "$STUB_LOG")"
has "polish: endpoint and model" "$prj" "-e TG_POLISH_URL=http://localhost:8080/v1 -e TG_POLISH_MODEL=gemma "
has "polish: firewall opening" "$prj" "-e DEVBOX_LLM_ALLOW=127.0.0.1:8080 "
sed -i '/^TG_POLISH/d' .devbox.conf
# TG_POLISH_MODELS: the daemon's container runs /po's engine, with the weights read-only, its env kept
# on the host, the GPUs and no 512 MB limit. Without it the container stays small.
tg="$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)"
has "polish off: the small daemon" "$tg" "--memory 512m --pids-limit 256 "
eq "polish off: no GPU, no engine" "$(grep -c -- '--gpus\|-e TG_POLISH' <<<"$tg" || true)" 0
mkdir -p "$T/gguf"; printf 'TG_POLISH_MODELS=%s\nTG_POLISH_GPUS=device=1\n' "$T/gguf" >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" tg restart >/dev/null 2>&1
eq "polish off by default: the models folder alone starts no engine" "$(grep -c -- '-e TG_POLISH' "$STUB_LOG" || true)" 0
: > "$STUB_LOG"; out="$("$DEVBOX" tg restart --polish on 2>&1)"; tg="$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)"; ph="$HOME/.devbox/tg-polish"
has "polish: weights read-only, the env's folder" "$tg" "-e TG_POLISH_MODELS=$T/gguf -e TG_POLISH_HOME=$ph -v $T/gguf:$T/gguf:ro -v $ph:$ph "
has "polish: its GPU" "$tg" "--gpus device=1 -e NVIDIA_DRIVER_CAPABILITIES=compute,utility "
eq "polish: no memory limit" "$(grep -c -- '--memory' <<<"$tg" || true)" 0
has "polish: labelled" "$tg" "--label devbox.tg.polish=$T/gguf "
has "polish: the engine before the token, the daemon after" "$tg" 'tg-polish.sh" & set -a'
eq "polish: the env's folder is yours only" "$(stat -c %a "$ph")" 700
eq "polish: no PACKAGE_CACHE, no cache" "$(grep -c -- 'DEVBOX_PACKAGE_CACHE' <<<"$tg" || true)" 0
mkdir -p "$T/pc"; echo "PACKAGE_CACHE=$T/pc" >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" tg restart >/dev/null 2>&1; tg="$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)"
has "polish: the package cache, writable for the engine's install" "$tg" "-e DEVBOX_PACKAGE_CACHE=$T/pc -v $T/pc:$T/pc "
has "polish: conda's packages in the cache" "$tg" "-e CONDA_PKGS_DIRS=$T/pc/conda/pkgs "
sed -i '/^PACKAGE_CACHE=/d' .devbox.conf
has "polish on by flag: saved in the project" "$out" "saved TG_POLISH=on in $PWD/.devbox.conf"
# --polish off is saved and leaves the engine out, whatever TG_POLISH_MODELS says; on brings it back.
: > "$STUB_LOG"; out="$("$DEVBOX" tg restart --polish off 2>&1)"; tg="$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)"
has "polish off by flag: saved" "$out" "saved TG_POLISH=off in "
has "polish off by flag: the small daemon" "$tg" "--memory 512m --pids-limit 256 "
eq "polish off by flag: no GPU, no engine" "$(grep -c -- '--gpus\|-e TG_POLISH' <<<"$tg" || true)" 0
: > "$STUB_LOG"; "$DEVBOX" tg restart >/dev/null 2>&1
eq "polish off: kept for the next restart" "$(grep -c -- '-e TG_POLISH' "$STUB_LOG" || true)" 0
has "polish: the flag takes on or off" "$("$DEVBOX" tg restart --polish no 2>&1 || true)" "--polish takes on|off"
: > "$STUB_LOG"; "$DEVBOX" tg restart --polish on >/dev/null 2>&1
has "polish on by flag: the engine again" "$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)" "-e TG_POLISH_MODELS=$T/gguf "
sed -i "s|^TG_POLISH_MODELS=.*|TG_POLISH_MODELS=$T/nope|" .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" tg restart 2>&1)"; tg="$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)"
has "polish: a missing folder is said" "$out" "TG_POLISH_MODELS: no folder $T/nope"
has "polish: a missing folder still starts the daemon" "$tg" "--memory 512m "
sed -i '/^TG_POLISH/d' .devbox.conf
# TG_VOICE: devbox tg up downloads the manifest's weights for this machine's largest card into
# ~/.devbox/tg-models, each file checked against its SHA-256, and the engine gets the folder read-only.
# /po's model comes with them when TG_POLISH is on and names neither a folder nor an endpoint.
mkdir -p "$T/vbin"; m="$HOME/.devbox/tg-models"
sum() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
cat > "$T/weights.tsv" <<EOF
# KIND NAME MIN_CARD_MB REPO REVISION FILE SHA256 BYTES
voice whisper-small 0 org/small rev1 model.bin $(sum small) 5
voice whisper-large 4000 org/large rev2 model.bin $(sum large) 5
voice whisper-large 4000 org/large rev2 config.json $(sum large) 5
polish tiny 0 org/tiny rev3 tiny.gguf $(sum gguf) 4
polish big 11000 org/big rev4 big.gguf $(sum gguf) 4
EOF
cat > "$T/vbin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$STUB_LOG"
while [ $# -gt 1 ]; do [ "$1" != -o ] || out="$2"; shift; done
case "$1" in */org/small/*) printf small ;; */org/large/*) printf large ;; *) printf gguf ;; esac > "$out"
STUB
printf '#!/usr/bin/env bash\nprintf "0, 24564\\n1, 8192\\n"\n' > "$T/vbin/nvidia-smi"; chmod +x "$T/vbin/"*
voice() { : > "$STUB_LOG"; out="$(PATH="$T/vbin:$PATH" DEVBOX_TG_WEIGHTS="$T/weights.tsv" "$DEVBOX" tg restart "$@" 2>&1)"; tg="$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)"; }
voice --voice on
has "voice on by flag: saved in the project" "$out" "saved TG_VOICE=on in $PWD/.devbox.conf"
eq "voice: the GPU machine's Whisper, every file of it" "$(cd "$m" && echo */*)" "whisper-large/config.json whisper-large/model.bin"
has "voice: from the pinned commit" "$(cat "$STUB_LOG")" "https://huggingface.co/org/large/resolve/rev2/model.bin"
has "voice: the engine, its weights read-only" "$tg" "-e TG_POLISH_HOME=$ph -v $ph:$ph -e TG_VOICE_MODELS=$m -v $m:$m:ro "
has "voice: the engine on the GPUs" "$tg" " --gpus all "
has "voice: labelled" "$tg" "--label devbox.tg.voice=on "
eq "voice: no /po model without TG_POLISH" "$(grep -c -- '-e TG_POLISH_MODELS' <<<"$tg" || true)" 0
voice
eq "voice: weights that are there aren't downloaded again" "$(grep -c '^curl' "$STUB_LOG" || true)" 0
echo TG_POLISH=on >> .devbox.conf; voice
eq "voice + /po: the model for a 24 GB card" "$(cd "$m" && echo big/* tiny*)" "big/big.gguf tiny*"
has "voice + /po: one folder for both, mounted once" "$tg" "-e TG_POLISH_MODELS=$m -e TG_POLISH_HOME=$ph -v $m:$m:ro -v $ph:$ph -e TG_VOICE_MODELS=$m "
echo TG_POLISH_GPUS=device=1 >> .devbox.conf; voice
eq "voice + /po: the model for the engine's own card" "$(cd "$m" && echo tiny/*)" "tiny/tiny.gguf"
sed -i 's/^TG_POLISH_GPUS=.*/TG_POLISH_GPUS=none/' .devbox.conf; voice
eq "voice: without a GPU, the CPU's Whisper" "$(cd "$m" && echo whisper-small/*)" "whisper-small/model.bin"
: > "$STUB_LOG"; PATH="$T/vbin:$PATH" DEVBOX_TG_WEIGHTS="$T/weights.tsv" "$DEVBOX" up >/dev/null 2>&1
has "voice: the plugin is told, and whether to polish" "$(grep -- ' run ' "$STUB_LOG" | grep -v -- '--name devbox-tg ' || true)" "-e TG_VOICE=on -e TG_VOICE_POLISH=on "
rm -rf "$m"; sed -i "s/$(sum small)/$(sum other)/" "$T/weights.tsv"; voice || true
has "voice: a file with another SHA-256 is refused" "$out" "whisper-small/model.bin: its SHA-256 isn't the one in $T/weights.tsv"
eq "voice: and deleted" "$(ls "$m/whisper-small")" ""
eq "voice: and the daemon isn't started" "$tg" ""
: > "$STUB_LOG"; "$DEVBOX" tg restart --voice off --polish off >/dev/null 2>&1; tg="$(grep -- '--name devbox-tg ' "$STUB_LOG" || true)"
has "voice off by flag: the small daemon" "$tg" "--memory 512m --pids-limit 256 "
has "voice: the flag takes on or off" "$("$DEVBOX" tg restart --voice 2>&1 || true)" "--voice takes on|off"
sed -i '/^TG_/d' .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1
eq "llm: none by default" "$(grep -c ANTHROPIC_BASE_URL "$STUB_LOG" || true)" 0

# No login in the Claude home: up says so, and how to log in once for all.
rm -f "$HOME/.config/devbox/claude.env" "$HOME/.claude-devbox/shared/.credentials.json"
out="$("$DEVBOX" up 2>&1)"; has "login note: shared home" "$out" "Claude will ask for /login, once for all containers"
echo 'CLAUDE_HOME=container' >> .devbox.conf; out="$("$DEVBOX" up 2>&1)"
has "login note: one per container" "$out" "one login per container"
touch "$HOME/.claude-devbox/proj/.x"; echo '{}' > "$HOME/.claude-devbox/proj/.credentials.json"
eq "login note: none when logged in" "$("$DEVBOX" up 2>&1 | grep -c 'will ask for /login' || true)" 0
sed -i '/^CLAUDE_HOME=/d' .devbox.conf

# The host's login: copied into a Claude home that has none, a container /login kept, --from-host on request.
host_cred="$HOME/.claude/.credentials.json"; box_cred="$HOME/.claude-devbox/shared/.credentials.json"
mkdir -p "$HOME/.claude"; echo '{"host":1}' > "$host_cred"; rm -f "$box_cred"
out="$("$DEVBOX" up 2>&1)"; has "login seed: copied" "$out" "copied the host's Claude login into $HOME/.claude-devbox/shared"
eq "login seed: the host's" "$(cat "$box_cred")" '{"host":1}'
eq "login seed: mode 600" "$(stat -c %a "$box_cred")" 600
eq "login seed: no /login note" "$(grep -c 'will ask for /login' <<<"$out" || true)" 0
echo '{"container":1}' > "$box_cred"; "$DEVBOX" up >/dev/null 2>&1
eq "login seed: a container /login is kept" "$(cat "$box_cred")" '{"container":1}'
eq "login seed: host untouched" "$(cat "$host_cred")" '{"host":1}'
"$DEVBOX" login --from-host 2>/dev/null
eq "login --from-host: the host's again" "$(cat "$box_cred")" '{"host":1}'
echo '{"container":1}' > "$box_cred"; rm "$host_cred"
has "login --from-host: none on the host" "$("$DEVBOX" login --from-host 2>&1 || true)" "no Claude login on the host"
eq "login --from-host: container's kept" "$(cat "$box_cred")" '{"container":1}'
eq "login --from-host: nothing written to the host" "$([ -e "$host_cred" ] && echo yes || echo no)" no
has "login: bad option" "$("$DEVBOX" login --foo 2>&1 || true)" "usage: devbox login [--account|--from-host]"
: > "$STUB_LOG"; out="$("$DEVBOX" login --account 2>&1)"
has "login --account: says what it opens" "$out" "claude auth login opens a login link"
has "login --account: into the containers' home" "$(cat "$STUB_LOG")" "-e CLAUDE_CONFIG_DIR=$HOME/.claude -v $HOME/.claude-devbox/shared:$HOME/.claude"
has "login --account: claude auth login" "$(cat "$STUB_LOG")" "claude auth login --claudeai && claude auth status --text"
echo 'CLAUDE_HOME=host' >> .devbox.conf
has "login --account: refused with CLAUDE_HOME=host" "$("$DEVBOX" login --account 2>&1 || true)" "CLAUDE_HOME=host shares ~/.claude"
sed -i '/^CLAUDE_HOME=/d' .devbox.conf
rm -f "$box_cred"

# help works anywhere; a typo is an error with the list, not a silent `up`.
out="$(cd / && "$DEVBOX" help)" && ok "help exits 0" || fail "help exits 0"
has "help lists commands" "$out" "devbox tg setup"
out="$("$DEVBOX" atach 2>&1)" && fail "typo exits non-zero" || ok "typo exits non-zero"
has "typo named" "$out" "unknown command 'atach'"
# Ctrl+C ends logs that follow even when docker doesn't exit on it
ctrl_c "tg logs: Ctrl+C ends it" "$DEVBOX" tg logs
ctrl_c "logs: Ctrl+C ends it" "$DEVBOX" logs

# tg-claude.sh: devbox restart's --continue applies to the first launch only; /new relaunches fresh
mkdir -p "$T/wbin" "$T/wstate"
cat > "$T/wbin/claude" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CLAUDE_LOG"
n=$(wc -l < "$CLAUDE_LOG")
[ "$n" -eq 1 ] && echo "fresh 1" > "$TELEGRAM_STATE_DIR/restart-$TG_CLAUDE_WRAPPER"
[ "$n" -eq 2 ] && echo "resume 1 abc" > "$TELEGRAM_STATE_DIR/restart-$TG_CLAUDE_WRAPPER"
exit 0
STUB
chmod +x "$T/wbin/claude"
CLAUDE_LOG="$T/claude.log" TELEGRAM_STATE_DIR="$T/wstate" PATH="$T/wbin:$PATH" \
  bash "$ROOT/telegram/scripts/tg-claude.sh" --x 1 --continue --resume old >/dev/null
eq "wrapper: first launch keeps --continue" "$(sed -n 1p "$T/claude.log")" "--channels plugin:telegram@claude-plugins-official --x 1 --continue --resume old"
eq "wrapper: /new relaunches fresh" "$(sed -n 2p "$T/claude.log")" "--channels plugin:telegram@claude-plugins-official --x 1"
eq "wrapper: /resume gets only its session" "$(sed -n 3p "$T/claude.log")" "--channels plugin:telegram@claude-plugins-official --resume abc --x 1"
done_
