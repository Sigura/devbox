#!/usr/bin/env bash
# devbox init driven by piped answers: machine menus (GPU, allowlist, permissions) and project
# menus (conda, sibling repos, folders, samples, port), then the written config files; the
# defaults of the questions only --advanced asks; flags with -y (nothing asked).
# shellcheck disable=SC1090  # sources the generated .devbox.conf
. "$(dirname "$0")/lib.sh"
echo "test_wizard"

mkdir -p "$T/bin" "$T/ws" "$T/data/ds1" "$T/data/ds2" "$T/extra"
for r in proj alpha beta; do mkdir -p "$T/ws/$r"; (cd "$T/ws/$r" && git init -q); done
mkdir -p "$T/ws/notes" "$T/ws/.hidden"   # not repos: offered too
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "info "*) echo "Runtimes: io.containerd.runc.v2 nvidia runc" ;;
  "image inspect") exit 1 ;;
esac
exit 0
STUB
printf '#!/usr/bin/env bash\nprintf "GPU 0: RTX A6000 (UUID: a)\\nGPU 1: RTX A6000 (UUID: b)\\n"\n' > "$T/bin/nvidia-smi"
chmod +x "$T/bin/"*; export PATH="$T/bin:$PATH" SHELL=/bin/bash
unset CONDA_DEFAULT_ENV
export DEVBOX_IDE_CLIS=""   # editors installed on the test machine add no menu
cd "$T/ws/proj" || exit 1
printf 'ROLE_TEMPLATES=( "ml=%s" )\n' "$T/nowhere" > .devbox.conf   # the role menu needs a template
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
  Anton anton   # the laptop's Host name for this machine (capitals: asked again)
  n          # build image: no
  2          # login: inside the container later
  n          # telegram: no
  2          # empty folder: role none (no agent template)
  1 ""       # Python env: a new one, the suggested command
  ""         # read-only
  2          # sibling: beta (data: --data)
  "$T/extra" ""            # another ro folder (--advanced), done
  "$T/out new" y ""        # writable folder (created), done
  y "$T/data/ds1" abc 5 '*.txp' 7   # samples (abc: asked again)
  1 'cp -r "$1" "$2"'            # anonymised copies, with this command
  6006       # port
  ""         # no secrets file
  "a.example.com  b.example.com"   # other domains (nothing in the repo to suggest)
  ""         # write: yes
)
out="$(printf '%s\n' "${answers[@]}" | "$DEVBOX" init --advanced --data "$T/data/ds1" 2>&1)" || fail "init exit: $out"

g="$HOME/.config/devbox/default.conf"
has "gpu picked" "$(cat "$g")" "GPUS='device=1'"
has "allowlist on" "$(cat "$g")" "FIREWALL=1"
has "never ask" "$(cat "$g")" "CLAUDE_ARGS=--dangerously-skip-permissions"
has "approvals" "$(cat "$g")" "APPROVALS=allow"
has "Claude home apart from host" "$(cat "$g")" "CLAUDE_HOME=devbox"
has "login left for later" "$out" "later: devbox login"
has "shell" "$(cat "$g")" "LOGIN_SHELL=zsh"
has "laptop's Host name" "$(cat "$g")" "SSH_NAME=anton"
has "Host name with capitals: asked again" "$out" "VS Code lowercases it"
has "dotfiles + the repo they link into" "$(cat "$g")" "DOTFILES=( .bashrc .zshrc .tmux.conf dotfiles )"
has "secret in an rc file flagged" "$out" ".zshrc seems to set a secret"
eq "history not offered" "$(grep -c bash_history <<<"$out" || true)" 0

c="$T/ws/proj/.devbox.conf"
( f0=$FAILS; . "$c"
  eq "role asked in an empty folder" "$ROLE" none
  eq "new env" "$CONDA_ENV" "$HOME/.devbox/envs/proj/env"
  eq "new env: python + pip" "$ENV_SETUP" 'conda create -y -p "$DEVBOX_ENV" python pip'
  eq "conda writable by default" "$CONDA_MODE" rw
  eq "ro mounts" "${RO_MOUNTS[*]}" "$T/ws/beta $T/data/ds1 $T/extra"
  eq "rw mount with space" "${RW_MOUNTS[0]}" "$T/out new"
  eq "samples" "${SAMPLES[*]}" "$T/data/ds1:5"
  eq "sample glob" "$SAMPLES_GLOB" '*.txp'
  eq "sample seed" "$SAMPLES_SEED" 7
  eq "anonymise command" "$SAMPLES_ANONYMIZE" 'cp -r "$1" "$2"'
  eq "port" "${PORTS[*]}" "127.0.0.1:6006:6006"
  eq "extra domains" "$ALLOW_DOMAINS" "a.example.com b.example.com"
  [ -z "${ENV_FILE:-}" ] && ok "no env file" || fail "no env file"
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
[ -d "$T/out new" ] && ok "writable folder created" || fail "writable folder created"
has "a plain folder offered" "$out" "$T/ws/notes"
has "a hidden folder offered" "$out" "$T/ws/.hidden"
has "config kept out of git" "$(cat "$T/ws/proj/.git/info/exclude")" "/.devbox.conf"
has "devbox reads it" "$("$DEVBOX" config)" 'GPUS="device=1"'
has "role menu: ml template and none" "$out" "1) ml"
has "says devbox installs its own conda" "$out" "devbox installs its own conda (Miniforge) into a docker volume first"
eq "no host conda envs offered" "$(grep -c 'Conda env to use' <<<"$out" || true)" 0

# Second init: machine settings kept unless asked; project re-done with defaults.
before="$(cat "$g")"
sed -i "1i ROLE_TEMPLATES=( \"ml=$T/nowhere\" )" .devbox.conf
out="$(printf '%s\n' n "" "" "" "" "" "" "" "" "" | "$DEVBOX" init 2>&1)" || fail "second init: $out"
eq "machine settings kept" "$(cat "$g")" "$before"
has "role none: no env, said once" "$out" "Role none: no Python env"
eq "role none: no env menu" "$(grep -c 'Python env inside' <<<"$out" || true)" 0
( f0=$FAILS; . "$c"; eq "re-init: no deps, default no env" "${CONDA_ENV:-}" ""
  eq "re-init: role menu defaults to the set role" "$ROLE" none; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))

# A project like ml2perfect-smile: environment.yaml + requirements, S3 and Gemini in the code.
p="$T/ws/smile"; mkdir -p "$p"; cd "$p" || exit 1; git init -q
printf 'name: smile\ndependencies:\n  - python=3.10\n  - pip\n' > environment.yaml
echo 'torch==2.5.1' > requirements.txt; echo '-r requirements.txt' > requirements-dev.txt
printf 'import os\nKEY = os.environ["GEMINI_API_KEY"]\nSRC = "s3://ml2datasets/txp/"\n' > fetch.py
git add -A
answers=(
  ""         # (role ml: the project env without asking) read-only
  "" ""      # siblings, writable: none
  y "$T/data/ds1" "" "" "" 2   # samples: Enter = all entries, any name, no seed, links
  ""         # port
  ""         # secrets
  all        # suggested domains: Gemini and S3
  ""         # S3 region: default
  ""         # other domains: none
  ""         # write: yes
)
out="$(printf '%s\n' n "${answers[@]}" | "$DEVBOX" init --data "$T/data/ds1" 2>&1)" || fail "init smile: $out"
has "role ml: own env, not asked" "$out" "Role ml: an env for the project at $HOME/.devbox/envs/smile/env, built on the first devbox up from: environment.yaml requirements-dev.txt requirements.txt"
eq "role ml: no env menu" "$(grep -c 'Python env inside' <<<"$out" || true)" 0
has "gemini suggested" "$out" "Gemini API: generativelanguage.googleapis.com"
eq "folder with files: no role menu" "$(grep -c 'Agent setup' <<<"$out" || true)" 0
has "bucket suggested" "$out" "S3 buckets ml2datasets"
( f0=$FAILS; . "$p/.devbox.conf"
  eq "env path" "$CONDA_ENV" "$HOME/.devbox/envs/smile/env"
  eq "env writable by default" "$CONDA_MODE" rw
  eq "samples: all entries" "${SAMPLES[*]}" "$T/data/ds1"
  eq "build command" "$ENV_SETUP" 'conda env create -p "$DEVBOX_ENV" -f environment.yaml && "$DEVBOX_ENV/bin/pip" install -r requirements-dev.txt'
  eq "domains" "$ALLOW_DOMAINS" "generativelanguage.googleapis.com s3.eu-west-1.amazonaws.com ml2datasets.s3.eu-west-1.amazonaws.com"
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
has "devbox reads ENV_SETUP" "$("$DEVBOX" config)" 'ENV_SETUP='

# First run without --advanced: network, permissions, Claude home, shell and dotfiles not asked.
export HOME="$T/home2"; mkdir -p "$HOME"; touch "$HOME/.bashrc" "$HOME/.tmux.conf"
p="$T/ws/gamma"; mkdir -p "$p"; cd "$p" || exit 1; git init -q
answers=(
  ""         # GPU: all
  n 2 n      # build image, login later, telegram
  "" ""      # env read-only, siblings: none
  "" n "" "" ""   # writable, samples, port, secrets, domains
  ""         # write: yes
)
out="$(printf '%s\n' "${answers[@]}" | SHELL=/usr/bin/zsh "$DEVBOX" init 2>&1)" || fail "init defaults: $out"
g="$HOME/.config/devbox/default.conf"
for q in "Containers' network" "When should Claude ask" "Even then" "history, sessions" "Your shell" "Your config to bring" "Another read-only"; do
  eq "not asked: $q" "$(grep -c "$q" <<<"$out" || true)" 0
done
has "defaults said" "$out" "network: allowlist by IP; Claude asks: never, what still asks is approved"
has "default: allowlist" "$(cat "$g")" "FIREWALL=1"
has "default: never ask" "$(cat "$g")" "CLAUDE_ARGS=--dangerously-skip-permissions"
has "default: approve" "$(cat "$g")" "APPROVALS=allow"
has "default: Claude home apart" "$(cat "$g")" "CLAUDE_HOME=devbox"
has "default: your shell" "$(cat "$g")" "LOGIN_SHELL=zsh"
has "default: all your config" "$(cat "$g")" "DOTFILES=( .bashrc .tmux.conf )"
has "data: told about --data" "$out" "devbox up --data DIR"
has "role ml by default" "$("$DEVBOX" config)" 'ROLE="ml"'
eq "no templates: no role menu" "$(grep -c 'Agent setup' <<<"$out" || true)" 0

# Telegram already set up: Enter at the login menu means /login inside the container, not the
# setup-token token (it keeps channels off).
export HOME="$T/home3"; mkdir -p "$HOME/.claude/channels/telegram" "$HOME/.claude/scripts"
echo 'TELEGRAM_BOT_TOKEN=1:x' > "$HOME/.claude/channels/telegram/.env"; touch "$HOME/.claude/scripts/tg-daemon.ts"
p3="$T/ws/delta"; mkdir -p "$p3"; cd "$p3" || exit 1; git init -q
out3="$(printf '%s\n' "" n "" "" "" "" "" n "" "" "" "" | "$DEVBOX" init 2>&1)" || fail "init with Telegram: $out3"
has "tg set up: login default /login" "$out3" "later: devbox login"
eq "tg set up: no setup-token" "$(grep -c 'claude setup-token opens' <<<"$out3" || true)" 0
has "tg set up: not asked again" "$out3" "Telegram is set up already"
export HOME="$T/home2"; cd "$p" || exit 1

# init --advanced on a set-up machine: the current settings are the defaults (Enter keeps them).
printf 'CLAUDE_HOME=container\nLOGIN_SHELL=fish\nFIREWALL=proxy\nSSH_NAME=ws\n' >> "$g"
out="$(printf '%s\n' "" "" "" "" "" "" "" "" n 2 n | "$DEVBOX" init --advanced 2>&1)" || true   # 7 machine questions, Host name; build, login, telegram
has "re-init keeps Claude home" "$(cat "$g")" "CLAUDE_HOME=container"
has "re-init keeps shell" "$(cat "$g")" "LOGIN_SHELL=fish"
has "re-init keeps network" "$(cat "$g")" "FIREWALL=proxy"
has "re-init keeps the Host name" "$(cat "$g")" "SSH_NAME=ws"

# Flags + -y: nothing asked, every answer from the command line.
export HOME="$T/home3"; mkdir -p "$HOME"; touch "$HOME/.bashrc"
p="$T/ws/delta"; mkdir -p "$p"; cd "$p" || exit 1; git init -q
out="$("$DEVBOX" init -y --gpus device=0,1 --network proxy --ask commands --claude-home container --shell fish \
  --dotfiles none --login later --telegram no --conda-env "$T/venv" --conda-mode rw --siblings alpha,nope \
  --data "$T/data/ds2" --rw "$T/extra" --port 8888 --env-file "$HOME/.bashrc" --allow-domains "x.example.com" \
  --ide none --role none </dev/null 2>&1)" || fail "init -y: $out"
eq "-y: no menu shown" "$(grep -cE 'choice \[|numbers \(|\[Y/n\]|\[y/N\]' <<<"$out" || true)" 0
g="$HOME/.config/devbox/default.conf"
( f0=$FAILS; . "$g"
  eq "flag: gpus list quoted for docker" "$GPUS" '"device=0,1"'
  eq "flag: network" "$FIREWALL" proxy
  eq "flag: ask" "$CLAUDE_ARGS" "--permission-mode acceptEdits"
  eq "flag: Claude home" "$CLAUDE_HOME" container
  eq "flag: shell" "$LOGIN_SHELL" fish
  eq "flag: dotfiles none" "${DOTFILES[*]}" ""
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
( f0=$FAILS; . "$p/.devbox.conf"
  eq "flag: conda env (a path)" "$CONDA_ENV" "$T/venv"
  eq "flag: conda mode" "$CONDA_MODE" rw
  eq "flag: siblings + data" "${RO_MOUNTS[*]}" "$T/ws/alpha $T/data/ds2"
  eq "flag: rw" "${RW_MOUNTS[*]}" "$T/extra"
  eq "flag: port" "${PORTS[*]}" "127.0.0.1:8888:8888"
  eq "flag: env file" "$ENV_FILE" "$HOME/.bashrc"
  eq "flag: domains" "$ALLOW_DOMAINS" x.example.com
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
has "unknown sibling skipped" "$out" "no folder nope next to the project"
has "login later" "$out" "later: devbox login"

# uv projects get a uv build command: from the Makefile's `uv venv` (ml2modules), or uv.lock.
mkdir -p "$T/uvmk" "$T/uvlock"; touch "$T/uvlock/uv.lock"
printf 'setup:\n\tuv venv -p 3.10 $(VENV)\n\tuv pip install -p $(PY) -e %s\n' "'.[dev]'" > "$T/uvmk/Makefile"
# shellcheck disable=SC2030,SC2031  # PROJECT only for the guess
eq "uv Makefile: venv + editable install" "$(PROJECT="$T/uvmk"; . "$ROOT/wizard.sh"; w_setup_guess)" \
  "uv venv -p 3.10 \"\$DEVBOX_ENV\" && uv pip install -p \"\$DEVBOX_ENV/bin/python\" -e \".[dev]\""
# shellcheck disable=SC2030,SC2031
eq "uv.lock: uv sync into the env" "$(PROJECT="$T/uvlock"; . "$ROOT/wizard.sh"; w_setup_guess)" \
  'UV_PROJECT_ENVIRONMENT="$DEVBOX_ENV" uv sync --frozen --all-extras'
# A project in ~: every folder next to it is offered but credentials; --siblings all stays the repos.
p="$HOME/nearby"; mkdir -p "$p" "$HOME/weights" "$HOME/.models" "$HOME/.ssh" "$HOME/.aws" "$HOME/repo/.git"
cd "$p" || exit 1; git init -q; touch README.md
# Env mode, folders, writable, then the port: a samples question would take the 7070 instead (no --data here).
out="$(printf '%s\n' n "" "" "" 7070 "" "" "" "" "" "" | "$DEVBOX" init 2>&1)" || fail "init in ~: $out"
has "no --data: no samples question" "$(cat .devbox.conf)" "7070"
has "in ~: weights offered" "$out" ") $HOME/weights"
has "in ~: hidden offered" "$out" ") $HOME/.models"
eq "in ~: no credentials offered" "$(grep -cE "\) $HOME/\.(ssh|aws)$" <<<"$out" || true)" 0
out="$("$DEVBOX" init -y --siblings .ssh,weights </dev/null 2>&1)"
has "--siblings: credentials refused" "$out" ".ssh holds credentials or history; skipped"
( f0=$FAILS; . .devbox.conf; eq "--siblings: any folder" "${RO_MOUNTS[*]}" "$HOME/weights"; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
"$DEVBOX" init -y --siblings all </dev/null >/dev/null 2>&1
( f0=$FAILS; . .devbox.conf; eq "--siblings all: the repos" "${RO_MOUNTS[*]}" "$HOME/repo"; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
done_
