#!/usr/bin/env bash
# ENV_SETUP (project env built in a one-off container into a docker volume, rebuilt when the deps
# change) and `devbox job` (full run in its own container), against a stub docker.
. "$(dirname "$0")/lib.sh"
echo "test_env_job"

mkdir -p "$T/bin" "$T/proj" "$T/out"; (cd "$T/proj" && git init -q)
export STUB_LOG="$T/docker.log" STUB_RUNNING="" STUB_FAIL="" STUB_BOX="$T/box-exists" STUB_VOLS="$T/vols"   # file there: proj exists
# devbox's own conda, installed already (test_conda.sh: the install): its volume and stamp
dconda="$HOME/.devbox/conda" cvol="devbox-conda-$(id -un)"
mkdir -p "$STUB_VOLS" "$HOME/.devbox/state"; touch "$STUB_VOLS/$cvol" "$HOME/.devbox/state/$cvol.installed"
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
  "volume inspect") [ -e "$STUB_VOLS/$3" ] || exit 1 ;;
  "volume create") touch "$STUB_VOLS/${*: -1}" ;;
  "run --rm")   # the setup container builds the env in its volume, unless told to fail
    case "$*" in *"--entrypoint chown"*) exit 0 ;; esac
    [ -z "$STUB_FAIL" ] || exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
env="$HOME/.devbox/envs/proj/env"
cat > .devbox.conf <<EOF
GPUS=all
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
vol="$(grep -oE 'devbox-env-proj-[0-9a-f]{8}' <<<"$setup" | head -1)"
[ -n "$vol" ] && ok "setup: the env's own volume" || fail "setup: the env's own volume: $setup"
has "setup: env volume writable at its folder" "$setup" "-v $vol:$HOME/.devbox/envs/proj "
has "volume made, labelled with the project" "$(cat "$STUB_LOG")" "volume create --label devbox.volume=1 --label devbox.project=$T/proj $vol"
has "volume made yours" "$(cat "$STUB_LOG")" "--entrypoint chown -v $vol:/v devbox-claude:latest $(id -u):$(id -g) /v"
has "setup: devbox's conda read-only" "$setup" "-v $cvol:$dconda:ro"
has "setup: starts from scratch" "$setup" 'rm -rf "${DEVBOX_ENV:?}"'
[ ! -e "$HOME/.devbox/envs" ] && ok "nothing installed on the host" || fail "nothing installed on the host"
has "setup: pkgs cache on the volume" "$setup" "CONDA_PKGS_DIRS=$HOME/.cache/conda/pkgs"
has "setup runs ENV_SETUP" "$setup" 'conda env create -p "$DEVBOX_ENV"'
eq "setup: no GPU" "$(grep -c -- '--gpus' <<<"$setup" || true)" 0
eq "setup: no Claude home" "$(grep -cF -- "$HOME/.claude" <<<"$setup" || true)" 0
eq "setup before project" "$(grep -n -- '--name proj-setup \|--name proj ' "$STUB_LOG" | cut -d: -f1 | paste -sd' ')" \
  "$(grep -n -- '--name proj-setup ' "$STUB_LOG" | cut -d: -f1) $(grep -n -- '--name proj ' "$STUB_LOG" | cut -d: -f1)"
has "project activates the env" "$prj" "DEVBOX_CONDA_ENV=$env "
has "project: env rw (CONDA_MODE=rw)" "$prj" "-v $vol:$HOME/.devbox/envs/proj "
has "project: devbox's conda read-only" "$prj" "-v $cvol:$dconda:ro"
has "stamp written" "$(ls -A "$HOME/.devbox/state")" "$vol.setup"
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
[ -f "$HOME/.devbox/state/$vol.setup" ] && ok "busy env kept" || fail "busy env kept"

# A failed setup leaves no stamp (the next up builds again) and starts nothing.
echo 'numpy==2.0' > requirements.txt
: > "$STUB_LOG"; out="$(STUB_FAIL=1 "$DEVBOX" up 2>&1 || true)"
has "failed build reported, up goes on" "$out" "the env build failed"
has "failed build: Claude starts" "$(grep -- '--name proj ' "$STUB_LOG")" "-e DEVBOX_ENV_FAILED=$PWD/.devbox/logs/setup-"
: > "$STUB_LOG"; "$DEVBOX" down >/dev/null 2>&1; "$DEVBOX" up >/dev/null 2>&1 || fail "up after a failed setup"
eq "after a failure: not built again, Claude's fix stays" "$(grep -c -- '--name proj-setup ' "$STUB_LOG" || true)" 0
has "after a failure: Claude still told" "$(grep -- '--name proj ' "$STUB_LOG")" "DEVBOX_ENV_FAILED="
has "devbox setup still fails" "$(STUB_FAIL=1 "$DEVBOX" setup --force 2>&1 || true)" "setup failed (log:"
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 || fail "up after devbox setup failed"
eq "a failed devbox setup: built again" "$(grep -c -- '--name proj-setup ' "$STUB_LOG" || true)" 1
eq "built: no failure left" "$(grep -c DEVBOX_ENV_FAILED "$STUB_LOG" || true)" 0
# The env's volume gone (docker volume rm): built again.
rm "$STUB_VOLS/$vol"; : > "$STUB_LOG"; "$DEVBOX" setup >/dev/null 2>&1
eq "volume gone: built again" "$(grep -c -- '--name proj-setup ' "$STUB_LOG" || true)" 1

# The env's folder can't be the project or its parent.
sed -i "s#^CONDA_ENV=.*#CONDA_ENV=$T/proj/env#" .devbox.conf
has "env inside the project refused" "$("$DEVBOX" setup 2>&1 || true)" "give the env a folder of its own"
sed -i "s#^CONDA_ENV=.*#CONDA_ENV=$env#" .devbox.conf
# An env built on the host by an earlier devbox: left alone, with how to free its space.
mkdir -p "$HOME/.devbox/envs/proj/env"; touch "$HOME/.devbox/envs/proj/.devbox-env"; rm -f "$HOME/.devbox/state/$vol.setup"
out="$("$DEVBOX" setup 2>&1)" || fail "setup over an old host env"
has "old host env: how to free it" "$out" "the env an earlier devbox built on the host, $HOME/.devbox/envs/proj, is no longer used"
[ -d "$HOME/.devbox/envs/proj/env" ] && ok "old host env not deleted" || fail "old host env not deleted"

# devbox job: own container, same env/mounts/GPU, no Claude, conda read-only, logged.
: > "$STUB_LOG"; out="$("$DEVBOX" job -- python build.py --out "$T/out/a b" 2>&1)" || fail "job: $out"
job="$(grep -- '--label devbox.job=1' "$STUB_LOG" || true)"
has "job: detached, named" "$job" "run -d --name proj-job-"
has "job: project label" "$job" "--label devbox.project=$T/proj "
has "job: GPU" "$job" "--gpus all"
has "job: output mount rw" "$job" "-v $T/out:$T/out "
has "job: env read-only" "$job" "-v $vol:$HOME/.devbox/envs/proj:ro"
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
printf 'GPUS=none\nCONDA_ENV=%s/nope\n' "$T" > .devbox.conf
: > "$STUB_LOG"; has "missing env explained" "$("$DEVBOX" up 2>&1 || true)" "devbox up --conda-env new builds the project one"
eq "missing env: nothing run" "$(grep -c '^docker run' "$STUB_LOG" || true)" 0
done_
