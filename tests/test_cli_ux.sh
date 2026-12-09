#!/usr/bin/env bash
# Console behaviour against a stub docker: per-command help, typos, missing option values, Docker
# down, prune's plan and dry run, --version, the no-terminal first run, devbox inside a container.
. "$(dirname "$0")/lib.sh"
echo "test_cli_ux"

mkdir -p "$T/bin" "$T/proj"; (cd "$T/proj" && git init -q && touch README.md)   # not empty: no role template
export STUB_LOG="$T/docker.log" STUB_DOWN="" STUB_CTX_HOST=""
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
[ -z "$STUB_DOWN" ] || { echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2; exit 1; }
case "$1" in
  version) echo 27.0 ;;
  context) case "$2" in
             inspect) if [ "${DOCKER_CONTEXT:-}" = default ]; then echo unix:///var/run/docker.sock
                      else echo "${STUB_CTX_HOST:-unix:///var/run/docker.sock}"; fi ;;
             show) echo anton ;;
           esac ;;
  inspect) case "$*" in *devbox.project*) echo /elsewhere ;; *State.Pid*) [ -n "${STUB_PID:-}" ] || exit 1; echo "$STUB_PID" ;; *) exit 1 ;; esac ;;
  ps) case "$*" in
        *devbox.job=1*status=exited*) echo old-job-20261030-101500 ;;
        *status=exited*)              echo sleepy ;;
      esac ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
unset CONDA_DEFAULT_ENV
cd "$T/proj" || exit 1

# `devbox` alone in its own clone: the first steps, nothing started; with a command it runs as usual.
: > "$STUB_LOG"; out="$(cd "$ROOT" && "$DEVBOX")" && ok "clone, no args: exits 0" || fail "clone, no args: exits 0"
has "clone, no args: first steps" "$out" "1. devbox on your PATH, once:  ln -s $ROOT/devbox ~/.local/bin/devbox"
has "clone, no args: how to start" "$out" "devbox up --data"
eq "clone, no args: nothing started" "$(cat "$STUB_LOG")" ""
has "first steps: Telegram, how to set it up" "$out" "6. Telegram (optional):        in @BotFather: /newbot, copy the token, turn on topics"
has "first steps: Telegram state" "$out" "Telegram now: not set up"
mkdir -p "$HOME/.claude/channels/telegram"; echo 'TELEGRAM_BOT_TOKEN=1:x' > "$HOME/.claude/channels/telegram/.env"
has "first steps: token, no pairing" "$(cd "$ROOT" && "$DEVBOX")" "Telegram now: token saved, no account paired yet"
echo '{"allowFrom": ["42"]}' > "$HOME/.claude/channels/telegram/access.json"
has "first steps: paired" "$(cd "$ROOT" && "$DEVBOX")" "Telegram now: set up, your account paired (done)"
rm -r "$HOME/.claude/channels/telegram"
out="$("$DEVBOX" tg --help)"
has "tg --help: BotFather steps" "$out" "in @BotFather: /newbot"
has "tg --help: topics" "$out" "turn on topics"
has "tg --help: settings" "$out" "TG_BOT=NAME a bot of its own for this project"
has "doctor --help: info lines" "$("$DEVBOX" doctor --help)" "sshd port for VS Code Remote-SSH"
has "clone, a command: as usual" "$(cd "$ROOT" && "$DEVBOX" help)" "devbox [-s NAME] up"

# devbox no longer builds envs (ROLE=ml's conda is the container's): --rebuild is gone.
has "--rebuild: unknown" "$("$DEVBOX" up --rebuild 2>&1 </dev/null || true)" "unknown option --rebuild"

# Help for one command, without touching Docker or starting anything.
: > "$STUB_LOG"; out="$("$DEVBOX" up --help)" && ok "up --help exits 0" || fail "up --help exits 0"
has "up --help: its line" "$out" "up [--continue|--resume ID]"
has "up --help: sample options" "$out" "--samples-seed"
eq "up --help: only up" "$(grep -c 'devbox tg' <<<"$out" || true)" 0
out="$("$DEVBOX" job --help)"
has "job --help" "$out" "job [--gpus G] -- CMD"
has "job --help: subcommands" "$out" "job logs [-f] [-n N] [ID]"
has "job --help: restart" "$out" "restart ID"
eq "--help runs nothing" "$(cat "$STUB_LOG")" ""
has "help CMD" "$("$DEVBOX" help prune)" "--dry-run"
has "help unknown CMD: all" "$("$DEVBOX" help nope)" "devbox tg setup"

# Typos and option mistakes: a short error that says what to do.
out="$("$DEVBOX" atach 2>&1)" && fail "typo exits non-zero" || ok "typo exits non-zero"
has "typo: suggestion" "$out" "did you mean: attach?"
eq "typo: no help dump" "$(wc -l <<<"$out")" 1
out="$("$DEVBOX" up --resume 2>&1 || true)"
has "missing value" "$out" "devbox: --resume needs a session ID (devbox up --help)"
eq "missing value: no bash internals" "$(grep -c 'line [0-9]' <<<"$out" || true)" 0
has "-s after the command" "$("$DEVBOX" up -s x 2>&1 || true)" "-s goes before the command: devbox -s NAME up"
has "job: unknown option" "$("$DEVBOX" job -x 2>&1 || true)" "the command goes after --"
has "mount: no folder" "$("$DEVBOX" mount 2>&1 || true)" "mount needs a folder"
# mount: says why root is needed before sudo asks, and asks once (bind + read-only in one call).
printf '#!/bin/sh\necho "sudo $*" >> "$STUB_LOG"\n' > "$T/bin/sudo"; chmod +x "$T/bin/sudo"
mkdir -p "$T/data"; : > "$STUB_LOG"
out="$("$DEVBOX" mount "$T/data" 2>&1 || true)"
has "mount: says why sudo" "$out" "needs root on this machine: sudo mount --bind (ro)"
eq "mount: one sudo" "$(grep -c '^sudo' "$STUB_LOG")" 1
has "mount: read-only by default" "$(grep '^sudo' "$STUB_LOG")" "$T/data $HOME/.devbox/mounts/proj/data ro"
has "mount: bad mode" "$("$DEVBOX" mount "$T/data" rx 2>&1 || true)" "mount SRC [rw|ro]: not 'rx'"
printf '#!/bin/sh\necho "sudo: a password is required" >&2; exit 1\n' > "$T/bin/sudo"
out="$("$DEVBOX" mount "$T/data" 2>&1)" && fail "mount: sudo refused exits non-zero" || ok "mount: sudo refused exits non-zero"
has "mount: sudo refused" "$out" "sudo mount --bind $T/data failed"
[ ! -d "$HOME/.devbox/mounts/proj/data" ] && ok "mount: refused leaves no dir" || fail "mount: refused leaves no dir"
has "umount: nothing there" "$("$DEVBOX" umount data 2>&1 || true)" "nothing mounted at /mnt/devbox/data"
# mount in a running container: the sudo script runs (mount, nsenter, mountpoint stubbed: logged, not done),
# and binds /mnt/devbox/<name> again at the folder's own path in the container's namespace.
printf '#!/bin/sh\n"$@"\n' > "$T/bin/sudo"
printf '#!/bin/sh\necho "mount $*" >> "$STUB_LOG"\n' > "$T/bin/mount"
printf '#!/bin/sh\necho "umount $*" >> "$STUB_LOG"\n' > "$T/bin/umount"
printf '#!/bin/sh\necho "nsenter $1 $2 $3" >> "$STUB_LOG"; shift 4; exec "$@"\n' > "$T/bin/nsenter"
printf '#!/bin/sh\n[ -n "${STUB_MOUNTED:-}" ] && [ "$2" = "%s" ]\n' "$HOME/.devbox/mounts/proj/data" > "$T/bin/mountpoint"
chmod +x "$T/bin/sudo" "$T/bin/mount" "$T/bin/umount" "$T/bin/nsenter" "$T/bin/mountpoint"
export STUB_PID=4242; : > "$STUB_LOG"; rm -rf "$HOME/.devbox/mounts/proj/data"
out="$("$DEVBOX" mount "$T/data" 2>&1 || true)"
has "mount: at its own path" "$out" "$T/data -> $T/data (ro)"
has "mount: in the container's namespace" "$(cat "$STUB_LOG")" "nsenter -t 4242 -m"
has "mount: binds /mnt/devbox again" "$(cat "$STUB_LOG")" "mount --bind /mnt/devbox/data $T/data"
has "mount: read-only inside too" "$(cat "$STUB_LOG")" "mount -o remount,bind,ro $T/data"
: > "$STUB_LOG"; STUB_MOUNTED=1 "$DEVBOX" umount data >/dev/null 2>&1 || true
has "umount: the bind at its path first" "$(cat "$STUB_LOG")" "nsenter -t 4242 -m"
[ ! -e "$HOME/.devbox/mounts/proj/.data.path" ] && ok "umount: forgets the path" || fail "umount: forgets the path"
echo "1111 $T/data" > "$HOME/.devbox/mounts/proj/.data.path"; mkdir -p "$HOME/.devbox/mounts/proj/data"; : > "$STUB_LOG"
STUB_MOUNTED=1 "$DEVBOX" umount data >/dev/null 2>&1 || true
eq "umount: recreated container's mounts untouched" "$(grep -c nsenter "$STUB_LOG")" 0
touch "$T/data/x"; rm -rf "$HOME/.devbox/mounts/proj/data"; : > "$STUB_LOG"
out="$("$DEVBOX" mount "$T/data" 2>&1 || true)"
has "mount: taken path stays" "$out" "isn't empty inside proj, so it stays there as it is"
has "mount: then at /mnt/devbox" "$out" "$T/data -> /mnt/devbox/data (ro)"
eq "mount: nothing bound over it" "$(grep -c "bind /mnt/devbox" "$STUB_LOG")" 0
# The same folder there already (RO_MOUNTS): /mnt/devbox/data inside is that folder, so rw goes on top.
cp "$T/bin/nsenter" "$T/nsenter.keep"
cat > "$T/bin/nsenter" <<EOF
#!/bin/bash
echo "nsenter \$1 \$2 \$3" >> "\$STUB_LOG"; shift 4; m=/mnt/devbox/data; exec "\${@/#\$m/$T/data}"
EOF
rm -rf "$HOME/.devbox/mounts/proj/data"; : > "$STUB_LOG"
out="$("$DEVBOX" mount "$T/data" rw 2>&1 || true)"
has "mount rw over ro: at its own path" "$out" "$T/data -> $T/data (rw)"
has "mount rw over ro: says so" "$out" "$T/data is mounted inside already: this rw bind goes on top"
has "mount rw over ro: bound on top" "$(cat "$STUB_LOG")" "mount --bind $T/data $T/data"
mv "$T/nsenter.keep" "$T/bin/nsenter"
printf '#!/bin/sh\necho "nsenter: cannot open /proc/4242/ns/mnt" >&2; exit 1\n' > "$T/bin/nsenter"; rm -rf "$HOME/.devbox/mounts/proj/data"
out="$("$DEVBOX" mount "$T/data" 2>&1)" && ok "mount: failing inside keeps the host bind" || fail "mount: failing inside keeps the host bind"
has "mount: says the inside step failed" "$out" "binding it at $T/data inside proj failed"
rm "$T/bin/sudo" "$T/bin/mount" "$T/bin/umount" "$T/bin/nsenter" "$T/bin/mountpoint" "$T/data/x"; unset STUB_PID

# stop/down with a name: refused, so this folder's container isn't stopped in the other's place.
: > "$STUB_LOG"
for c in stop down; do
  out="$("$DEVBOX" $c other 2>&1)" && fail "$c NAME: exits non-zero" || ok "$c NAME: exits non-zero"
  has "$c NAME: says how" "$out" "devbox -n other $c"
done
eq "stop/down NAME: docker untouched" "$(grep -c 'docker \(stop\|rm\)' "$STUB_LOG" || true)" 0

# Docker down: one line naming the problem, not its raw error and a wrong "not running".
export STUB_DOWN=1
out="$("$DEVBOX" stop 2>&1 || true)"
has "docker down: named" "$out" "devbox: docker: daemon not reachable"
eq "docker down: no wrong hint" "$(grep -c 'not running' <<<"$out" || true)" 0
eq "docker down: one line" "$(wc -l <<<"$out")" 1
eq "docker down: ls has no header" "$(grep -c CONTAINER <<<"$("$DEVBOX" ls 2>&1 || true)" || true)" 0
has "docker down: --version still works" "$("$DEVBOX" --version)" "image: can't tell"
unset STUB_DOWN

# A daemon on another machine: its bind mounts would be that machine's paths, so devbox uses the local one.
export STUB_CTX_HOST=ssh://anton
: > "$STUB_LOG"; out="$(DOCKER_CONTEXT=anton "$DEVBOX" ls 2>&1 >/dev/null)"
eq "remote context: switched, one line" "$out" "devbox: docker context anton is ssh://anton, another machine; devbox uses this machine's daemon (DOCKER_CONTEXT=default)"
grep -q '^docker ps' "$STUB_LOG" && ok "remote context: devbox goes on" || fail "remote context: devbox goes on"
out="$(DOCKER_HOST=tcp://10.0.0.5:2375 "$DEVBOX" ls 2>&1 >/dev/null)"
has "remote DOCKER_HOST: switched" "$out" "DOCKER_HOST is tcp://10.0.0.5:2375, another machine"
out="$(DOCKER_HOST=tcp://localhost:2375 "$DEVBOX" ls 2>&1 >/dev/null || true)"
eq "local tcp DOCKER_HOST: kept" "$(grep -c 'another machine' <<<"$out" || true)" 0
export STUB_CTX_HOST=""

has "--version: checkout" "$("$DEVBOX" --version)" "devbox $(git -C "$ROOT" log -1 --format=%h)"

# prune: --dry-run lists what would go and removes nothing; without a terminal it goes ahead.
: > "$STUB_LOG"; out="$("$DEVBOX" prune --dry-run --all --cache)"
has "prune plan: stopped" "$out" "stopped container sleepy"
has "prune plan: job" "$out" "finished job old-job-20261030-101500"
has "prune plan: cache" "$out" "cache volumes devbox-cache-"
eq "prune --dry-run removes nothing" "$(grep -cE '^docker (rm|rmi|volume|image prune)' "$STUB_LOG" || true)" 0
: > "$STUB_LOG"; "$DEVBOX" prune -y >/dev/null
has "prune -y removes" "$(cat "$STUB_LOG")" "docker rm sleepy"
has "prune: bad option" "$("$DEVBOX" prune --cash 2>&1 || true)" "prune [--all [--cache]] [--dry-run] [-y]"

# build: plain docker build (no BuildKit, no build secret); with GITHUB_TOKEN the release lookups run
# on the host and only "URL SHA256" goes in; without, the build looks them up itself.
: > "$STUB_LOG"; "$DEVBOX" build >/dev/null 2>&1
eq "build: no secret, no lookups" "$(grep -cE -- '--secret|_ASSET=' "$STUB_LOG" || true)" 0
printf '#!/bin/sh\necho "https://dl/$2 abc123"\n' > "$T/gr"; chmod +x "$T/gr"
cp -r "$ROOT" "$T/devbox-copy" 2>/dev/null; cp "$T/gr" "$T/devbox-copy/gh-release.sh"
: > "$STUB_LOG"; GITHUB_TOKEN=tok "$T/devbox-copy/devbox" build --build-arg NVIM_VERSION=v0.11.4 >/dev/null 2>&1
b="$(grep '^docker build' "$STUB_LOG")"
has "token: neovim resolved on the host" "$b" "NVIM_ASSET=https://dl/neovim/neovim abc123"
has "token: atuin resolved on the host" "$b" "ATUIN_ASSET=https://dl/atuinsh/atuin abc123"
eq "token: never in the build" "$(grep -c tok "$STUB_LOG" || true)" 0
eq "no BuildKit-only syntax in the Dockerfile" "$(grep -c -- '--mount' "$ROOT/Dockerfile")" 0

# Your home is never a project: no container for all of ~ (a new terminal opens there).
: > "$STUB_LOG"
for c in up attach sh; do
  has "home refused: $c" "$(cd "$HOME" && "$DEVBOX" $c 2>&1 </dev/null || true)" "$HOME is not a project folder: cd to the project first"
done
eq "home refused: nothing started" "$(grep -c '^docker run' "$STUB_LOG" || true)" 0

# Inside a devbox container (DEVBOX_PROJECT set): every command but help and version refuses.
: > "$STUB_LOG"
for c in up attach doctor "-n x attach"; do
  has "in a container: $c refused" "$(DEVBOX_PROJECT=/p "$DEVBOX" $c 2>&1 </dev/null || true)" "inside the devbox container of /p; devbox runs on the host"
done
eq "in a container: docker never called" "$(wc -l < "$STUB_LOG" | tr -d ' ')" 0
has "in a container: help works" "$(DEVBOX_PROJECT=/p "$DEVBOX" help)" "devbox"
has "in a container: --version works" "$(DEVBOX_PROJECT=/p "$DEVBOX" --version)" "devbox $(git -C "$ROOT" log -1 --format=%h)"

# First `up` with no terminal and no settings: says it uses the defaults.
out="$("$DEVBOX" up 2>&1 </dev/null || true)"
has "no settings: note" "$out" "no settings yet (no terminal for the menus)"
done_
