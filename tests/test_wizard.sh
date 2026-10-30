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
export DEVBOX_IDE_CLIS=""   # editors installed on the test machine add no menu
cd "$T/ws/proj" || exit 1
# Your config: .bashrc stowed from ~/dotfiles, a .zshrc with a token in it, a tmux config.
mkdir -p "$HOME/dotfiles/bash"; echo 'alias ll="ls -l"' > "$HOME/dotfiles/bash/.bashrc"
ln -s "$HOME/dotfiles/bash/.bashrc" "$HOME/.bashrc"
echo 'export GITHUB_TOKEN=ghp_x' > "$HOME/.zshrc"; touch "$HOME/.tmux.conf" "$HOME/.bash_history"

answers=(
  3          # GPU 1
  ""         # allowlist: yes
  ""         # never ask (the default)
  ""         # what still asks: approve, logged
  ""         # Claude home: separate from the host (devbox)
  2          # shell: zsh
  all        # dotfiles: .bashrc .zshrc .tmux.conf
  ""         # ~/dotfiles (where .bashrc links): yes
  n          # build image: no
  2          # login: inside the container later
  n          # telegram: no
  2          # empty folder: role none (no agent template)
  3          # conda: perfectsmile
  ""         # read-only
  2          # sibling: beta
  1          # data: ds1
  "$T/extra" ""            # another ro folder, done
  "$T/out new" y ""        # writable folder (created), done
  y "$T/data/ds1" abc 5 '*.txp' 7   # samples (abc: asked again)
  1 'cp -r "$1" "$2"'            # anonymised copies, with this command
  6006       # port
  ""         # no secrets file
  "a.example.com  b.example.com"   # other domains (nothing in the repo to suggest)
  ""         # write: yes
)
out="$(printf '%s\n' "${answers[@]}" | "$DEVBOX" init 2>&1)" || fail "init exit: $out"

g="$HOME/.config/devbox/default.conf"
has "gpu picked" "$(cat "$g")" 'GPUS="device=1"'
has "allowlist on" "$(cat "$g")" "FIREWALL=1"
has "never ask" "$(cat "$g")" "CLAUDE_ARGS=--dangerously-skip-permissions"
has "approvals" "$(cat "$g")" "APPROVALS=allow"
has "Claude home apart from host" "$(cat "$g")" "CLAUDE_HOME=devbox"
has "login left for later" "$out" "later: devbox login"
has "shell" "$(cat "$g")" "LOGIN_SHELL=zsh"
has "dotfiles + the repo they link into" "$(cat "$g")" "DOTFILES=( .bashrc .zshrc .tmux.conf dotfiles )"
has "secret in an rc file flagged" "$out" ".zshrc seems to set a secret"
eq "history not offered" "$(grep -c bash_history <<<"$out" || true)" 0

c="$T/ws/proj/.devbox.conf"
( f0=$FAILS; . "$c"
  eq "role asked in an empty folder" "$ROLE" none
  eq "conda env" "$CONDA_ENV" perfectsmile
  eq "conda read-only" "$CONDA_MODE" ro
  eq "ro mounts" "${RO_MOUNTS[*]}" "$T/ws/beta $T/data/ds1 $T/extra"
  eq "rw mount with space" "${RW_MOUNTS[0]}" "$T/out new"
  eq "samples" "${SAMPLES[*]}" "$T/data/ds1:5"
  eq "sample glob" "$SAMPLES_GLOB" '*.txp'
  eq "sample seed" "$SAMPLES_SEED" 7
  eq "anonymise command" "$SAMPLES_ANONYMIZE" 'cp -r "$1" "$2"'
  eq "port" "${PORTS[*]}" "127.0.0.1:6006:6006"
  eq "extra domains" "$ALLOW_DOMAINS" "a.example.com b.example.com"
  [ -z "${ENV_SETUP:-}" ] && ok "existing env: no ENV_SETUP" || fail "existing env: no ENV_SETUP"
  [ -z "${ENV_FILE:-}" ] && ok "no env file" || fail "no env file"
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
[ -d "$T/out new" ] && ok "writable folder created" || fail "writable folder created"
has "notes dir not offered" "$(grep -c "ws/notes" <<<"$out" || true)" 0
has "config kept out of git" "$(cat "$T/ws/proj/.git/info/exclude")" "/.devbox.conf"
has "devbox reads it" "$("$DEVBOX" config)" 'GPUS="device=1"'
has "role menu: ml template and none" "$out" "1) ml"

# Second init: machine settings kept unless asked; project re-done with defaults.
before="$(cat "$g")"
printf '%s\n' n "" "" "" "" "" "" "" n "" "" "" "" | "$DEVBOX" init >/dev/null 2>&1 || fail "second init"
eq "machine settings kept" "$(cat "$g")" "$before"
( f0=$FAILS; . "$c"; eq "re-init: default conda env" "$CONDA_ENV" base
  eq "re-init: role menu defaults to the set role" "$ROLE" none; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))

# A project like ml2perfect-smile: environment.yaml + requirements, S3 and Gemini in the code.
p="$T/ws/smile"; mkdir -p "$p"; cd "$p" || exit 1; git init -q
printf 'name: smile\ndependencies:\n  - python=3.10\n  - pip\n' > environment.yaml
echo 'torch==2.5.1' > requirements.txt; echo '-r requirements.txt' > requirements-dev.txt
printf 'import os\nKEY = os.environ["GEMINI_API_KEY"]\nSRC = "s3://ml2datasets/txp/"\n' > fetch.py
git add -A
answers=(
  ""         # conda: Enter = the new project env (no active env, deps listed)
  ""         # build command: the suggested one
  ""         # read-only
  "" "" "" ""   # siblings, data, another ro, writable: none
  y "$T/data/ds1" "" "" "" 2   # samples: Enter = all entries, any name, no seed, links
  ""         # port
  ""         # secrets
  all        # suggested domains: Gemini and S3
  ""         # S3 region: default
  ""         # other domains: none
  ""         # write: yes
)
out="$(printf '%s\n' n "${answers[@]}" | "$DEVBOX" init 2>&1)" || fail "init smile: $out"
has "new env offered" "$out" "a new env for this project, built in a container from: environment.yaml requirements-dev.txt requirements.txt"
has "gemini suggested" "$out" "Gemini API: generativelanguage.googleapis.com"
eq "folder with files: no role menu" "$(grep -c 'Agent setup' <<<"$out" || true)" 0
has "bucket suggested" "$out" "S3 buckets ml2datasets"
( f0=$FAILS; . "$p/.devbox.conf"
  eq "env path" "$CONDA_ENV" "$HOME/.devbox/envs/smile/env"
  eq "env read-only" "$CONDA_MODE" ro
  eq "samples: all entries" "${SAMPLES[*]}" "$T/data/ds1"
  eq "build command" "$ENV_SETUP" 'conda env create -p "$DEVBOX_ENV" -f environment.yaml && "$DEVBOX_ENV/bin/pip" install -r requirements-dev.txt'
  eq "domains" "$ALLOW_DOMAINS" "generativelanguage.googleapis.com s3.eu-west-1.amazonaws.com ml2datasets.s3.eu-west-1.amazonaws.com"
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
has "devbox reads ENV_SETUP" "$("$DEVBOX" config)" 'ENV_SETUP='

# uv projects get a uv build command: from the Makefile's `uv venv` (ml2modules), or uv.lock.
mkdir -p "$T/uvmk" "$T/uvlock"; touch "$T/uvlock/uv.lock"
printf 'setup:\n\tuv venv -p 3.10 $(VENV)\n\tuv pip install -p $(PY) -e %s\n' "'.[dev]'" > "$T/uvmk/Makefile"
# shellcheck disable=SC2030,SC2031  # PROJECT only for the guess
eq "uv Makefile: venv + editable install" "$(PROJECT="$T/uvmk"; . "$ROOT/wizard.sh"; w_setup_guess)" \
  "uv venv -p 3.10 \"\$DEVBOX_ENV\" && uv pip install -p \"\$DEVBOX_ENV/bin/python\" -e \".[dev]\""
# shellcheck disable=SC2030,SC2031
eq "uv.lock: uv sync into the env" "$(PROJECT="$T/uvlock"; . "$ROOT/wizard.sh"; w_setup_guess)" \
  'UV_PROJECT_ENVIRONMENT="$DEVBOX_ENV" uv sync --frozen --all-extras'
done_
