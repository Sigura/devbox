#!/usr/bin/env bash
# Naming, ownership guard and fleet commands against a stub `docker` (no daemon needed).
. "$(dirname "$0")/lib.sh"
echo "test_fleet"

# Two fake containers: "alpha" (running, current image) and "beta-exp" (exited, old image).
mkdir -p "$T/bin" "$T/alpha" "$T/beta"; (cd "$T/alpha" && git init -q); (cd "$T/beta" && git init -q)
export STUB_LOG="$T/docker.log" STUB_ALPHA="$T/alpha" STUB_BETA="$T/beta" STUB_OWNER_ALPHA="$T/alpha"
cat > "$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >> "$STUB_LOG"
declare -A PROJ=([alpha]="$STUB_OWNER_ALPHA" [beta-exp]="$STUB_BETA" [postgres]="")
declare -A SESS=([alpha]="" [beta-exp]=exp [postgres]="")
declare -A RUN=([alpha]=true [beta-exp]=false [postgres]=true)
declare -A IMG=([alpha]=sha:new [beta-exp]=sha:old [postgres]=sha:pg)
last="${*: -1}"
# STUB_GHOST=FILE holding N: alpha's first process is gone, so each docker exec fails as runc does;
# N of them later docker has recorded the exit (N=-1: never).
ghost=""
if [ -n "${STUB_GHOST:-}" ]; then
  n="$(cat "$STUB_GHOST")"
  if [ "$n" = 0 ]; then RUN[alpha]=false; else ghost=1; fi
fi
case "$1" in
  exec)
    [ -n "$ghost" ] && [[ " $* " == *" alpha "* ]] || exit 0
    [ "$n" -lt 0 ] || echo $((n - 1)) > "$STUB_GHOST"
    echo "OCI runtime exec failed: exec failed: unable to start container process: error executing setns process: exit status 1; runc init error(s): nsexec-1[2571688]: failed to open /proc/15654/ns/ipc: No such file or directory"
    exit 126 ;;
  image) [[ $* == *devbox.base* ]] || echo sha:new ;;
  inspect)
    [ -n "${PROJ[$last]+x}" ] || exit 1
    [ "$2" = -f ] || exit 0
    case "$3" in
      *'"devbox.project"'*) echo "${PROJ[$last]}" ;;
      *'"devbox.session"'*) echo "${SESS[$last]}" ;;
      *'"devbox.conf"'*) echo "${STUB_CONF_SUM:-}" ;;
      *'"devbox"'*) [ "$last" = postgres ] || echo 1 ;;
      *State.Running*) echo "${RUN[$last]}" ;;
      *State.Status*) [ "${RUN[$last]}" = true ] && echo running || echo exited ;;
      *State.ExitCode*) echo "exit code 137" ;;
      *'{{.Image}}'*) echo "${IMG[$last]}" ;;
    esac ;;
  ps)
    if [[ $* == *status=exited* ]]; then [[ $* == *devbox.project=* && $* != *"devbox.project=$STUB_BETA "* ]] || echo beta-exp
    elif [[ $* == *ancestor* || $* == *devbox.tg=1* ]]; then :
    elif [[ $* == *devbox.project=* ]]; then
      p="$*"; p="${p##*devbox.project=}"; for n in "${!PROJ[@]}"; do [ "${PROJ[$n]}" != "${p%% *}" ] || echo "$n"; done
    elif [[ $* == *" -a "* ]]; then printf '%s\n' alpha beta-exp
    else echo alpha; fi ;;
  volume) [ "$2" != ls ] || [[ $* != *"devbox.project=$STUB_ALPHA"* ]] || echo devbox-conda-alpha-1234 ;;
  images) [[ $* == *'{{.Tag}}' ]] && printf '%s\n' latest 20261029-1200 20261020-0900 20261001-0800 ;;
esac
exit 0
EOF
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
# The stub's containers carry no conda: these projects have none (ROLE=ml's conda: test_conda.sh).
echo ROLE=none > "$T/alpha/.devbox.conf"; echo ROLE=none > "$T/beta/.devbox.conf"

cd "$T/alpha" || exit 1
eq "name = project folder" "$("$DEVBOX" config | sed -n 's/^declare -- NAME="\(.*\)"/\1/p')" alpha
eq "name with session" "$("$DEVBOX" -s exp config | sed -n 's/^declare -- NAME="\(.*\)"/\1/p')" alpha-exp

out="$("$DEVBOX" ls)"
has "ls current" "$out" "alpha"; has "ls outdated" "$(grep beta-exp <<<"$out")" "OUTDATED"

cd /
eq "-n resolves project" "$("$DEVBOX" -n beta-exp config | sed -n 's/^declare -- PROJECT="\(.*\)"/\1/p')" "$T/beta"
has "-n rejects non-devbox" "$("$DEVBOX" -n postgres attach 2>&1 || true)" "not a devbox container"

: > "$STUB_LOG"; "$DEVBOX" stop --all >/dev/null
eq "stop --all" "$(grep -c '^docker stop' "$STUB_LOG")" 2
: > "$STUB_LOG"; "$DEVBOX" restart --all >/dev/null 2>&1 || true
eq "restart --all only running" "$(grep '^docker rm -f' "$STUB_LOG")" "docker rm -f alpha"

# A clone elsewhere with the same folder name must not touch alpha's container.
mkdir -p "$T/other/alpha"; (cd "$T/other/alpha" && git init -q)
: > "$STUB_LOG"; out="$(cd "$T/other/alpha" && "$DEVBOX" down 2>&1 || true)"
has "guard: other clone" "$out" "belongs to $T/alpha"
eq "guard: nothing removed" "$(grep -c '^docker rm' "$STUB_LOG" || true)" 0

# prune and clean: this project's containers; --all every project's and what they share (images, network).
: > "$STUB_LOG"; out="$(cd "$T/alpha" && "$DEVBOX" prune -y)"
eq "prune: other project's stopped kept" "$(grep -c '^docker rm' "$STUB_LOG" || true)" 0
: > "$STUB_LOG"; out="$(cd "$T/beta" && "$DEVBOX" prune -y)"
has "prune: project's stopped" "$out" "removed stopped beta-exp"
eq "prune: images only with --all" "$(grep -c '^docker rmi' "$STUB_LOG" || true)" 0
has "prune --cache needs --all" "$("$DEVBOX" prune --cache 2>&1 || true)" "devbox prune --all --cache"
: > "$STUB_LOG"; out="$(cd "$T/alpha" && "$DEVBOX" clean -y)"
eq "clean: project's containers" "$(grep '^docker rm -f' "$STUB_LOG")" "docker rm -f alpha"
eq "clean: images only with --all" "$(grep -cE '^docker (rmi|network rm)' "$STUB_LOG" || true)" 0

mkdir -p "$HOME/.devbox/mounts/ghost" "$HOME/.devbox/mounts/alpha"
: > "$STUB_LOG"; out="$("$DEVBOX" prune --all)"
has "prune stopped" "$out" "removed stopped beta-exp"
has "prune old tag" "$out" "devbox-claude:20261001-0800"
eq "prune keeps 2 newest" "$(grep -c '^docker rmi' "$STUB_LOG")" 1
[ ! -d "$HOME/.devbox/mounts/ghost" ] && ok "prune stale mount dir" || fail "prune stale mount dir"
[ -d "$HOME/.devbox/mounts/alpha" ] && ok "prune keeps live mount dir" || fail "prune keeps live mount dir"

# clean --all: lists everything, removes nothing on --dry-run; then every container (running too) and every tag.
: > "$STUB_LOG"; out="$("$DEVBOX" clean --all --dry-run)"
has "clean plan: running" "$out" "container alpha (running)"
has "clean plan: image" "$out" "image devbox-claude:latest"
eq "clean --dry-run removes nothing" "$(grep -cE '^docker (rm|rmi|network rm)' "$STUB_LOG" || true)" 0
: > "$STUB_LOG"; out="$("$DEVBOX" clean --all -y)"
eq "clean removes each container once" "$(grep -c '^docker rm -f' "$STUB_LOG")" 2
has "clean removes running" "$(cat "$STUB_LOG")" "docker rm -f alpha"
eq "clean removes every tag" "$(grep -c '^docker rmi devbox-claude:' "$STUB_LOG")" 4
has "clean removes network" "$(cat "$STUB_LOG")" "docker network rm devbox-net"
eq "clean keeps volumes" "$(grep -c '^docker volume rm' "$STUB_LOG" || true)" 0
has "clean --dry-run --all" "$("$DEVBOX" clean --dry-run --all)" "container beta-exp"
has "clean: bad option" "$("$DEVBOX" clean --force 2>&1 || true)" "clean [--all] [--dry-run] [-y]"

# A ghost: docker calls alpha running, but its first process is gone and no docker exec enters it.
# attach, sh and up wait for docker to record the exit and start it; one that stays is made again.
export STUB_GHOST="$T/ghost" DEVBOX_GHOST_WAIT=3
echo 2 > "$STUB_GHOST"; : > "$STUB_LOG"; out="$(cd "$T/alpha" && "$DEVBOX" attach 2>&1 </dev/null || true)"
has "ghost: attach says so" "$out" "docker calls alpha running, but its processes are gone"
has "ghost: exit recorded, started" "$out" "alpha stopped (exit code 137): starting it again"
grep -q '^docker start alpha' "$STUB_LOG" && ok "ghost: docker start" || fail "ghost: docker start"
eq "ghost: not made again for that when docker records the exit" "$(grep -c 'docker still calls' <<<"$out" || true)" 0
eq "ghost: runc's error not repeated" "$(grep -c 'OCI runtime' <<<"$out" || true)" 1
has "ghost: then attached" "$(cat "$STUB_LOG")" "docker exec -u $(id -u):$(id -g) -it alpha tmux attach -t claude"
echo -1 > "$STUB_GHOST"; : > "$STUB_LOG"; out="$(cd "$T/alpha" && "$DEVBOX" sh 2>&1 </dev/null || true)"
has "ghost: one that stays is made again" "$out" "docker still calls alpha running: making it again (Claude continues)"
eq "ghost: removed" "$(grep '^docker rm -f' "$STUB_LOG")" "docker rm -f alpha"
echo -1 > "$STUB_GHOST"; has "ghost: doctor" "$(cd "$T/alpha" && "$DEVBOX" doctor 2>&1 </dev/null || true)" "FAIL alpha: docker calls it running, but its processes are gone"
unset STUB_GHOST DEVBOX_GHOST_WAIT
: > "$STUB_LOG"; out="$(cd "$T/alpha" && "$DEVBOX" attach 2>&1 </dev/null || true)"
eq "no ghost: a running box is left alone" "$(grep -cE '^docker (rm|start|run)' "$STUB_LOG" || true)" 0

# up fixes what it can itself: an image older than the checkout is built again; a stopped container on
# an older image is made again (Claude continues); attach starts a stopped container first.
: > "$STUB_LOG"; out="$(cd "$T/beta" && "$DEVBOX" -s exp up 2>&1 </dev/null || true)"
has "up: old image rebuilt" "$out" "building it again first"
grep -q '^docker build' "$STUB_LOG" && ok "up: docker build ran" || fail "up: docker build ran"
has "up: stopped box on old image remade" "$out" "beta-exp was made with an older image: making it again"
grep -q '^docker rm -f beta-exp' "$STUB_LOG" && ok "up: old box removed" || fail "up: old box removed"
: > "$STUB_LOG"; out="$(cd "$T/beta" && "$DEVBOX" -s exp attach 2>&1 </dev/null || true)"
has "attach: starts a stopped box" "$out" "beta-exp is not running; starting it"
# as you, not the image's root: root can't write ~/.claude (EACCES) or see your tmux socket
has "attach: tmux as your uid" "$(cat "$STUB_LOG")" "docker exec -u $(id -u):$(id -g) -it beta-exp tmux attach -t claude"
: > "$STUB_LOG"; out="$(cd "$T/beta" && "$DEVBOX" -s exp install espeak-ng sox 2>&1 </dev/null || true)"
# root alone gets EACCES on apt's _apt-owned partial dirs: the container drops DAC_OVERRIDE/FOWNER
has "install: apt as privileged root" "$(cat "$STUB_LOG")" "docker exec --privileged -u root -e DEBIAN_FRONTEND=noninteractive beta-exp sh -c"
has "install: packages passed" "$(grep 'apt-get install' "$STUB_LOG")" "sh espeak-ng sox"

# sh, run and install start a stopped container without the agent: the hold file session.sh waits on.
# attach and up remove it; restart keeps it (the agent starts again only if it ran).
hold="$T/beta/.devbox/agent-hold-beta-exp"; rm -f "$hold"
hout="$(cd "$T/beta" && "$DEVBOX" -s exp attach 2>&1 </dev/null || true)"
[ ! -e "$hold" ] && ok "attach: starts a stopped box with the agent" || fail "attach: starts a stopped box with the agent"
hout="$(cd "$T/beta" && "$DEVBOX" -s exp sh -c true 2>&1 </dev/null || true)"
[ -e "$hold" ] && ok "sh: starts a stopped box without the agent" || fail "sh: starts a stopped box without the agent"
has "sh: says how to start the agent" "$hout" "beta-exp runs without claude (started for sh, run or install): devbox -s exp attach or up starts it"
(cd "$T/beta" && "$DEVBOX" -s exp restart >/dev/null 2>&1 </dev/null || true)
[ -e "$hold" ] && ok "restart: keeps a box without the agent so" || fail "restart: keeps a box without the agent so"
(cd "$T/beta" && "$DEVBOX" -s exp up >/dev/null 2>&1 </dev/null || true)
[ ! -e "$hold" ] && ok "up: starts the agent" || fail "up: starts the agent"
(cd "$T/beta" && "$DEVBOX" -s exp run -- true >/dev/null 2>&1 </dev/null || true); [ -e "$hold" ] || fail "run: starts a stopped box without the agent"
(cd "$T/beta" && "$DEVBOX" -s exp attach >/dev/null 2>&1 </dev/null || true)
[ ! -e "$hold" ] && ok "attach: starts the agent" || fail "attach: starts the agent"
# session.sh's window 0 waits while the file is there (the container's hostname is its name)
eval "$(grep '^hold_wait()' "$ROOT/session.sh")"
mkdir -p "$T/hp/.devbox"; : > "$T/hp/.devbox/agent-hold-$(hostname)"
w="$(DEVBOX_PROJECT="$T/hp" hold_wait)"
(sleep 1.5; rm "$T/hp/.devbox/agent-hold-$(hostname)") & s=$SECONDS
has "session: says why no agent" "$(bash -c "$w echo started")" "started without the agent"
[ $((SECONDS - s)) -ge 1 ] && ok "session: waits for the hold file to go" || fail "session: waits for the hold file to go"
eq "session: no hold file, no wait" "$(bash -c "$w echo started")" started
has "install: says it doesn't last" "$out" "until it is made again"
has "install: needs a package" "$(cd "$T/beta" && "$DEVBOX" -s exp install 2>&1 </dev/null || true)" "install [--keep] PKG..."
has "install: points to --keep" "$out" "lasting: devbox install --keep, or APT_PACKAGES in .devbox.conf"
eq "install: not kept by default" "$(grep -c APT_PACKAGES "$T/beta/.devbox.conf" || true)" 0
: > "$STUB_LOG"; out="$(cd "$T/beta" && "$DEVBOX" -s exp install --keep espeak-ng sox 2>&1 </dev/null || true)"
has "install --keep: installs now" "$(grep 'apt-get install' "$STUB_LOG")" "sh espeak-ng sox"
eq "install --keep: kept in .devbox.conf" "$(grep '^APT_PACKAGES=' "$T/beta/.devbox.conf")" "APT_PACKAGES=( espeak-ng sox )"
has "install --keep: says when it lands" "$out" "the next up/restart builds them into the project's image"
(cd "$T/beta" && "$DEVBOX" -s exp install --keep sox >/dev/null 2>&1 </dev/null || true)
eq "install --keep: no duplicates" "$(grep '^APT_PACKAGES=' "$T/beta/.devbox.conf")" "APT_PACKAGES=( espeak-ng sox )"
has "install: bad name refused" "$(cd "$T/beta" && "$DEVBOX" -s exp install 'x;rm' 2>&1 </dev/null || true)" "isn't an apt package name"
echo OFFLINE=on >> "$T/beta/.devbox.conf"
: > "$STUB_LOG"; out="$(cd "$T/beta" && "$DEVBOX" -s exp install --keep ffmpeg 2>&1 </dev/null)" || fail "install --keep offline: $out"
eq "install --keep offline: no apt" "$(grep -c 'apt-get' "$STUB_LOG" || true)" 0
eq "install --keep offline: kept" "$(grep '^APT_PACKAGES=' "$T/beta/.devbox.conf")" "APT_PACKAGES=( espeak-ng sox ffmpeg )"
has "install --keep offline: says when it lands" "$out" "warning: offline: ffmpeg not installed now, only added to APT_PACKAGES"
has "install offline: stops, points to --keep" "$(cd "$T/beta" && "$DEVBOX" -s exp install jq 2>&1 </dev/null || true)" "offline: apt needs the network; devbox install --keep jq"
sed -i '/^OFFLINE=/d' "$T/beta/.devbox.conf"
sed -i '/^APT_PACKAGES=/d' "$T/beta/.devbox.conf"
: > "$STUB_LOG"; out="$("$DEVBOX" -n alpha up 2>&1 </dev/null || true)"
eq "up: a running box is not remade" "$(grep -c '^docker rm' "$STUB_LOG" || true)" 0
has "up: settings changed since a running box was made" "$out" "the settings changed since alpha was made: devbox restart applies them"
sum() { local f; for f in "$HOME/.config/devbox/default.conf" "$1/.devbox.conf"; do [ ! -f "$f" ] || cat "$f"; done | cksum; }
out="$(STUB_CONF_SUM="$(sum "$T/alpha")" "$DEVBOX" -n alpha up 2>&1 </dev/null || true)"
eq "up: same settings, no notice" "$(grep -c 'settings changed' <<<"$out" || true)" 0

# A new container: .devbox.conf (made if missing) is read-only inside, and its settings are labelled.
mkdir -p "$T/gamma"; (cd "$T/gamma" && git init -q)
: > "$STUB_LOG"; (cd "$T/gamma" && "$DEVBOX" up >/dev/null 2>&1 </dev/null || true)
run="$(grep '^docker run -d --name gamma ' "$STUB_LOG")"
[ -f "$T/gamma/.devbox.conf" ] && ok "up: .devbox.conf made before the mount" || fail "up: .devbox.conf made before the mount"
has "up: .devbox.conf read-only" "$run" "-v $T/gamma/.devbox.conf:$T/gamma/.devbox.conf:ro"
has "up: settings labelled" "$run" "--label devbox.conf=$(sum "$T/gamma")"
# Live mounts (devbox mount) whose host bind is there: the new container has them at their own path, with their mode.
lm="$HOME/.devbox/mounts/gamma"; mkdir -p "$T/lro" "$T/lrw" "$T/lgone" "$T/mbin" "$lm"
echo "ro $T/lro" > "$lm/.lro.mount"; echo "rw $T/lrw" > "$lm/.lrw.mount"; echo "ro $T/lgone" > "$lm/.lgone.mount"
printf '#!/bin/sh\ncase "$2" in */lro|*/lrw) exit 0 ;; esac; exit 1\n' > "$T/mbin/mountpoint"; chmod +x "$T/mbin/mountpoint"
: > "$STUB_LOG"; (cd "$T/gamma" && PATH="$T/mbin:$PATH" "$DEVBOX" up >/dev/null 2>&1 </dev/null || true)
run="$(grep '^docker run -d --name gamma ' "$STUB_LOG")"
has "up: a live mount at its own path, read-only" "$run" "-v $T/lro:$T/lro:ro "
has "up: a live rw mount at its own path" "$run" "-v $T/lrw:$T/lrw "
eq "up: a live mount whose host bind is gone left out" "$(grep -c -- "-v $T/lgone" <<<"$run" || true)" 0
rm -rf "$lm" "$T/mbin"

# reset: this project's containers (by label), conda volume, settings, logs and samples; nothing else.
cd "$T/alpha" || exit 1
mkdir -p .devbox/logs inputs/samples/d "$HOME/.config/devbox"
touch .devbox.conf "$HOME/.config/devbox/default.conf"
: > "$STUB_LOG"; out="$("$DEVBOX" reset --dry-run)"
has "reset plan: container" "$out" "container alpha (running)"
has "reset plan: volume" "$out" "volume devbox-conda-alpha-1234"
has "reset plan: settings" "$out" "$T/alpha/.devbox.conf"
eq "reset plan: other projects' containers left out" "$(grep -c beta-exp <<<"$out" || true)" 0
eq "reset plan: machine left out" "$(grep -c 'default.conf' <<<"$out" || true)" 0
eq "reset --dry-run removes nothing" "$(grep -cE '^docker (rm|volume rm)' "$STUB_LOG" || true)" 0
: > "$STUB_LOG"; "$DEVBOX" reset -y >/dev/null
eq "reset removes only this project's container" "$(grep '^docker rm -f' "$STUB_LOG")" "docker rm -f alpha"
eq "reset removes the conda volume" "$(grep '^docker volume rm' "$STUB_LOG")" "docker volume rm devbox-conda-alpha-1234"
eq "reset removes the files" "$(ls -A | paste -sd' ' -)" ".git inputs"
[ -f "$HOME/.config/devbox/default.conf" ] && ok "reset keeps default.conf" || fail "reset keeps default.conf"
has "reset --machine plan" "$("$DEVBOX" reset --machine --dry-run)" "  ~/.config/devbox/default.conf"
has "reset: bad option" "$("$DEVBOX" reset --force 2>&1 || true)" "reset [--machine] [--dry-run] [-y]"
has "reset refuses ~" "$(cd "$HOME" && "$DEVBOX" reset -y 2>&1 || true)" "is not a project folder"
# plugin: claude plugin on the host, then a restart of the running container; none for a listing.
cd "$T/alpha" || exit 1
printf '#!/bin/sh\n[ "$*" = "auth token" ] && echo tok123\n' > "$T/bin/gh"; chmod +x "$T/bin/gh"
: > "$STUB_LOG"; "$DEVBOX" plugin marketplace add git@github.com:o/r.git >/dev/null 2>&1 || true
run="$(grep '^docker run' "$STUB_LOG")"
has "plugin: claude plugin in a one-off container" "$run" "claude plugin marketplace add git@github.com:o/r.git"
has "plugin: the project's own Claude config" "$run" "-v $T/alpha/.devbox/claude-plugins:$T/alpha/.devbox/claude-plugins "
eq "plugin: not ~/.claude" "$(grep -c -- "-v $HOME/.claude:" <<<"$run" || true)" 0
has "plugin: ssh GitHub sources over https" "$run" "GIT_CONFIG_VALUE_0=git@github.com:"
eq "plugin: the token by name, not on the command line" "$(grep -c tok123 "$STUB_LOG" || true)" 0
has "plugin: restarts the running container" "$(cat "$STUB_LOG")" "docker rm -f alpha"
: > "$STUB_LOG"; "$DEVBOX" plugin marketplace list >/dev/null 2>&1 || true
eq "plugin list: no restart" "$(grep -c '^docker rm' "$STUB_LOG" || true)" 0
: > "$STUB_LOG"; "$DEVBOX" plugin --global install tg@m >/dev/null 2>&1 || true
run="$(grep '^docker run' "$STUB_LOG")"
has "plugin --global: ~/.claude writable there" "$run" "-v $HOME/.claude:$HOME/.claude "
has "plugin --global: the flag not passed on" "$run" "claude plugin install tg@m"
rm "$T/bin/gh"

# After a pull: upgrade updates the Telegram files first; a notice until then; the commit a container came from.
cd "$T/alpha" || exit 1
mkdir -p "$HOME/.claude/scripts/telegram-patch"
printf '#!/bin/sh\nexit 1\n' > "$HOME/.claude/scripts/tg-patch.sh"
has "notice: what is behind" "$("$DEVBOX" attach 2>&1 </dev/null || true)" "behind this checkout (image, Telegram patch): devbox upgrade"
: > "$STUB_LOG"; out="$("$DEVBOX" upgrade -y 2>&1 </dev/null || true)"
eq "upgrade: removes old devbox tags only" "$(grep '^docker rmi' "$STUB_LOG")" "docker rmi devbox-claude:20261001-0800"
cmp -s "$ROOT/telegram/scripts/telegram-patch/ours.ts" "$HOME/.claude/scripts/telegram-patch/ours.ts" \
  && cmp -s "$ROOT/telegram/scripts/telegram-patch/chat-core.ts" "$HOME/.claude/scripts/telegram-patch/chat-core.ts" \
  && cmp -s "$ROOT/telegram/scripts/telegram-patch/opencode.ts" "$HOME/.claude/scripts/telegram-patch/opencode.ts" \
  && ok "upgrade: new patch copied" || fail "upgrade: new patch copied"
has "upgrade: says when the patch fails" "$out" "the Telegram patch didn't apply: devbox tg setup"
rm -rf "$HOME/.claude/scripts"
eq "notice: no Telegram part without Telegram" "$("$DEVBOX" attach 2>&1 </dev/null | grep -c 'Telegram patch' || true)" 0
done_
