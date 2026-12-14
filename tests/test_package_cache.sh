#!/usr/bin/env bash
# PACKAGE_CACHE and OFFLINE: the folder in the containers (writable for Claude, read-only for jobs, its
# docker/ read-only for all), the tools' env vars, the image saved after a build and loaded instead of one,
# offline by setting and by probe, devbox cache, and conda.sh's installer and offline path. Stub docker.
. "$(dirname "$0")/lib.sh"
echo "test_package_cache"

mkdir -p "$T/bin" "$HOME/.config/devbox"
export STUB_LOG="$T/docker.log" STUB_IMG="$T/image" STUB_VOLS="$T/vols"   # STUB_IMG: the image's devbox.inputs, when there is one
mkdir -p "$STUB_VOLS"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") [ -f "$STUB_IMG" ] || exit 1; [[ ${*: -1} != devbox-claude-*:* ]] || exit 1   # a project's image: never there
    case "$*" in *devbox.inputs*) cat "$STUB_IMG" ;; *'{{.Id}}'*) echo sha:base ;; esac ;;
  "build "*) for x in "$@"; do [[ $x != devbox.inputs=* ]] || echo "${x#devbox.inputs=}" > "$STUB_IMG"; done ;;
  "save -o") echo "tar of $4" > "$3" ;;
  "load -i") echo "${STUB_LOADS:-loaded}" > "$STUB_IMG" ;;
  "inspect "*) exit 1 ;;
  "images "*) [ -z "${STUB_DERIVED:-}" ] || echo "$STUB_DERIVED" ;;
  "volume inspect") [ -e "$STUB_VOLS/$3" ] || exit 1 ;;
  "volume create") touch "$STUB_VOLS/${*: -1}" ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
C="$T/cache"; mkdir -p "$C"
conf() { printf '%s\n' GPUS=none ROLE=none GH_PR=off "$@" > "$HOME/.config/devbox/default.conf"; }
mkdir -p "$T/p"; cd "$T/p" || exit 1; git init -q; touch README.md
run_line() { grep -- "--name p " "$STUB_LOG" | tail -1; }
job_line() { grep -- '--label devbox.job=1' "$STUB_LOG" | tail -1; }
inputs="$(cd "$ROOT" && bash -c '. lib/fleet.sh; DEVBOX_DIR=$PWD; image_inputs')"
echo "$inputs" > "$STUB_IMG"

# No PACKAGE_CACHE: as before.
conf ""
: > "$STUB_LOG"; "$DEVBOX" up -y </dev/null >/dev/null 2>&1 || fail "up without a cache"
has "no cache: conda's packages on the cache volume" "$(run_line)" "-e CONDA_PKGS_DIRS=$HOME/.cache/conda/pkgs "
eq "no cache: no offline" "$(run_line | grep -c DEVBOX_OFFLINE || true)" 0
u="$(id -un)"
has "CACHE_SCOPE=user: the user's cache volume" "$(run_line)" "-v devbox-cache-$u:$HOME/.cache "
has "CACHE_SCOPE=user: the user's IDE volume" "$(run_line)" "-v devbox-vscode-$u:$HOME/.vscode-server "

# CACHE_SCOPE=project: the project's own volumes, labelled so devbox reset removes them.
conf "" CACHE_SCOPE=project
: > "$STUB_LOG"; "$DEVBOX" up -y </dev/null >/dev/null 2>&1 || fail "up with CACHE_SCOPE=project"
pv="p-$(printf '%s' "$PWD" | sha256sum | cut -c1-8)"
has "CACHE_SCOPE=project: the project's cache volume" "$(run_line)" "-v devbox-cache-$pv:$HOME/.cache "
has "CACHE_SCOPE=project: the project's cursor volume" "$(run_line)" "-v devbox-cursor-$pv:$HOME/.cursor-server "
has "CACHE_SCOPE=project: made with the project's label" "$(grep 'volume create' "$STUB_LOG")" "--label devbox.project=$PWD devbox-cache-$pv"
eq "CACHE_SCOPE=project: no shared cache volume" "$(run_line | grep -c "devbox-cache-$u:" || true)" 0
has "CACHE_SCOPE: checked" "$(conf CACHE_SCOPE=team; "$DEVBOX" config 2>&1 || true)" "CACHE_SCOPE must be user or project"
conf ""
# Offline without a cache: the image at hand stays, nothing is built, the container is marked; none: stops.
conf "" OFFLINE=on
echo older > "$STUB_IMG"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "offline, no cache, older image: $out"
has "offline, no cache: older image stays, said" "$out" "warning: offline: devbox-claude:latest was built from older files"
eq "offline, no cache: nothing built" "$(grep -c '^docker build' "$STUB_LOG" || true)" 0
has "offline, no cache: container marked" "$(run_line)" "--label devbox.offline=1 "
has "offline, no cache: said, and how it heals" "$out" "the first devbox up or restart with the network makes it again"
for v in DEVBOX_OFFLINE=1 CONDA_OFFLINE=1 PIP_NO_INDEX=1 npm_config_offline=true; do
  has "offline, no cache: $v" "$(run_line)" "-e $v "
done
eq "offline, no cache: no wheels folder" "$(run_line | grep -c PIP_FIND_LINKS || true)" 0
"$DEVBOX" down >/dev/null 2>&1 || true
rm -f "$STUB_IMG"
out="$("$DEVBOX" up </dev/null 2>&1)" && fail "offline, no cache, no image: started anyway" || ok "offline, no cache, no image: stops"
has "offline, no cache, no image: why" "$out" "offline, and no image devbox-claude:latest: devbox build needs the network once"
out="$("$DEVBOX" upgrade -y </dev/null 2>&1)" && fail "upgrade offline: ran" || ok "upgrade offline: stops"
has "upgrade offline: why" "$out" "upgrade builds the new image and needs the network"
echo "$inputs" > "$STUB_IMG"
: > "$STUB_LOG"; out="$("$DEVBOX" up --no-cache </dev/null 2>&1)" || fail "--no-cache offline: $out"
has "--no-cache offline: skipped, said" "$out" "warning: offline: --no-cache skipped, it needs the network"
eq "--no-cache offline: nothing built" "$(grep -c '^docker build' "$STUB_LOG" || true)" 0
"$DEVBOX" down >/dev/null 2>&1 || true
conf "" OFFLINE=on LLM_URL=http://nosuchllmhost:8000/v1
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "LLM_URL offline, unresolved: $out"
has "LLM_URL offline, unresolved: said" "$out" "warning: offline: LLM_URL: can't resolve nosuchllmhost"
"$DEVBOX" down >/dev/null 2>&1 || true
conf "" OFFLINE=off
: > "$STUB_LOG"; "$DEVBOX" up </dev/null >/dev/null 2>&1 || fail "online, no cache"
eq "online: not marked" "$(run_line | grep -c devbox.offline || true)" 0
"$DEVBOX" down >/dev/null 2>&1 || true

# Claude's container: the folder writable, its docker/ read-only, each tool's cache in it.
conf "PACKAGE_CACHE=$C" "OFFLINE=off"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up with a cache: $out"
l="$(run_line)"
has "Claude: the folder, writable" "$l" "-v $C:$C "
has "Claude: its images read-only" "$l" "-v $C/docker:$C/docker:ro "
for v in "CONDA_PKGS_DIRS=$C/conda/pkgs" "PIP_CACHE_DIR=$C/pip/cache" "UV_CACHE_DIR=$C/uv" "pnpm_config_store_dir=$C/pnpm" \
         "npm_config_cache=$C/npm" "COREPACK_HOME=$C/corepack" "BUN_INSTALL_CACHE_DIR=$C/bun" "DEVBOX_PACKAGE_CACHE=$C"; do
  has "Claude: $v" "$l" "-e $v "
done
eq "Claude: conda's packages only there" "$(grep -o 'CONDA_PKGS_DIRS=' <<<"$l" | wc -l)" 1
[ -d "$C/conda/pkgs" ] && [ -d "$C/pip/wheels" ] && [ -d "$C/docker" ] && ok "folders made" || fail "folders made"
eq "OFFLINE=off: not offline" "$(grep -c DEVBOX_OFFLINE <<<"$l" || true)" 0
for v in CONDA_USE_INDEX_CACHE=true npm_config_prefer_offline=true pnpm_config_prefer_offline=true; do
  has "the cache first: $v" "$l" "-e $v "
done
eq "the cache first: no --no-cache" "$(grep -c DEVBOX_NO_CACHE <<<"$l" || true)" 0
"$DEVBOX" down >/dev/null 2>&1 || true
# --no-cache: indexes fetched again, the cache renewed; the image built afresh and saved.
: > "$STUB_LOG"; out="$("$DEVBOX" up --no-cache </dev/null 2>&1)" || fail "up --no-cache: $out"
l="$(run_line)"
for v in DEVBOX_NO_CACHE=1 CONDA_LOCAL_REPODATA_TTL=0 UV_REFRESH=1 npm_config_prefer_online=true; do
  has "--no-cache: $v" "$l" "-e $v "
done
eq "--no-cache: the cache not first" "$(grep -c prefer_offline <<<"$l" || true)" 0
has "--no-cache: built without Docker's cache" "$(grep '^docker build' "$STUB_LOG")" " --no-cache $ROOT"
eq "--no-cache: built once" "$(grep -c '^docker build' "$STUB_LOG")" 1
[ -f "$C/docker/devbox-claude-$inputs.tar" ] && ok "--no-cache: the image saved" || fail "--no-cache: the image saved: $(ls "$C/docker")"
"$DEVBOX" down >/dev/null 2>&1 || true
# Online with a cache, an image older than the checkout: it runs, nothing is built.
echo 0000000000000000 > "$STUB_IMG"; rm -f "$C/docker"/devbox-claude-*.tar
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up, older image: $out"
eq "older image, cache: not built" "$(grep -c '^docker build' "$STUB_LOG" || true)" 0
has "older image, cache: said, and how to build" "$out" "devbox-claude:latest was built from older files than $ROOT has, and stays; devbox up --no-cache builds the new one"
"$DEVBOX" down >/dev/null 2>&1 || true
echo "$inputs" > "$STUB_IMG"

# A job: read-only, the tools' own places.
: > "$STUB_LOG"; "$DEVBOX" job -- true >/dev/null 2>&1 || fail "job with a cache"
l="$(job_line)"
has "job: read-only" "$l" "-v $C:$C:ro "
has "job: conda's packages on the cache volume" "$l" "-e CONDA_PKGS_DIRS=$HOME/.cache/conda/pkgs "
eq "job: no tool caches in it" "$(grep -c 'UV_CACHE_DIR' <<<"$l" || true)" 0

# OFFLINE=on: the tools told so, in Claude's container and in jobs.
conf "PACKAGE_CACHE=$C" "OFFLINE=on"
: > "$STUB_LOG"; "$DEVBOX" up </dev/null >/dev/null 2>&1 || fail "up offline"
l="$(run_line)"
for v in DEVBOX_OFFLINE=1 CONDA_OFFLINE=1 UV_OFFLINE=1 PIP_NO_INDEX=1 "PIP_FIND_LINKS=$C/pip/wheels" pnpm_config_offline=true \
         npm_config_offline=true COREPACK_ENABLE_NETWORK=0; do
  has "offline: $v" "$l" "-e $v"
done
: > "$STUB_LOG"; "$DEVBOX" job -- true >/dev/null 2>&1 || fail "job offline"
has "offline: jobs too" "$(job_line)" "-e PIP_FIND_LINKS=$C/pip/wheels"

# OFFLINE=auto: by whether the probe answers.
conf "PACKAGE_CACHE=$C" "OFFLINE_PROBE=127.0.0.1:1"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up, no answer: $out"
has "auto: no answer, said" "$out" "no answer from 127.0.0.1:1 in 3 s: working offline, from $C"
has "auto: no answer, where the fix goes" "$out" "OFFLINE=off, or OFFLINE_PROBE=HOST:PORT that answers, in ~/.config/devbox/default.conf"
has "auto: no answer, offline" "$(run_line)" "-e DEVBOX_OFFLINE=1"
python3 -c 'import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(); print(s.getsockname()[1], flush=True); time.sleep(60)' > "$T/port" &
srv=$!; for _ in $(seq 50); do [ -s "$T/port" ] && break; sleep 0.1; done
conf "PACKAGE_CACHE=$C" "OFFLINE_PROBE=127.0.0.1:$(cat "$T/port")"
: > "$STUB_LOG"; "$DEVBOX" up </dev/null >/dev/null 2>&1 || fail "up, an answer"
eq "auto: an answer, online" "$(run_line | grep -c DEVBOX_OFFLINE || true)" 0
kill "$srv" 2>/dev/null || true

# The folder away: a warning, the container without it.
conf "PACKAGE_CACHE=$T/away"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up, folder away: $out"
has "folder away: warned" "$out" "warning: no $T/away (PACKAGE_CACHE): no package cache"
eq "folder away: not mounted" "$(run_line | grep -c "$T/away" || true)" 0
has "folder away: doctor" "$("$DEVBOX" doctor 2>&1 || true)" "package cache $T/away missing (PACKAGE_CACHE)"
has "folder away: counted after up" "$out" "devbox: 1 known issue: devbox doctor --fix"
out="$(echo n | "$DEVBOX" doctor --fix 2>&1 || true)"
has "doctor --fix: the fix shown" "$out" "fix: mkdir -p $T/away"
[ ! -e "$T/away" ] && ok "doctor --fix, answered n: nothing done" || fail "doctor --fix, answered n: nothing done"
nf="$(grep -c '^  FAIL' <<<"$out" || true)" nn="$(grep -c '^  --' <<<"$out" || true)"
has "doctor --fix, answered n: the FAIL and -- lines counted" "$(tail -1 <<<"$out")" "Still to fix: $nf FAIL line$([ "$nf" = 1 ] || echo s) above; each says what to do, and $nn notes (--)"
out="$("$DEVBOX" doctor --fix -y 2>&1 </dev/null || true)"
[ -d "$T/away" ] && ok "doctor --fix -y: the folder made" || fail "doctor --fix -y: the folder made: $out"
has "doctor --fix -y: the fixed note no longer counted" "$(tail -1 <<<"$out")" "and $((nn - 1)) notes (--)"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up, folder made: $out"
eq "folder made: no known issues after up" "$(grep -c 'known issue' <<<"$out" || true)" 0
rm -r "$T/away"

# devbox build saves the image for this checkout's files; an earlier one goes.
conf "PACKAGE_CACHE=$C" "OFFLINE=off"
touch "$C/docker/devbox-claude-0123456789abcdef.tar" "$C/docker/devbox-claude-other_0123456789ab.tar"
: > "$STUB_LOG"; out="$("$DEVBOX" build 2>&1)" || fail "build: $out"
tar="$C/docker/devbox-claude-$inputs.tar"
[ -f "$tar" ] && ok "build: image saved" || fail "build: image saved: $(ls "$C/docker")"
[ ! -e "$C/docker/devbox-claude-0123456789abcdef.tar" ] && ok "build: the earlier one gone" || fail "build: the earlier one gone"
[ -e "$C/docker/devbox-claude-other_0123456789ab.tar" ] && ok "build: a project's image stays" || fail "build: a project's image stays"
eq "build with a cache: no warning" "$(grep -c "isn't kept for offline runs" <<<"$out" || true)" 0
conf "" OFFLINE=off
out="$("$DEVBOX" build 2>&1)" || fail "build without a cache: $out"
has "build without a cache: says it isn't kept" "$out" "warning: no PACKAGE_CACHE: devbox-claude:latest isn't kept for offline runs"
conf "PACKAGE_CACHE=$C" "OFFLINE=off"
has "build: logged" "$(cat "$C/installs.log")" "image devbox-claude:latest saved as devbox-claude-$inputs.tar"

# No image here, one in the cache: loaded, not built.
rm -f "$STUB_IMG"
: > "$STUB_LOG"; out="$(STUB_LOADS="$inputs" "$DEVBOX" up </dev/null 2>&1)" || fail "up, image in the cache: $out"
has "image in the cache: loaded" "$(cat "$STUB_LOG")" "docker load -i $tar"
eq "image in the cache: not built" "$(grep -c '^docker build' "$STUB_LOG" || true)" 0
# Offline with another checkout's image only: it runs, with a warning. With none: stops, says why.
conf "PACKAGE_CACHE=$C" "OFFLINE=on"
rm -f "$STUB_IMG"; mv "$tar" "$C/docker/devbox-claude-fedcba9876543210.tar"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up offline, another image: $out"
has "offline: another checkout's image loaded" "$(cat "$STUB_LOG")" "docker load -i $C/docker/devbox-claude-fedcba9876543210.tar"
has "offline: said" "$out" "offline: that image was built from other files"
eq "offline: nothing built" "$(grep -c '^docker build' "$STUB_LOG" || true)" 0
rm -f "$STUB_IMG" "$C/docker"/devbox-claude-*.tar
out="$("$DEVBOX" up </dev/null 2>&1)" && fail "offline, no image: started anyway" || ok "offline, no image: stops"
has "offline, no image: why" "$out" "offline, and no image in $C/docker"
echo "$inputs" > "$STUB_IMG"

# A project's APT_PACKAGES image: saved when built, loaded when missing, not built offline.
conf "PACKAGE_CACHE=$C" "OFFLINE=off"
echo 'APT_PACKAGES=(ffmpeg)' > .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up </dev/null >/dev/null 2>&1 || fail "up with APT_PACKAGES"
dtar="$(ls "$C/docker"/devbox-claude-p_*.tar 2>/dev/null | head -1)"
[ -n "$dtar" ] && ok "project image: saved" || fail "project image: saved: $(ls "$C/docker")"
: > "$STUB_LOG"; STUB_LOADS="$inputs" "$DEVBOX" up </dev/null >/dev/null 2>&1 || fail "up with APT_PACKAGES again"
has "project image: loaded when missing" "$(cat "$STUB_LOG")" "docker load -i $dtar"
: > "$STUB_LOG"; "$DEVBOX" up --no-cache </dev/null >/dev/null 2>&1 || fail "up --no-cache with APT_PACKAGES"
has "project image, --no-cache: built afresh, not loaded" "$(grep -- '--label devbox.derived=1' "$STUB_LOG")" "docker build --no-cache --label devbox.derived=1"
eq "project image, --no-cache: not loaded" "$(grep -c "docker load -i $dtar" "$STUB_LOG" || true)" 0
rm -f "$C/docker/devbox-claude-$inputs.tar"   # its base, saved by that build: the seed below saves it
rm -f "$dtar"; conf "PACKAGE_CACHE=$C" "OFFLINE=on"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "project image offline, none at all: $out"
has "project image offline, none at all: the base runs" "$(run_line)" " devbox-claude:latest"
has "project image offline, none at all: said" "$out" "devbox-claude:latest runs without ffmpeg until the first devbox up with the network adds them"
eq "project image offline, none at all: nothing built" "$(grep -c '^docker build' "$STUB_LOG" || true)" 0
: > "$STUB_LOG"; out="$(STUB_DERIVED=devbox-claude-p:0123456789ab "$DEVBOX" up </dev/null 2>&1)" || fail "project image offline, an older one: $out"
has "project image offline: the older one stands in" "$(run_line)" " devbox-claude-p:0123456789ab"
has "project image offline: said" "$out" "devbox-claude-p:0123456789ab stands in until the first devbox up with the network builds it"
eq "project image offline: nothing built" "$(grep -c '^docker build' "$STUB_LOG" || true)" 0
"$DEVBOX" down >/dev/null 2>&1 || true
rm -f .devbox.conf

# devbox cache: sizes and the last week's additions; seed copies from the cache volume.
conf "PACKAGE_CACHE=$C" "OFFLINE=off"
echo "2020-01-01T00:00:00+00:00 me /old: long ago" >> "$C/installs.log"
out="$("$DEVBOX" cache 2>&1)" || fail "cache: $out"
has "cache: the folder" "$out" "package cache: $C (writable for $(id -un); now online, OFFLINE=off)"
has "cache: sizes" "$out" "conda/pkgs"
has "cache: the week's additions" "$out" "image devbox-claude:latest saved"
eq "cache: older ones left out" "$(grep -c 'long ago' <<<"$out" || true)" 0
touch "$STUB_VOLS/devbox-cache-$(id -un)"
: > "$STUB_LOG"; out="$("$DEVBOX" cache seed 2>&1)" || fail "cache seed: $out"
has "seed: from the cache volume, read-only" "$(cat "$STUB_LOG")" "-v devbox-cache-$(id -un):/from:ro -v $C:$C "
has "seed: the image too" "$(cat "$STUB_LOG")" "docker save -o $C/docker/devbox-claude-$inputs.tar"
has "seed: logged" "$(cat "$C/installs.log")" "seeded from the devbox-cache-$(id -un) volume"
has "cache: unknown word" "$("$DEVBOX" cache fill 2>&1 || true)" "cache: unexpected 'fill'"
conf ""; has "cache: none set" "$("$DEVBOX" cache 2>&1)" "no package cache: set PACKAGE_CACHE=DIR"

# cache prune: what wasn't read or written in DAYS days; a package only whole, pnpm's files one by one,
# image tars never.
conf "PACKAGE_CACHE=$C" "OFFLINE=off"
mkdir -p "$C/conda/pkgs/old-1.0/lib" "$C/conda/pkgs/used-1.0/lib" "$C/pnpm/v3/files/00"
touch -d '200 days ago' "$C/conda/pkgs/old-1.0/lib/a" "$C/conda/pkgs/old-1.0/info" "$C/conda/pkgs/used-1.0/lib/a" \
  "$C/conda/pkgs/used-1.0/lib/b" "$C/pnpm/v3/files/00/old" "$C/docker/old.tar"
touch -a "$C/conda/pkgs/used-1.0/lib/b"; touch "$C/pnpm/v3/files/00/new"
out="$("$DEVBOX" cache prune --older-than 100 --dry-run 2>&1)" || fail "cache prune --dry-run: $out"
has "prune: conda's unused package" "$out" "conda/pkgs              1 unused"
has "prune: pnpm's unused file" "$out" "pnpm                    1 unused"
[ -e "$C/conda/pkgs/old-1.0/lib/a" ] && ok "prune --dry-run: removes nothing" || fail "prune --dry-run: removes nothing"
out="$("$DEVBOX" cache prune --older-than 100 -y 2>&1)" || fail "cache prune: $out"
[ ! -e "$C/conda/pkgs/old-1.0" ] && ok "prune: the unused package, whole" || fail "prune: the unused package, whole"
[ -e "$C/conda/pkgs/used-1.0/lib/a" ] && ok "prune: a package read lately stays whole" || fail "prune: a package read lately stays whole"
[ ! -e "$C/pnpm/v3/files/00/old" ] && [ -e "$C/pnpm/v3/files/00/new" ] && ok "prune: pnpm's files one by one" || fail "prune: pnpm's files one by one"
[ -e "$C/docker/old.tar" ] && ok "prune: image tars stay" || fail "prune: image tars stay"
has "prune: logged" "$(cat "$C/installs.log")" "removed what wasn't used for 100 days"
has "prune: nothing left" "$("$DEVBOX" cache prune --older-than 100 2>&1)" "nothing in $C unused for 100 days"
has "prune: bad option" "$("$DEVBOX" cache prune --older-than x 2>&1 || true)" "--older-than takes a number of days"
conf ""; has "prune: no cache set" "$("$DEVBOX" cache prune 2>&1 || true)" "cache prune: no package cache"

# conda.sh: the installer kept in the cache and taken from it; offline, no download at all.
K="$T/c"; mkdir -p "$K/bin" "$K/root" "$K/proj"
export CLOG="$T/conda.log"
cat > "$K/installer.sh" <<'EOF'
#!/usr/bin/env bash
mkdir -p "$4/bin"; cat > "$4/bin/conda" <<'X'
#!/usr/bin/env bash
echo "conda $*" >> "$CLOG"
p="$(sed -n 's/.*-p \([^ ]*\).*/\1/p' <<<"$*")"
[ "$1 ${2:-}" != "env create" ] || [ -z "${CONDA_FAIL:-}" ] || exit 1
case "$1" in env|create) mkdir -p "$p/bin" "$p/conda-meta"
  printf '#!/bin/sh\necho "pip $*" >> "$CLOG"\ncase "$*" in "install -r"*) [ -z "$PIP_FAIL" ] || exit 1 ;; esac\n' > "$p/bin/pip"
  printf '#!/bin/sh\n' > "$p/bin/python"; chmod +x "$p/bin/"* ;; esac
X
chmod +x "$4/bin/conda"
EOF
sum="$(sha256sum "$K/installer.sh" | cut -d' ' -f1)"; name="Miniforge3-1.2.3-0-Linux-$(uname -m).sh"
cat > "$K/bin/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >> "\$CLOG"
case "\$*" in
  *releases/latest) printf 'https://github.com/conda-forge/miniforge/releases/tag/1.2.3-0' ;;
  *"/download/1.2.3-0/$name.sha256") echo "$sum  ./$name" ;;
  *"/download/1.2.3-0/$name -o "*) cp "$K/installer.sh" "\${*: -1}" ;;
  *) exit 22 ;;
esac
EOF
chmod +x "$K/bin/curl"; echo numpy > "$K/proj/requirements.txt"
dc() { PATH="$K/bin:$PATH" DEVBOX_CONDA_ROOT="$K/root" DEVBOX_CONDA_ENV="$K/root/envs/proj" DEVBOX_PROJECT="$K/proj" DEVBOX_PACKAGE_CACHE="$C" bash "$ROOT/conda.sh" "$@" 2>&1; }
again() { rm -rf "$K/root" "$K/proj/.devbox"; mkdir -p "$K/root"; : > "$CLOG"; }
again; out="$(dc install)" || fail "conda.sh with a cache: $out"
[ -f "$C/conda/installers/$name" ] && ok "installer: kept" || fail "installer: kept"
has "installer: its digest kept" "$(cat "$C/conda/installers/$name.sha256")" "$sum  $name"
has "pip: wheels of the requirements asked for" "$(cat "$CLOG")" "pip install --quiet --dry-run --ignore-installed --report - -r requirements.txt"
has "env: logged" "$(cat "$C/installs.log")" "$K/proj: conda env proj created from: requirements.txt"
again; out="$(dc install)" || fail "conda.sh, installer in the cache: $out"
has "installer: from the cache" "$out" "$name from $C/conda/installers"
eq "installer: not downloaded again" "$(grep -c -- "$name -o" "$CLOG" || true)" 0
eq "installer: the cache first, no release lookup" "$(grep -c 'releases/latest' "$CLOG" || true)" 0
again; out="$(DEVBOX_NO_CACHE=1 dc install)" || fail "conda.sh --no-cache: $out"
has "--no-cache: the latest release looked up" "$(cat "$CLOG")" "releases/latest"
again; out="$(DEVBOX_OFFLINE=1 dc install)" || fail "conda.sh offline: $out"
has "offline: the cached installer" "$out" "offline: $C/conda/installers/$name"
eq "offline: no download" "$(grep -c '^curl' "$CLOG" || true)" 0
eq "offline: no wheels fetched" "$(grep -c 'dry-run\|pip wheel' "$CLOG" || true)" 0
has "offline: env made" "$(cat "$CLOG")" "pip install -r requirements.txt"

# requirements.txt and requirements-dev.txt: both, in that order, both in the stamp.
echo pytest > "$K/proj/requirements-dev.txt"
again; out="$(dc install)" || fail "both requirements: $out"
eq "both requirements: installed in order" "$(grep '^pip install -r' "$CLOG" | paste -sd'|')" "pip install -r requirements.txt|pip install -r requirements-dev.txt"
has "both requirements: in the stamp" "$(cat "$K/proj/.devbox/conda-env.sha256")" "requirements-dev.txt"
rm -f "$K/proj/requirements-dev.txt"
# A failed step is a warning: the rest still installs, the end says what failed, the stamp doesn't vouch for it.
touch "$K/proj/pyproject.toml"
again; out="$(PIP_FAIL=1 dc install)" && fail "pip fails: exit 0" || ok "pip fails: exits non-zero at the end"
has "pip fails: warning" "$out" "warning: pip install -r requirements.txt failed (output above); going on"
has "pip fails: the project still installed" "$(cat "$CLOG")" "pip install -e ."
has "pip fails: says what" "$out" "not all of requirements.txt installed"
has "pip fails: stamp doesn't vouch for it" "$(cat "$K/proj/.devbox/conda-env.sha256")" "$(printf '%064d' 0)  requirements.txt"
has "pip fails: the others in the stamp" "$(cat "$K/proj/.devbox/conda-env.sha256")" "$(sha256sum "$K/proj/pyproject.toml" | cut -d' ' -f1)  pyproject.toml"
printf 'dependencies: [python]\n' > "$K/proj/environment.yml"
again; out="$(CONDA_FAIL=1 dc install)" && fail "conda env create fails: exit 0" || ok "conda env create fails: exits non-zero at the end"
has "conda env create fails: a plain env" "$(cat "$CLOG")" "create -y -p $K/root/envs/proj python pip"
has "conda env create fails: requirements still installed" "$(cat "$CLOG")" "pip install -r requirements.txt"
has "conda env create fails: says what" "$out" "not all of environment.yml installed"
rm -f "$K/proj/pyproject.toml" "$K/proj/environment.yml"
echo tampered >> "$C/conda/installers/$name"
again; out="$(DEVBOX_OFFLINE=1 dc install)" && fail "offline, changed installer: ran" || ok "offline, changed installer: refused"
rm -f "$C/conda/installers/"*
again; out="$(DEVBOX_OFFLINE=1 dc install)" && fail "offline, no installer: ran" || ok "offline, no installer: stops"
has "offline, no installer: why" "$out" "offline, and no Miniforge installer in $C/conda/installers"
eq "with a cache: no warning about it" "$(grep -c 'no writable package cache' <<<"$out" || true)" 0
again; out="$(C="" dc install)" || fail "conda.sh without a cache: $out"
has "without a cache: downloads, says nothing is kept" "$out" "warning: no writable package cache (PACKAGE_CACHE on the host)"
done_
