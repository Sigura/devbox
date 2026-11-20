#!/usr/bin/env bash
# ROLE=ml's conda: a docker volume of the project's own at ~/.devbox/conda, writable in Claude's
# container and read-only in jobs; installed by the container (devbox-conda, conda.sh) on its first
# start; doctor says when the files the env was made from changed. Other roles get no conda.
. "$(dirname "$0")/lib.sh"
echo "test_conda"

mkdir -p "$T/bin" "$HOME/.config/devbox"
export STUB_LOG="$T/docker.log" STUB_BOX="$T/box-env" STUB_VOLS="$T/vols" STUB_ROLE="$T/box-role"   # STUB_BOX there: a container made with its env vars
mkdir -p "$STUB_VOLS"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "inspect -f")
    [ -f "$STUB_BOX" ] && [ "${4:-}" = "$(basename "$PWD")" ] || exit 1
    case "$3" in *devbox.project*) pwd ;; *devbox.role*) cat "$STUB_ROLE" 2>/dev/null ;; *Running*) echo true ;; *Config.Env*) cat "$STUB_BOX" ;; esac ;;
  "inspect "*) [ -f "$STUB_BOX" ] && [ "${2:-}" = "$(basename "$PWD")" ] || exit 1 ;;
  "rm -f") rm -f "$STUB_BOX" ;;
  "volume inspect") [ -e "$STUB_VOLS/$3" ] || exit 1 ;;
  "volume create") touch "$STUB_VOLS/${*: -1}" ;;
  "volume ls") n="$(sed -n 's/.*name=\([^ ]*\).*/\1/p' <<<"$*")"; ls "$STUB_VOLS" | grep -E "${n:-.}" ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
echo "GPUS=none" > "$HOME/.config/devbox/default.conf"
dconda="$HOME/.devbox/conda"
proj() { mkdir -p "$T/$1"; cd "$T/$1" || exit 1; git init -q; touch README.md; }   # not empty: no role template
vol_of() { printf 'devbox-conda-%s-%s' "$1" "$(printf '%s' "$(readlink -f "$T/$1")" | sha256sum | cut -c1-8)"; }
run_line() { grep -- "--name $1 " "$STUB_LOG" | tail -1; }

# ROLE=ml (the default): its own volume, made yours, writable by Claude; the container installs conda.
proj p1; printf 'name: x\ndependencies:\n  - python=3.10\n' > environment.yml; echo numpy > requirements.txt
vol="$(vol_of p1)"
out="$("$DEVBOX" init -y </dev/null 2>&1)" || fail "init p1: $out"
has "init: says the container installs it" "$out" "Role ml: the first devbox up installs conda (Miniforge) and a project env in the container, from: environment.yml requirements.txt"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up p1: $out"
has "up: says it installs on the first start" "$out" "the container installs conda (Miniforge) and the project env on its first start"
[ -e "$STUB_VOLS/$vol" ] && ok "volume of the project's own" || fail "volume of the project's own: $(ls "$STUB_VOLS")"
has "volume labelled with the project" "$(cat "$STUB_LOG")" "volume create --label devbox.volume=1 --label devbox.project=$PWD $vol"
has "volume made yours" "$(cat "$STUB_LOG")" "--entrypoint chown -v $vol:/v"
has "Claude: writable" "$(run_line p1)" "-v $vol:$dconda "
has "Claude: the env to activate" "$(run_line p1)" "-e DEVBOX_CONDA_ENV=$dconda/envs/p1 "
has "Claude: the volume, for staleness" "$(run_line p1)" "-e DEVBOX_CONDA_VOL=$vol "
has "doctor: not installed yet" "$("$DEVBOX" doctor 2>&1 || true)" "conda: not installed yet"

# Jobs and services run what the container installed: refused before, read-only after.
has "job before install: refused" "$("$DEVBOX" job -- true 2>&1 || true)" "the project's conda isn't installed yet"
has "serve before install: refused" "$("$DEVBOX" serve api -- true 2>&1 || true)" "the project's conda isn't installed yet"
mkdir -p .devbox && sha256sum environment.yml requirements.txt > .devbox/conda-env.sha256
: > "$STUB_LOG"; out="$("$DEVBOX" job -- true 2>&1)" || fail "job after install: $out"
has "job: read-only" "$(grep -- '--label devbox.job=1' "$STUB_LOG")" "-v $vol:$dconda:ro "
eq "job: no new volume" "$(grep -c 'volume create' "$STUB_LOG" || true)" 0

# doctor: deps unchanged, then changed (with the command that updates the env).
has "doctor: deps unchanged" "$("$DEVBOX" doctor 2>&1 || true)" "ok   conda: the project's own in the docker volume $vol"
echo pandas >> requirements.txt
out="$("$DEVBOX" doctor 2>&1 || true)"
has "doctor: deps changed" "$out" "conda env: requirements.txt changed since the env was made"
has "doctor: how to update" "$out" "devbox sh -c 'devbox-conda update'"

# A container made with the shared conda of an earlier devbox is made again.
echo "DEVBOX_CONDA_VOL=devbox-conda-$(id -un)" > "$STUB_BOX"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up stale: $out"
has "stale: made again" "$out" "was made with another conda"
has "stale: removed first" "$(cat "$STUB_LOG")" "rm -f p1"
# Old settings and the old shared volume: doctor says they can go.
touch "$STUB_VOLS/devbox-conda-$(id -un)"
printf 'ENV_SETUP=x\nCONDA_MODE=rw\n' >> .devbox.conf
out="$("$DEVBOX" doctor 2>&1 || true)"
has "doctor: old settings" "$out" "settings no longer used: CONDA_MODE ENV_SETUP"
has "doctor: old volume" "$out" "docker volume rm devbox-conda-$(id -un)"
rm -f "$STUB_BOX" "$STUB_VOLS/devbox-conda-$(id -un)"

# Other roles: no conda at all.
proj p2
out="$("$DEVBOX" init -y --role none </dev/null 2>&1)" || fail "init p2: $out"
has "role none: said" "$out" "Role none: no conda"
: > "$STUB_LOG"; "$DEVBOX" up </dev/null >/dev/null 2>&1 || fail "up p2"
eq "role none: no conda mount" "$(run_line p2 | grep -c "$dconda" || true)" 0
eq "role none: no volume" "$(grep -c 'volume create' "$STUB_LOG" || true)" 0
has "role none: job runs" "$("$DEVBOX" job -- true 2>&1)" "started"
has "doctor: none" "$("$DEVBOX" doctor 2>&1 || true)" "ok   conda: none (ROLE=none"

# The container keeps its role: made with --role, it isn't made again with conda by a later up or
# attach (the settings say ml); another --role does that.
proj p3
"$DEVBOX" init -y </dev/null >/dev/null 2>&1 || fail "init p3"
: > "$STUB_LOG"; "$DEVBOX" up --role cli </dev/null >/dev/null 2>&1 || fail "up p3 --role cli"
has "role: labelled on the container" "$(run_line p3)" "--label devbox.role=cli "
eq "role cli: no conda" "$(run_line p3 | grep -c "$dconda" || true)" 0
: > "$STUB_BOX"; echo cli > "$STUB_ROLE"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up p3 again: $out"
eq "role kept: not made again" "$(grep -c 'rm -f p3' "$STUB_LOG" || true)" 0
has "role kept: config" "$("$DEVBOX" config)" 'ROLE="cli"'
: > "$STUB_LOG"; out="$("$DEVBOX" up --role ml </dev/null 2>&1)" || fail "up p3 --role ml: $out"
has "--role: made again with conda" "$out" "was made with another conda (ROLE=ml"
has "--role: new label" "$(run_line p3)" "--label devbox.role=ml "
rm -f "$STUB_BOX" "$STUB_ROLE"

# conda.sh in the container: Miniforge checked against the release's digest, the env made from the
# project's files, the hashes left for doctor; quick when done; update brings the env in line.
C="$T/c"; mkdir -p "$C/bin" "$C/root"
export CLOG="$T/conda.log"
cat > "$C/installer.sh" <<'EOF'
#!/usr/bin/env bash
# a Miniforge stand-in: bash installer.sh -b -u -p ROOT
mkdir -p "$4/bin"; cat > "$4/bin/conda" <<'C'
#!/usr/bin/env bash
echo "conda $*" >> "$CLOG"
p="$(sed -n 's/.*-p \([^ ]*\).*/\1/p' <<<"$*")"
case "$1" in env|create) mkdir -p "$p/bin" "$p/conda-meta"
  printf '#!/bin/sh\necho "pip $*" >> "$CLOG"\n' > "$p/bin/pip"; printf '#!/bin/sh\n' > "$p/bin/python"; chmod +x "$p/bin/"* ;; esac
C
chmod +x "$4/bin/conda"
EOF
sum="$(sha256sum "$C/installer.sh" | cut -d' ' -f1)"
cat > "$C/bin/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >> "\$CLOG"
case "\$*" in
  *api.github.com*) exit 22 ;;
  *releases/latest) printf 'https://github.com/conda-forge/miniforge/releases/tag/1.2.3-0' ;;
  *"/download/1.2.3-0/Miniforge3-1.2.3-0-Linux-\$(uname -m).sh.sha256") echo "\${STUB_SUM:-$sum}  ./Miniforge3-1.2.3-0-Linux-\$(uname -m).sh" ;;
  *"/download/1.2.3-0/Miniforge3-1.2.3-0-Linux-\$(uname -m).sh -o "*) cp "$C/installer.sh" "\${*: -1}" ;;
  *) exit 22 ;;
esac
EOF
chmod +x "$C/bin/curl"
cproj="$T/p3"; mkdir -p "$cproj"; printf 'name: x\n' > "$cproj/environment.yml"; echo numpy > "$cproj/requirements.txt"; touch "$cproj/pyproject.toml"
dc() { PATH="$C/bin:$PATH" DEVBOX_CONDA_ROOT="$C/root" DEVBOX_CONDA_ENV="$C/root/envs/p3" DEVBOX_PROJECT="$cproj" bash "$ROOT/conda.sh" "$@" 2>&1; }

out="$(dc install)" || fail "conda.sh install: $out"
has "install: digest checked" "$out" ": OK"
[ -x "$C/root/bin/conda" ] && ok "install: Miniforge in the volume" || fail "install: Miniforge in the volume"
has "install: env from environment.yml" "$(cat "$CLOG")" "conda env create -p $C/root/envs/p3 -f environment.yml"
has "install: requirements" "$(cat "$CLOG")" "pip install -r requirements.txt"
has "install: the project itself" "$(cat "$CLOG")" "pip install -e ."
has "install: hashes for doctor" "$(cat "$cproj/.devbox/conda-env.sha256")" "requirements.txt"
: > "$CLOG"; out="$(dc install)" || fail "conda.sh install again: $out"
eq "install again: nothing to do" "$(grep -c 'conda \|curl ' "$CLOG" || true)" 0
echo pandas >> "$cproj/requirements.txt"
: > "$CLOG"; out="$(dc update)" || fail "conda.sh update: $out"
has "update: env updated" "$(cat "$CLOG")" "conda env update -p $C/root/envs/p3 -f environment.yml --prune"
(cd "$cproj" && sha256sum -c --quiet .devbox/conda-env.sha256 >/dev/null 2>&1) && ok "update: hashes renewed" || fail "update: hashes renewed"
rm -rf "$C/root"/*
out="$(STUB_SUM=$(printf '0%.0s' {1..64}) dc install)" && fail "bad digest: installed anyway" || ok "bad digest: refused"
[ ! -e "$C/root/bin/conda" ] && ok "bad digest: nothing installed" || fail "bad digest: nothing installed"
done_
