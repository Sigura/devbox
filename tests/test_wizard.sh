#!/usr/bin/env bash
# devbox init driven by piped answers: machine menus (GPU, allowlist, permissions) and project
# menus (conda, sibling repos, data, folders, samples, port), then the written config files.
# shellcheck disable=SC1090  # sources the generated .devbox.conf
. "$(dirname "$0")/lib.sh"
echo "test_wizard"

mkdir -p "$T/bin" "$T/ws" "$T/data/ds1" "$T/data/ds2" "$T/extra"
for r in proj alpha beta; do mkdir -p "$T/ws/$r"; (cd "$T/ws/$r" && git init -q); done
mkdir -p "$T/ws/notes"   # not a repo: not offered
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "info "*) echo "Runtimes: io.containerd.runc.v2 nvidia runc" ;;
  "image inspect") exit 1 ;;
esac
exit 0
STUB
printf '#!/usr/bin/env bash\nprintf "GPU 0: RTX A6000 (UUID: a)\\nGPU 1: RTX A6000 (UUID: b)\\n"\n' > "$T/bin/nvidia-smi"
printf '#!/usr/bin/env bash\n[ "$1 $2" = "env list" ] && printf "# conda environments:\\n#\\nbase  /c\\nml  /c/envs/ml\\nperfectsmile  /c/envs/perfectsmile\\n"\n[ "$1" = info ] && echo /c\nexit 0\n' > "$T/bin/conda"
chmod +x "$T/bin/"*; export PATH="$T/bin:$PATH" DEVBOX_DATA_ROOTS="$T/data"
unset CONDA_DEFAULT_ENV
cd "$T/ws/proj" || exit 1

answers=(
  3          # GPU 1
  ""         # allowlist: yes
  3          # never ask
  ""         # Claude home: separate from the host (devbox)
  n          # build image: no
  2          # login: inside the container later
  n          # telegram: no
  3          # conda: perfectsmile
  ""         # read-only
  2          # sibling: beta
  1          # data: ds1
  "$T/extra" ""            # another ro folder, done
  "$T/out new" y ""        # writable folder (created), done
  y "$T/data/ds1" 5 '*.txp' 7   # samples
  1 'cp -r "$1" "$2"'            # anonymised copies, with this command
  6006       # port
  ""         # no secrets file
  ""         # write: yes
)
out="$(printf '%s\n' "${answers[@]}" | "$DEVBOX" init 2>&1)" || fail "init exit: $out"

g="$HOME/.config/devbox/default.conf"
has "gpu picked" "$(cat "$g")" 'GPUS="device=1"'
has "allowlist on" "$(cat "$g")" "FIREWALL=1"
has "never ask" "$(cat "$g")" "CLAUDE_ARGS=--dangerously-skip-permissions"
has "Claude home apart from host" "$(cat "$g")" "CLAUDE_HOME=devbox"
has "login left for later" "$out" "later: devbox login"

c="$T/ws/proj/.devbox.conf"
( f0=$FAILS; . "$c"
  eq "conda env" "$CONDA_ENV" perfectsmile
  eq "conda read-only" "$CONDA_MODE" ro
  eq "ro mounts" "${RO_MOUNTS[*]}" "$T/ws/beta $T/data/ds1 $T/extra"
  eq "rw mount with space" "${RW_MOUNTS[0]}" "$T/out new"
  eq "samples" "${SAMPLES[*]}" "$T/data/ds1:5"
  eq "sample glob" "$SAMPLES_GLOB" '*.txp'
  eq "sample seed" "$SAMPLES_SEED" 7
  eq "anonymise command" "$SAMPLES_ANONYMIZE" 'cp -r "$1" "$2"'
  eq "port" "${PORTS[*]}" "127.0.0.1:6006:6006"
  [ -z "${ENV_FILE:-}" ] && ok "no env file" || fail "no env file"
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
[ -d "$T/out new" ] && ok "writable folder created" || fail "writable folder created"
has "notes dir not offered" "$(grep -c "ws/notes" <<<"$out" || true)" 0
has "config kept out of git" "$(cat "$T/ws/proj/.git/info/exclude")" "/.devbox.conf"
has "devbox reads it" "$("$DEVBOX" config)" 'GPUS="device=1"'

# Second init: machine settings kept unless asked; project re-done with defaults.
before="$(cat "$g")"
printf '%s\n' n "" "" "" "" "" "" n "" "" "" | "$DEVBOX" init >/dev/null 2>&1 || fail "second init"
eq "machine settings kept" "$(cat "$g")" "$before"
( f0=$FAILS; . "$c"; eq "re-init: default conda env" "$CONDA_ENV" base; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
done_
