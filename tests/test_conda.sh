#!/usr/bin/env bash
# devbox's own conda (docker volume devbox-conda-<user> at ~/.devbox/conda, one per machine) instead
# of the host's: installed once by a one-off container on the first env build that needs it, shared
# by every project; nothing is installed on the host; the host's conda is never mounted, run or
# changed; old settings naming the host's conda move on the next up.
# shellcheck disable=SC1090  # sources the written config
. "$(dirname "$0")/lib.sh"
echo "test_conda"

mkdir -p "$T/bin" "$HOME/.config/devbox"
export STUB_LOG="$T/docker.log" CURL_LOG="$T/curl.log" STUB_BOX="$T/box-env" STUB_VOLS="$T/vols"   # STUB_BOX there: a container made with its env vars
mkdir -p "$STUB_VOLS"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "inspect -f")
    [ -f "$STUB_BOX" ] && [ "${4:-}" = "$(basename "$PWD")" ] || exit 1
    case "$3" in *devbox.project*) pwd ;; *Running*) echo true ;; *Config.Env*) cat "$STUB_BOX" ;; esac ;;
  "inspect "*) [ -f "$STUB_BOX" ] && [ "${2:-}" = "$(basename "$PWD")" ] || exit 1 ;;
  "rm -f") rm -f "$STUB_BOX" ;;
  "volume inspect") [ -e "$STUB_VOLS/$3" ] || exit 1 ;;
  "volume create") touch "$STUB_VOLS/${*: -1}" ;;
  "volume rm") rm -f "$STUB_VOLS/$3" ;;
  "run --rm") case "$*" in *"-conda "*) [ -z "${STUB_FAIL:-}" ] || exit 1 ;; esac ;;
esac
exit 0
STUB
# The release lookup on the host: one asset with its digest.
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$CURL_LOG"
a="$(uname -m)"
printf '{"tag_name":"26.1.0-0","assets":[{"name":"Miniforge3-Linux-%s.sh.txt"},{"name":"Miniforge3-Linux-%s.sh","digest":"sha256:abc123","browser_download_url":"https://github.com/conda-forge/miniforge/releases/download/26.1.0-0/Miniforge3-Linux-%s.sh"}]}\n' "$a" "$a" "$a"
STUB
# The host's conda: on PATH, at $CONDA_EXE and in ~/miniconda3. Running it leaves a mark.
host="$HOME/miniconda3"; mkdir -p "$host/envs/perfectsmile/conda-meta" "$host/bin"
printf '#!/bin/sh\ntouch %s/RAN\necho %s\n' "$T" "$host" > "$host/bin/conda"
ln -s "$host/bin/conda" "$T/bin/conda"
chmod +x "$T/bin/"* "$host/bin/conda"
export PATH="$T/bin:/usr/bin:/bin" CONDA_EXE="$host/bin/conda" CONDA_DEFAULT_ENV=perfectsmile
host_before="$(find "$host" | sort | xargs ls -ld --time-style=+%s | md5sum)"
echo "GPUS=none" > "$HOME/.config/devbox/default.conf"
dconda="$HOME/.devbox/conda" cvol="devbox-conda-$(id -un)"
proj() { mkdir -p "$T/$1"; cd "$T/$1" || exit 1; git init -q; touch README.md; }   # not empty: no role template
yaml() { printf 'name: x\ndependencies:\n  - python=3.10\n  - pip\n' > environment.yaml; }

# A uv project: its env is a venv, so no conda is installed for it.
proj uvp; touch uv.lock
out="$("$DEVBOX" init -y </dev/null 2>&1)" || fail "init uv: $out"
eq "uv: no conda note" "$(grep -c 'own conda' <<<"$out" || true)" 0
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up uv: $out"
eq "uv: no conda install" "$(grep -c -- '-conda ' "$STUB_LOG" || true)" 0
[ ! -e "$STUB_VOLS/$cvol" ] && ok "uv: no conda volume" || fail "uv: no conda volume"
has "uv: env built" "$(grep -- '--name uvp-setup ' "$STUB_LOG")" "uv sync"
has "doctor uv: conda not needed" "$("$DEVBOX" doctor 2>&1 || true)" "conda: not needed by this project (ENV_SETUP makes a venv)"

# First project with environment.yaml: the menu says devbox installs its own conda; up installs it
# once, in a container, then builds the env with it.
proj p1; yaml
out="$("$DEVBOX" init -y </dev/null 2>&1)" || fail "init p1: $out"
has "init: own conda first" "$out" "devbox installs its own conda (Miniforge) into a docker volume first"
has "doctor before: not installed yet" "$("$DEVBOX" doctor 2>&1 || true)" "conda: devbox's own isn't installed yet: the next devbox up installs Miniforge"
: > "$STUB_LOG"; out="$(GITHUB_TOKEN=tok-secret "$DEVBOX" up </dev/null 2>&1)" || fail "up p1: $out"
has "says it installs devbox's conda" "$out" "installing devbox's own conda (Miniforge) into the docker volume $cvol (at ~/.devbox/conda in containers), once for this machine; nothing goes on the host, and your own conda isn't used or changed"
inst="$(grep -- '--name p1-conda ' "$STUB_LOG" || true)"
has "install: in a container" "$inst" "run --rm --name p1-conda"
has "install: its volume, made yours" "$(cat "$STUB_LOG")" "--entrypoint chown -v $cvol:/v"
has "install: its volume writable" "$inst" "-v $cvol:$dconda "
eq "install: no project env mounted" "$(grep -c 'devbox-env-' <<<"$inst" || true)" 0
eq "install: no GPU" "$(grep -c -- '--gpus' <<<"$inst" || true)" 0
has "install: the release's installer" "$inst" "releases/download/26.1.0-0/Miniforge3-Linux-$(uname -m).sh"
has "install: checked against its digest" "$inst" "abc123"
has "install: the installer keeps its .sh name (it refuses to run otherwise)" "$inst" "mktemp --suffix=.sh"
has "lookup on the host, with the token" "$(cat "$CURL_LOG")" "Authorization: Bearer tok-secret"
eq "token never in a container" "$(grep -c tok-secret "$STUB_LOG" || true)" 0
eq "install, then build, then start" "$(grep -oE -- '--name p1(-conda|-setup)? ' "$STUB_LOG" | paste -sd'|')" "--name p1-conda |--name p1-setup |--name p1 "
has "env built with devbox's conda" "$(grep -- '--name p1-setup ' "$STUB_LOG")" "-v $cvol:$dconda:ro"
has "container: devbox's conda" "$(grep -- '--name p1 ' "$STUB_LOG")" "-v $cvol:$dconda:ro"
[ ! -e "$HOME/.devbox/conda" ] && [ ! -e "$HOME/.devbox/envs" ] && ok "nothing installed on the host" || fail "nothing installed on the host"
has "container: the project's env" "$(grep -- '--name p1 ' "$STUB_LOG")" "DEVBOX_CONDA_ENV=$HOME/.devbox/envs/p1/env "
eq "no CONDA_ROOT saved" "$(cat "$HOME/.config/devbox/default.conf" .devbox.conf | grep -c CONDA_ROOT || true)" 0
has "doctor after: devbox's own" "$("$DEVBOX" doctor 2>&1 || true)" "ok   conda: devbox's own, docker volume $cvol at ~/.devbox/conda in containers"

# A second project reuses it: no second install.
proj p2; yaml; "$DEVBOX" init -y </dev/null >/dev/null 2>&1
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up p2: $out"
eq "p2: no second install" "$(grep -c -- '-conda ' "$STUB_LOG" || true)" 0
has "p2: env built with the same conda" "$(grep -- '--name p2-setup ' "$STUB_LOG")" "-v $cvol:$dconda:ro"
has "p2: an env volume of its own" "$(grep -- '--name p2-setup ' "$STUB_LOG")" "-v devbox-env-p2-"

# Non-ml role with -y: no env, even when the project lists deps (--conda-env new builds one); never the host's envs.
proj p3; yaml; "$DEVBOX" init -y --role backend </dev/null >/dev/null 2>&1
( f0=$FAILS; . .devbox.conf; eq "backend, deps: no env" "${CONDA_ENV:-}" ""; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
proj p3b; yaml; "$DEVBOX" init -y --role backend --conda-env new </dev/null >/dev/null 2>&1
( f0=$FAILS; . .devbox.conf; eq "backend, --conda-env new: own env" "$CONDA_ENV" "$HOME/.devbox/envs/p3b/env"; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
proj p4; "$DEVBOX" init -y --role backend </dev/null >/dev/null 2>&1
( f0=$FAILS; . .devbox.conf; eq "backend, no deps: no env (not the active host env)" "${CONDA_ENV:-}" ""; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
has "--conda-env NAME: refused with the way out" "$("$DEVBOX" init -y --conda-env perfectsmile </dev/null 2>&1 || true)" "--conda-env new builds the project its own"
has "--conda-env in the host conda: refused" "$("$DEVBOX" init -y --conda-env "$host/envs/perfectsmile" </dev/null 2>&1 || true)" "inside your own conda ($host)"
"$DEVBOX" up --conda-env none </dev/null >/dev/null 2>&1 || fail "--conda-env none"
( f0=$FAILS; . .devbox.conf; eq "--conda-env none" "${CONDA_ENV:-}" ""; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))

# Migration: the machine file names the host's conda and the project an env of it; the container
# was made with them. The next up moves everything to devbox's conda and says so.
proj ps; yaml; echo 'torch==2.5.1' > requirements.txt
printf 'CONDA_ROOT=%s\n' "$host" >> "$HOME/.config/devbox/default.conf"
printf 'CONDA_ENV=perfectsmile\nCONDA_MODE=ro\n' > .devbox.conf
out="$("$DEVBOX" doctor 2>&1 || true)"
has "doctor: old CONDA_ROOT" "$out" "CONDA_ROOT=$host in your settings: no longer used; the next devbox up removes the line"
has "doctor: host env name" "$out" "CONDA_ENV=perfectsmile is an env of your own conda, which devbox no longer uses: the next devbox up builds the project its own env from: environment.yaml requirements.txt"
printf 'DEVBOX_CONDA_ROOT=%s\nDEVBOX_CONDA_ENV=perfectsmile\n' "$host" > "$STUB_BOX"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up migrate: $out"
has "migrate: CONDA_ROOT line goes" "$out" "CONDA_ROOT=$host removed from ~/.config/devbox/default.conf"
eq "migrate: not in the machine file" "$(grep -c CONDA_ROOT "$HOME/.config/devbox/default.conf" || true)" 0
has "migrate: says the env moves" "$out" "CONDA_ENV=perfectsmile is an env of your conda, which devbox no longer uses (it stays as it is)"
( f0=$FAILS; . .devbox.conf
  eq "migrate: own env" "$CONDA_ENV" "$HOME/.devbox/envs/ps/env"
  eq "migrate: built from its files" "$ENV_SETUP" 'conda env create -p "$DEVBOX_ENV" -f environment.yaml && "$DEVBOX_ENV/bin/pip" install -r requirements.txt'
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
has "migrate: old container remade" "$out" "ps was made with another conda or env: restarting it"
eq "migrate: remove, build, start" "$(grep -oE -- 'docker rm -f ps|--name ps-setup|--name ps ' "$STUB_LOG" | paste -sd'|')" "docker rm -f ps|--name ps-setup|--name ps "
has "migrate: Claude continues" "$(grep -- '--name ps ' "$STUB_LOG")" "DEVBOX_RESUME=--continue"
# A host env given as a path moves the same way.
proj pp; yaml; printf 'CONDA_ENV=%s\n' "$host/envs/perfectsmile" > .devbox.conf
out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up migrate path: $out"
has "migrate path: says so" "$out" "is an env of your conda in $host"
( f0=$FAILS; . .devbox.conf; eq "migrate path: own env" "$CONDA_ENV" "$HOME/.devbox/envs/pp/env"; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))

# A container from before (role ml: conda and env bind-mounted from the host's ~/.devbox) is remade
# on the volumes; one made on them is left running.
cd "$T/ps" || exit 1
printf 'DEVBOX_CONDA_ROOT=%s\nDEVBOX_CONDA_ENV=%s\n' "$dconda" "$HOME/.devbox/envs/ps/env" > "$STUB_BOX"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up old layout: $out"
has "old layout: remade" "$out" "ps was made with another conda or env"
printf 'DEVBOX_CONDA_ROOT=%s\nDEVBOX_CONDA_VOL=%s\nDEVBOX_CONDA_ENV=%s\n' "$dconda" "$cvol" "$HOME/.devbox/envs/ps/env" > "$STUB_BOX"
: > "$STUB_LOG"; out="$("$DEVBOX" up </dev/null 2>&1)" || fail "up current: $out"
has "current layout: left running" "$out" "ps is up"
eq "current layout: nothing removed" "$(grep -c 'docker rm' "$STUB_LOG" || true)" 0
rm -f "$STUB_BOX"

# Through all of it: the host's conda was never mounted, run or changed.
eq "host conda never mounted" "$(grep -c -- "-v $host" "$STUB_LOG" || true)" 0
[ ! -e "$T/RAN" ] && ok "host conda never run" || fail "host conda never run"
eq "host conda unchanged" "$(find "$host" | sort | xargs ls -ld --time-style=+%s | md5sum)" "$host_before"

# The conda volume removed (docker volume rm): installed again on the next build. A conda an earlier
# devbox installed on the host is left alone, with how to free its space.
rm "$STUB_VOLS/$cvol"; mkdir -p "$dconda/bin"; touch "$dconda/.devbox-conda"; cd "$T/p1" || exit 1
: > "$STUB_LOG"; out="$("$DEVBOX" setup --force </dev/null 2>&1)" || fail "reinstall: $out"
eq "volume gone: installed again" "$(grep -c -- '--name p1-conda ' "$STUB_LOG" || true)" 1
has "old host conda: how to free it" "$out" "the conda an earlier devbox installed on the host, $dconda, is no longer used"
[ -f "$dconda/.devbox-conda" ] && ok "old host conda not deleted" || fail "old host conda not deleted"
# A failed install removes its volume and builds nothing.
rm "$HOME/.devbox/state/$cvol.installed"; : > "$STUB_LOG"
out="$(STUB_FAIL=1 "$DEVBOX" setup --force </dev/null 2>&1 || true)"
has "failed install reported" "$out" "conda install failed"
[ ! -e "$STUB_VOLS/$cvol" ] && ok "failed install: volume removed" || fail "failed install: volume removed"
eq "failed install: no env build" "$(grep -c -- '--name p1-setup ' "$STUB_LOG" || true)" 0
done_
