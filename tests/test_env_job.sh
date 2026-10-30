#!/usr/bin/env bash
# ENV_SETUP (project env built in a one-off container, rebuilt when the deps change) and
# `devbox job` (full run in its own container), against a stub docker.
. "$(dirname "$0")/lib.sh"
echo "test_env_job"

mkdir -p "$T/bin" "$T/proj" "$T/conda" "$T/out"; (cd "$T/proj" && git init -q)
mkdir -p "$T/conda/bin"; printf '#!/bin/sh\n' > "$T/conda/bin/conda"; chmod +x "$T/conda/bin/conda"   # the host's conda
export STUB_LOG="$T/docker.log" STUB_RUNNING="" STUB_FAIL="" STUB_BOX="$T/box-exists"   # file there: proj exists
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "ps "*)
    case "$*" in
      *devbox.project=*) [ -z "$STUB_RUNNING" ] || echo "$STUB_RUNNING" ;;
      *devbox.job=1*) echo proj-job-1 ;;
      *devbox=1*) : ;;
    esac; exit 0 ;;
  "inspect -f")
    if [ "${4:-}" = proj ] && [ -f "$STUB_BOX" ]; then
      case "$3" in *devbox.project*) pwd ;; *Running*) echo true ;; *Mounts*) : ;; *) echo sha:x ;; esac; exit 0
    fi
    case "$3" in *State.Status*) echo 'exited(3)' ;; *) echo sha:x ;; esac; exit 0 ;;
  "inspect "*) [ "${2:-}" = proj ] && [ -f "$STUB_BOX" ] || exit 1 ;;
  "rm -f") rm -f "$STUB_BOX" ;;
  "run --rm")   # the setup container: "builds" the env unless told to fail
    [ -z "$STUB_FAIL" ] || exit 1
    for a in "$@"; do case "$a" in DEVBOX_ENV=*) mkdir -p "${a#DEVBOX_ENV=}/conda-meta" ;; esac; done ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
env="$HOME/.devbox/envs/proj/env"
cat > .devbox.conf <<EOF
GPUS=all
CONDA_ROOT=$T/conda
CONDA_ENV=$env
CONDA_MODE=rw
ENV_SETUP='conda env create -p "\$DEVBOX_ENV" -f environment.yaml'
RW_MOUNTS=( $T/out )
PORTS=( 127.0.0.1:6006:6006 )
EOF
echo 'name: x' > environment.yaml; echo 'numpy==1.23.5' > requirements.txt

# First up: the env is built in a setup container before the project container starts.
out="$("$DEVBOX" up 2>&1)" || fail "up: $out"
setup="$(grep -- '--name proj-setup ' "$STUB_LOG" || true)"; prj="$(grep -- '--name proj ' "$STUB_LOG" || true)"
has "setup container" "$setup" "run --rm --name proj-setup"
has "setup gets DEVBOX_ENV" "$setup" "-e DEVBOX_ENV=$env "
has "setup: env folder writable" "$setup" "-v $HOME/.devbox/envs/proj:$HOME/.devbox/envs/proj "
has "setup: conda root read-only" "$setup" "-v $T/conda:$T/conda:ro"
has "setup: pkgs cache on the volume" "$setup" "CONDA_PKGS_DIRS=$HOME/.cache/conda/pkgs"
has "setup runs ENV_SETUP" "$setup" 'conda env create -p "$DEVBOX_ENV"'
eq "setup: no GPU" "$(grep -c -- '--gpus' <<<"$setup" || true)" 0
eq "setup: no Claude home" "$(grep -cF -- "$HOME/.claude" <<<"$setup" || true)" 0
eq "setup before project" "$(grep -n -- '--name proj-setup \|--name proj ' "$STUB_LOG" | cut -d: -f1 | paste -sd' ')" \
  "$(grep -n -- '--name proj-setup ' "$STUB_LOG" | cut -d: -f1) $(grep -n -- '--name proj ' "$STUB_LOG" | cut -d: -f1)"
has "project activates the env" "$prj" "DEVBOX_CONDA_ENV=$env "
has "project: env rw (CONDA_MODE=rw)" "$prj" "-v $env:$env "
has "stamp written" "$(ls -A "$HOME/.devbox/envs/proj")" ".devbox-setup"
ls "$T/proj/.devbox/logs/"setup-*.log >/dev/null 2>&1 && ok "setup log" || fail "setup log"

# Same deps: no rebuild. Changed requirements: rebuild on the next up.
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1
eq "deps unchanged: no setup" "$(grep -c 'proj-setup' "$STUB_LOG" || true)" 0
echo 'numpy==1.26.4' > requirements.txt
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1
eq "deps changed: setup again" "$(grep -c -- '--name proj-setup ' "$STUB_LOG" || true)" 1
has "devbox setup: up to date" "$("$DEVBOX" setup 2>&1)" "env up to date"
: > "$STUB_LOG"; "$DEVBOX" setup --force >/dev/null 2>&1
eq "setup --force rebuilds" "$(grep -c -- '--name proj-setup ' "$STUB_LOG" || true)" 1

# The container exists and the deps changed: up warns and names --rebuild; --rebuild builds the env
# again and remakes the container, with Claude continuing.
touch "$STUB_BOX"; echo 'numpy==1.26.5' > requirements.txt
: > "$STUB_LOG"; out="$("$DEVBOX" up 2>&1)"
has "deps changed, running: warning" "$out" "warning: environment.yaml requirements.txt changed since the env was built; proj still runs the old env"
has "deps changed, running: names --rebuild" "$out" "devbox up --rebuild"
eq "deps changed, running: nothing rebuilt" "$(grep -c -- 'proj-setup\|docker rm' "$STUB_LOG" || true)" 0
: > "$STUB_LOG"; out="$("$DEVBOX" up --rebuild 2>&1)" || fail "up --rebuild: $out"
has "--rebuild: says so" "$out" "rebuilding the env of proj and restarting it"
eq "--rebuild: remove, build, start" "$(grep -oE -- 'docker rm -f proj|--name proj-setup|--name proj ' "$STUB_LOG" | paste -sd'|')" "docker rm -f proj|--name proj-setup|--name proj "
has "--rebuild: Claude continues" "$(grep -- '--name proj ' "$STUB_LOG")" "DEVBOX_RESUME=--continue"
: > "$STUB_LOG"; "$DEVBOX" up --rebuild >/dev/null 2>&1 || fail "up --rebuild, deps unchanged"
eq "--rebuild: builds even when unchanged" "$(grep -c -- '--name proj-setup ' "$STUB_LOG" || true)" 1
rm -f "$STUB_BOX"

# Another container of the project still uses the env: refuse to rebuild under it.
out="$(STUB_RUNNING=proj-exp "$DEVBOX" setup --force 2>&1 || true)"
has "busy env not rebuilt" "$out" "proj-exp use"
[ -d "$env" ] && ok "busy env kept" || fail "busy env kept"

# A failed setup removes the half-built env and starts nothing.
echo 'numpy==2.0' > requirements.txt
: > "$STUB_LOG"; out="$(STUB_FAIL=1 "$DEVBOX" up 2>&1 || true)"
has "setup failure reported" "$out" "setup failed"
[ ! -d "$env" ] && ok "half-built env removed" || fail "half-built env removed"
eq "no project container after failure" "$(grep -c -- '--name proj ' "$STUB_LOG" || true)" 0

# Never replace a folder devbox didn't make.
mkdir -p "$T/mine/stuff"; touch "$T/mine/stuff/keep"
sed -i "s#^CONDA_ENV=.*#CONDA_ENV=$T/mine/env#" .devbox.conf
out="$("$DEVBOX" setup 2>&1 || true)"
has "foreign folder refused" "$out" "not made by devbox"
[ -f "$T/mine/stuff/keep" ] && ok "foreign folder untouched" || fail "foreign folder untouched"
sed -i "s#^CONDA_ENV=.*#CONDA_ENV=$env#" .devbox.conf
"$DEVBOX" setup >/dev/null 2>&1 || fail "setup after fix"

# devbox job: own container, same env/mounts/GPU, no Claude, conda read-only, logged.
: > "$STUB_LOG"; out="$("$DEVBOX" job -- python build.py --out "$T/out/a b" 2>&1)" || fail "job: $out"
job="$(grep -- '--label devbox.job=1' "$STUB_LOG" || true)"
has "job: detached, named" "$job" "run -d --name proj-job-"
has "job: project label" "$job" "--label devbox.project=$T/proj "
has "job: GPU" "$job" "--gpus all"
has "job: output mount rw" "$job" "-v $T/out:$T/out "
has "job: env read-only" "$job" "-v $env:$env:ro"
has "job: activates the env" "$job" "DEVBOX_CONDA_ENV=$env "
has "job: command quoted" "$job" "python build.py --out $T/out/a\\ b"
has "job: logged" "$job" "| tee $T/proj/.devbox/logs/proj-job-"
eq "job: no Claude" "$(grep -c -- 'CLAUDE\|\.claude\|devbox=1' <<<"$job" || true)" 0
eq "job: no ports" "$(grep -c -- ' -p 127' <<<"$job" || true)" 0
has "job: tells where the log is" "$out" ".devbox/logs/proj-job-"
has "ls lists jobs" "$("$DEVBOX" ls)" "proj-job-1"
has "ls shows exit code" "$("$DEVBOX" ls)" "exited(3)"
has "job needs a command" "$("$DEVBOX" job 2>&1 || true)" "-- CMD..."

# profile.sh: a venv env (ENV_SETUP with uv venv) is activated as a venv; uv keeps Pythons on the cache volume.
venv="$T/venv"; mkdir -p "$venv/bin"; echo 'home = /usr/bin' > "$venv/pyvenv.cfg"
echo 'export VIRTUAL_ENV="'"$venv"'" PROMPT_SEEN="${VIRTUAL_ENV_DISABLE_PROMPT:-}"' > "$venv/bin/activate"
out="$(DEVBOX_CONDA_ENV="$venv" bash -c '. "$1"; echo "$VIRTUAL_ENV $PROMPT_SEEN $UV_PYTHON_INSTALL_DIR $UV_LINK_MODE"' _ "$ROOT/profile.sh")"
eq "profile: venv activated, uv dirs" "$out" "$venv 1 $HOME/.cache/uv/python copy"

# Without ENV_SETUP and without the env: a clear error, no container.
printf 'GPUS=none\nCONDA_ROOT=%s\nCONDA_ENV=%s/nope\n' "$T/conda" "$T" > .devbox.conf
: > "$STUB_LOG"; has "missing env explained" "$("$DEVBOX" up 2>&1 || true)" "ENV_SETUP can build one"
eq "missing env: nothing run" "$(grep -c '^docker run' "$STUB_LOG" || true)" 0
done_
