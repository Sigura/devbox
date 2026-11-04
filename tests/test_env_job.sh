#!/usr/bin/env bash
# `devbox job` (full run in its own container) against a stub docker, and profile.sh's uv settings.
. "$(dirname "$0")/lib.sh"
echo "test_env_job"

mkdir -p "$T/bin" "$T/proj" "$T/out"; (cd "$T/proj" && git init -q)
export STUB_LOG="$T/docker.log" STUB_RUNNING="" STUB_BOX="$T/box-exists" STUB_VOLS="$T/vols"   # file there: proj exists
mkdir -p "$STUB_VOLS"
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
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
cat > .devbox.conf <<EOF
GPUS=all
ROLE=none
RW_MOUNTS=( $T/out )
PORTS=( 127.0.0.1:6006:6006 )
EOF

# devbox job: own container, same mounts/GPU, no Claude, logged (its conda: test_conda.sh).
: > "$STUB_LOG"; out="$("$DEVBOX" job -- python build.py --out "$T/out/a b" 2>&1)" || fail "job: $out"
job="$(grep -- '--label devbox.job=1' "$STUB_LOG" || true)"
has "job: detached, named" "$job" "run -d --name proj-job-"
has "job: project label" "$job" "--label devbox.project=$T/proj "
has "job: GPU" "$job" "--gpus all"
has "job: output mount rw" "$job" "-v $T/out:$T/out "
has "job: command quoted" "$job" "python build.py --out $T/out/a\\ b"
has "job: logged" "$job" "| tee $T/proj/.devbox/logs/proj-job-"
eq "job: no Claude" "$(grep -c -- 'CLAUDE\|\.claude\|devbox=1' <<<"$job" || true)" 0
eq "job: no ports" "$(grep -c -- ' -p 127' <<<"$job" || true)" 0
has "job: tells where the log is" "$out" ".devbox/logs/proj-job-"
has "ls lists jobs" "$("$DEVBOX" ls)" "proj-job-1"
has "ls shows exit code" "$("$DEVBOX" ls)" "exited(3)"
has "job needs a command" "$("$DEVBOX" job 2>&1 || true)" "-- CMD..."

# profile.sh: uv keeps the Pythons it downloads on the cache volume.
out="$(bash -c '. "$1"; echo "$UV_PYTHON_INSTALL_DIR $UV_LINK_MODE"' _ "$ROOT/profile.sh")"
eq "profile: uv dirs" "$out" "$HOME/.cache/uv/python copy"
done_
