# shellcheck shell=bash
# First-run wizard, sourced by `devbox` for `devbox init` and for `devbox up` on a terminal when a
# config file is missing. Plain prompts (Enter takes the default), so it works over SSH and can be
# driven by piped answers in tests. Writes ~/.config/devbox/default.conf (machine) and
# <project>/.devbox.conf (project); both stay plain bash you can edit later.

GLOBAL_CONF="$HOME/.config/devbox/default.conf"

# Bold headings only on a terminal and without NO_COLOR (https://no-color.org).
w_say()  { if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then printf '\n\033[1m%s\033[0m\n' "$*" >&2; else printf '\n%s\n' "$*" >&2; fi; }
w_note() { printf '  %s\n' "$*" >&2; }
w_ask() {  # w_ask "question" [default] → answer on stdout
  local a; read -r -p "  $1${2:+ [$2]}: " a || a=""; printf '%s' "${a:-${2:-}}"
}
w_yn() {  # w_yn "question" Y|N
  local a; read -r -p "  $1 [$([ "$2" = Y ] && echo Y/n || echo y/N)] " a || a=""
  case "${a:-$2}" in [Yy]*) return 0 ;; *) return 1 ;; esac
}
w_pick() {  # w_pick "question" default-number item... → chosen item on stdout
  local q="$1" d="$2" i a; shift 2
  w_note "$q"
  for i in $(seq $#); do printf '    %d) %s\n' "$i" "${!i}" >&2; done
  while :; do
    read -r -p "  choice [$d]: " a || a=""; a="${a:-$d}"
    [[ $a =~ ^[0-9]+$ ]] && [ "$a" -ge 1 ] && [ "$a" -le $# ] && break
    w_note "enter a number from 1 to $#"
  done
  printf '%s' "${!a}"
}
w_multi() {  # w_multi "question" item... → chosen items, one per line ("1 3", "all" or Enter for none)
  local q="$1" i a n; shift
  [ $# -gt 0 ] || return 0
  w_note "$q"
  for i in $(seq $#); do printf '    %d) %s\n' "$i" "${!i}" >&2; done
  read -r -p "  numbers (e.g. 1 3), all, or Enter for none: " a || a=""
  [ "$a" = all ] && { printf '%s\n' "$@"; return; }
  for n in ${a//,/ }; do
    [[ $n =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le $# ] && printf '%s\n' "${!n}"
  done
}
w_num() {  # w_num "question" default → a whole number, asked again until it is one
  local a
  while :; do
    a="$(w_ask "$1" "$2")"
    [[ $a =~ ^[0-9]+$ ]] && [ "$a" -gt 0 ] && { printf '%s' "$a"; return; }
    w_note "enter a whole number, e.g. $2"
  done
}
w_paths() {  # w_paths "question" → existing folders typed one per line, Enter to finish
  local p
  while :; do
    p="$(w_ask "$1 (Enter to finish)")"; [ -n "$p" ] || break
    p="${p/#\~/$HOME}"
    if [ -d "$p" ]; then readlink -f "$p"
    elif w_yn "$p doesn't exist. Create it?" N; then mkdir -p "$p" && readlink -f "$p"
    fi
  done
}
w_array() {  # w_array NAME item... → NAME=( 'item' ... ) quoted for bash
  local name="$1"; shift
  printf '%s=(' "$name"; [ $# -eq 0 ] || printf ' %q' "$@"; printf ' )\n'
}

# Build command for a new project env, from the files the project has (edited in the menu).
w_setup_guess() {
  local c f py
  # uv projects: a lock file, or a Makefile that makes its venv with uv (ml2modules: make setup)
  if [ -f "$PROJECT/uv.lock" ]; then
    printf '%s' 'UV_PROJECT_ENVIRONMENT="$DEVBOX_ENV" uv sync --frozen --all-extras'; return
  elif grep -qsE '^\s+uv venv' "$PROJECT/Makefile"; then
    py="$(grep -soE 'uv venv +(-p|--python)[ =]*[0-9.]+' "$PROJECT/Makefile" | grep -oE '[0-9.]+$' | head -1)"
    c="uv venv ${py:+-p $py }\"\$DEVBOX_ENV\" && uv pip install -p \"\$DEVBOX_ENV/bin/python\" -e "
    if grep -qsF '.[dev]' "$PROJECT/Makefile"; then c+='".[dev]"'; else c+=.; fi
    printf '%s' "$c"; return
  fi
  if [ -f "$PROJECT/environment.yaml" ] || [ -f "$PROJECT/environment.yml" ]; then
    f=environment.yaml; [ -f "$PROJECT/$f" ] || f=environment.yml
    c="conda env create -p \"\$DEVBOX_ENV\" -f $f"
  else
    c="conda create -y -p \"\$DEVBOX_ENV\" python pip"
  fi
  for f in requirements-dev.txt requirements.txt; do
    [ -f "$PROJECT/$f" ] && { c+=" && \"\$DEVBOX_ENV/bin/pip\" install -r $f"; printf '%s' "$c"; return; }
  done
  if [ -f "$PROJECT/setup.py" ] || [ -f "$PROJECT/pyproject.toml" ]; then c+=" && \"\$DEVBOX_ENV/bin/pip\" install -e ."; fi
  printf '%s' "$c"
}

# Extra hosts for the network allowlist, suggested from what the project's tracked files use
# (S3 buckets, the Gemini API, Hugging Face downloads) → space-separated domains on stdout.
w_domains() {
  local src="" buckets=() picks=() opts=() o region d out=()
  src="$(git -C "$PROJECT" grep -hIE 's3://|boto3|generativelanguage|google\.generativeai|google\.genai|GEMINI_API_KEY|huggingface|transformers|diffusers|timm' 2>/dev/null || true)"
  mapfile -t buckets < <(grep -oE 's3://[a-z0-9][a-z0-9.-]{2,62}' <<<"$src" | cut -c6- | sed 's/\.$//' | sort -u | head -5)
  grep -qE 'generativelanguage|google\.generativeai|google\.genai|GEMINI_API_KEY' <<<"$src" \
    && opts+=("Gemini API: generativelanguage.googleapis.com")
  if [ ${#buckets[@]} -gt 0 ] || grep -q boto3 <<<"$src"; then
    opts+=("S3${buckets[*]:+ buckets ${buckets[*]}} (asks the region)")
  fi
  grep -qE 'huggingface|transformers|diffusers|timm' <<<"$src" \
    && opts+=("Hugging Face model downloads: huggingface.co cdn-lfs.huggingface.co cas-bridge.xethub.hf.co")
  w_say "Network: the allowlist covers Anthropic, Telegram, GitHub, PyPI, PyTorch and conda."
  mapfile -t picks < <(w_multi "The project also seems to use:" "${opts[@]}")
  for o in "${picks[@]}"; do
    case "$o" in
      S3*) region="$(sed -n 's/^region *= *//p' "$HOME/.aws/config" 2>/dev/null | head -1)"
           region="$(w_ask "S3 region" "${region:-eu-west-1}")"
           out+=("s3.$region.amazonaws.com")
           for d in "${buckets[@]}"; do out+=("$d.s3.$region.amazonaws.com"); done ;;
      *) read -ra d <<<"${o#*: }"; out+=("${d[@]}") ;;
    esac
  done
  read -ra d <<<"$(w_ask "Other domains Claude may reach, space-separated (Enter for none)")"
  out+=("${d[@]}")
  printf '%s' "${out[*]}"
}

# Shell and editor config you have, from the usual setups (bash, zsh with oh-my-zsh / powerlevel10k /
# antidote / zim, fish, starship, fzf, tmux with tpm, vim, neovim, eza, atuin) → the picked ones,
# relative to ~, one per line.
# A picked symlink into a dotfiles repo (stow, a bare checkout) also offers that repo's folder,
# since rc files there source their neighbours.
DOTFILE_CANDIDATES=".bashrc .bash_aliases .inputrc .dircolors .zshrc .zshenv .p10k.zsh .oh-my-zsh
  .zsh_plugins.txt .zimrc .zim .config/starship.toml .fzf.bash .fzf.zsh .fzf .tmux.conf .config/tmux
  .tmux .vimrc .vim .editorconfig .config/bat .config/direnv .config/fish .config/nvim .config/eza
  .config/atuin"
w_dotfiles() {
  local have=() picks=() f t top tops=()
  for f in $DOTFILE_CANDIDATES; do [ -e "$HOME/$f" ] && have+=("$f"); done
  [ ${#have[@]} -gt 0 ] || return 0
  mapfile -t picks < <(w_multi "Your config to bring into the containers (read-only; Claude's Bash tool loads your rc file too):" "${have[@]}")
  for f in "${picks[@]}"; do
    t="$(readlink -f "$HOME/$f")"
    [[ $t == "$HOME"/* ]] && [ "$t" != "$HOME/$f" ] || continue
    top="${t#"$HOME"/}"; top="${top%%/*}"
    [[ " ${picks[*]} ${tops[*]} " == *" $top "* ]] || dotfile_secret "$HOME/$top" || tops+=("$top")
  done
  for top in "${tops[@]}"; do
    w_yn "Your config links into $top/ in your home. Bring that folder too?" Y && picks+=("$top")
  done
  for f in "${picks[@]}"; do
    [ -f "$HOME/$f" ] && grep -qsIE '(TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|ACCESS_KEY)[A-Za-z0-9_]*=' "$HOME/$f" \
      && w_note "$f seems to set a secret: anything in it is readable by Claude; move secrets to ENV_FILE"
  done
  printf '%s\n' "${picks[@]}"
}

wizard_global() {
  w_say "Machine settings → $GLOBAL_CONF"
  docker info >/dev/null 2>&1 || die "docker is not reachable: install Docker and add yourself to the docker group (or use rootless Docker)"

  local gpus=none gl=() pick
  if command -v nvidia-smi >/dev/null && mapfile -t gl < <(nvidia-smi -L 2>/dev/null) && [ ${#gl[@]} -gt 0 ]; then
    docker info 2>/dev/null | grep -qi nvidia \
      || w_note "Docker has no NVIDIA runtime yet: install nvidia-container-toolkit, then: sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker"
    pick="$(w_pick "GPUs for containers:" 1 "all GPUs" "${gl[@]}" "no GPU")"
    case "$pick" in
      "all GPUs") gpus=all ;; "no GPU") gpus=none ;;
      *) gpus="\"device=$(sed -n 's/^GPU \([0-9]*\):.*/\1/p' <<<"$pick")\"" ;;
    esac
  else
    w_note "no NVIDIA GPU found (nvidia-smi): containers run without GPU"
  fi

  local fw
  case "$(w_pick "Containers' network (allowlist: Anthropic, Telegram, GitHub, PyPI, conda… plus per-project hosts):" 1 \
      "allowlist by IP, resolved at container start (recommended)" \
      "allowlist by host name through the devbox proxy, every request logged (new)" \
      "open, no limits")" in
    *IP*) fw=1 ;; *proxy*) fw=proxy ;; *) fw=0 ;;
  esac

  local mode args
  mode="$(w_pick "When should Claude ask before acting?" 3 \
    "before every edit and every command" \
    "only before commands; file edits are fine" \
    "never: the container is the safety net (recommended; needs the network allowlist)")"
  case "$mode" in
    before*) args="" ;;
    only*) args="--permission-mode acceptEdits" ;;
    never*) args="--dangerously-skip-permissions"
      [ "$fw" != 0 ] || w_yn "Without the allowlist, Claude could send data anywhere unasked. Still never ask?" N \
        || args="--permission-mode acceptEdits" ;;
  esac
  local appr=""
  if [ "$args" = --dangerously-skip-permissions ]; then
    case "$(w_pick "Even then, some actions still ask (a project's ask rules, guard hooks, risky rm), and nobody may be at the prompt:" 1 \
        "approve them all and log it (recommended)" \
        "refuse them and log it; Claude leaves them to you" \
        "wait for me (devbox attach)")" in
      approve*) appr=allow ;; refuse*) appr=deny ;; *) appr=ask ;;
    esac
  fi

  local home
  case "$(w_pick "Claude's history, sessions and login inside containers:" 1 \
      "separate from the host, shared by all containers (recommended)" \
      "separate for each project container" \
      "the same as on the host (a folder's sessions mix with the host's)")" in
    "separate from"*) home=devbox ;; "separate for"*) home=container ;; *) home=host ;;
  esac

  local shell dots=()
  shell="$(w_pick "Your shell in the containers:" "$(case "${SHELL##*/}" in zsh) echo 2 ;; fish) echo 3 ;; *) echo 1 ;; esac)" bash zsh fish)"
  mapfile -t dots < <(w_dotfiles)

  mkdir -p "$(dirname "$GLOBAL_CONF")"
  {
    echo "# devbox machine settings (devbox init). Projects override these in .devbox.conf."
    echo "GPUS=$gpus"
    echo "FIREWALL=$fw"
    printf 'CLAUDE_ARGS=%q\n' "$args"
    [ -z "$appr" ] || echo "APPROVALS=$appr"
    echo "CLAUDE_HOME=$home"
    echo "LOGIN_SHELL=$shell"
    w_array DOTFILES "${dots[@]}"
  } > "$GLOBAL_CONF"
  # shellcheck disable=SC2034  # globals of devbox, used by tg_setup / up right after
  GPUS="$gpus" FIREWALL="$fw" CLAUDE_ARGS="$args" CLAUDE_HOME="$home" APPROVALS="${appr:-auto}" LOGIN_SHELL="$shell" DOTFILES=("${dots[@]}")
  w_note "saved $GLOBAL_CONF"

  if ! docker image inspect "$IMAGE" >/dev/null 2>&1 && w_yn "Build the devbox image now (a few minutes)?" Y; then build; fi
  if [ "$home" != host ] && [ ! -f "$CLAUDE_LOGIN_ENV" ]; then
    case "$(w_pick "How should containers log in to Claude?" 1 \
        "a long-lived token, made once with claude setup-token (recommended)" \
        "log in inside the container on first attach")" in
      a*) claude_login ;;
      *) w_note "later: devbox login" ;;
    esac
  fi

  if [ -f "$TG_STATE/.env" ] && [ -f "$TG_DAEMON_TS" ]; then
    w_note "Telegram is set up already (devbox tg check)"
  elif w_yn "Set up Telegram now (plugin, bot token, pairing your account)?" Y; then
    tg_setup
  else
    w_note "later: devbox tg setup"
  fi
}

wizard_project() {
  local conf="$PROJECT/.devbox.conf"
  w_say "Project settings for $(basename "$PROJECT") → .devbox.conf"

  # An empty folder starts with a role's agent template (.claude/: hooks, skills, settings).
  local role="" roles=() r rdef=1
  if [ -z "${ROLE_GIVEN:-}" ] && [ ${#ROLE_TEMPLATES[@]} -gt 0 ] && project_clean; then
    mapfile -t roles < <(role_names); roles+=(none)
    for r in "${!roles[@]}"; do [ "${roles[$r]}" != "$ROLE" ] || rdef=$((r + 1)); done
    role="$(w_pick "The folder is empty. Agent setup to start with (.claude/ hooks, skills, settings from the role's template):" "$rdef" "${roles[@]}")"
    ROLE="$role"
  fi

  local env="" cmode=ro envs=() def=1 i setup="" deps new
  deps="$(env_files)"
  new="a new env for this project, built in a container from: ${deps:-nothing yet}"
  if command -v conda >/dev/null; then
    mapfile -t envs < <(conda env list 2>/dev/null | awk '!/^#/ && NF && $1 !~ /^\// {print $1}')
    def=0; for i in "${!envs[@]}"; do [ "${envs[$i]}" = "${CONDA_DEFAULT_ENV:-}" ] && def=$((i + 1)); done
    # No active env to reuse, but the project lists its deps: building its own env is the better default.
    [ "$def" -gt 0 ] || { if [ -n "$deps" ]; then def=$((${#envs[@]} + 1)); else def=1; fi; }
  fi
  if [ ${#envs[@]} -gt 0 ]; then
    env="$(w_pick "Conda env to use inside the container:" "$def" "${envs[@]}" "$new")"
    if [ "$env" = "$new" ]; then
      env="$HOME/.devbox/envs/$(basename "$PROJECT")/env"
      w_note "It is built at $env by a container with the network allowlist, so install scripts"
      w_note "never run on the host. devbox up/job rebuild it when these files change: $ENV_SETUP_FILES"
      setup="$(w_ask 'Command that builds it ($DEVBOX_ENV is the env path)' "$(w_setup_guess)")"
    fi
    [ "$env" = base ] || case "$(w_pick "Can Claude install packages into $(basename "$env")?" 1 \
        "no, read-only (recommended; ${setup:+rebuilt from the project files, }clone the env first if it needs installs)" "yes, writable")" in
      yes*) cmode=rw ;;
    esac
  else
    w_note "no conda found: the container uses system Python"
  fi

  local sib=() ro=() rw=() d
  for d in "$(dirname "$PROJECT")"/*/; do
    d="${d%/}"; [ "$d" != "$PROJECT" ] && [ -d "$d/.git" ] && sib+=("$d")
  done
  mapfile -t ro < <(w_multi "Sibling repos the project reads (mounted read-only):" "${sib[@]}")
  local data=()
  local root
  for root in ${DEVBOX_DATA_ROOTS:-/mnt /data /datasets}; do
    for d in "$root"/*/; do [ -d "$d" ] && data+=("${d%/}"); done
  done
  mapfile -t -O "${#ro[@]}" ro < <(w_multi "Data folders (mounted read-only):" "${data[@]}")
  mapfile -t -O "${#ro[@]}" ro < <(w_paths "Another read-only folder")
  mapfile -t rw < <(w_paths "Writable folder for outputs, e.g. full dataset builds")

  local samples="" sglob='*' sseed="" sanon=""
  if w_yn "Fill inputs/samples with samples from a dataset to develop on?" N; then
    local sdir n last=""
    [ ${#ro[@]} -eq 0 ] || last="${ro[${#ro[@]}-1]}"
    sdir="$(w_ask "Dataset folder" "$last")"; sdir="${sdir/#\~/$HOME}"
    if [ -d "$sdir" ]; then
      while n="$(w_ask "How many random samples (Enter for all)")"; [ -n "$n" ] && ! [[ $n =~ ^[0-9]+$ && $n -gt 0 ]]; do
        w_note "enter a whole number, e.g. 100, or Enter for all"
      done
      sglob="$(w_ask "Which entries count as a sample (glob)" '*')"
      sseed="$(w_ask "Seed, so everyone gets the same pick (Enter for random)")"
      samples="$(readlink -f "$sdir")${n:+:$n}"
      w_note "Anything Claude reads goes to the API. Patient data must be anonymised first."
      if [[ $(readlink -f "$sdir")/ != "$PROJECT"/* ]] \
         && [[ "$(w_pick "How should Claude see these samples?" 1 \
               "anonymised copies made by your script; the dataset stays outside (recommended for patient data)" \
               "as they are (read-only links into the dataset)")" == anon* ]]; then
        sanon="$(w_ask 'Command that anonymises one sample; gets IN and OUT as $1 $2' 'python scripts/anonymize.py "$1" "$2"')"
      fi
    else
      w_note "$sdir is not a folder; skipped (devbox samples DIR:N later)"
    fi
  fi

  local ports=() p
  p="$(w_ask "Port to forward to localhost, e.g. 6006 for TensorBoard (Enter for none)")"
  [[ $p =~ ^[0-9]+$ ]] && ports+=("127.0.0.1:$p:$p")
  local envf
  envf="$(w_ask "File with secrets as KEY=value, e.g. ~/.config/devbox/secrets.env (Enter for none)")"
  envf="${envf/#\~/$HOME}"
  [ -z "$envf" ] || [ -f "$envf" ] || { w_note "$envf not found; skipped"; envf=""; }
  local domains="" ide
  [ "$FIREWALL" = 0 ] || domains="$(w_domains)"
  ide="$(w_ide)"

  local out
  out="$(
    echo "# devbox settings for this project (devbox init). Plain bash; see devbox.conf.example."
    [ -z "$role" ] || echo "ROLE=$role"
    [ -z "$env" ] || { printf 'CONDA_ENV=%q\n' "$env"; echo "CONDA_MODE=$cmode"; }
    [ -z "$setup" ] || printf 'ENV_SETUP=%q\n' "$setup"
    w_array RO_MOUNTS "${ro[@]}"
    w_array RW_MOUNTS "${rw[@]}"
    if [ -n "$samples" ]; then
      w_array SAMPLES "$samples"; printf 'SAMPLES_GLOB=%q\n' "$sglob"
      [ -z "$sanon" ] || printf 'SAMPLES_ANONYMIZE=%q\n' "$sanon"
      [ -z "$sseed" ] || printf 'SAMPLES_SEED=%q\n' "$sseed"
    fi
    w_array PORTS "${ports[@]}"
    [ -z "$envf" ] || printf 'ENV_FILE=%q\n' "$envf"
    [ -z "$domains" ] || printf 'ALLOW_DOMAINS=%q\n' "$domains"
    [ -z "$ide" ] || printf 'IDE_EXTENSIONS=%q\n' "$ide"
  )"
  w_say "Settings for $(basename "$PROJECT"):"; sed 's/^/    /' <<<"$out" >&2
  w_yn "Write them to .devbox.conf?" Y || { w_note "nothing written"; return 1; }
  printf '%s\n' "$out" > "$conf"
  if [ -d "$PROJECT/.git" ]; then
    local x="$PROJECT/.git/info/exclude"; mkdir -p "$(dirname "$x")"
    for p in /.devbox.conf /.devbox/; do grep -qxF "$p" "$x" 2>/dev/null || echo "$p" >> "$x"; done
  fi
  w_note "saved $conf (kept out of git)"
}

# `devbox init`: both parts; existing machine settings are only changed when you say so.
wizard_init() {
  if [ ! -f "$GLOBAL_CONF" ] || w_yn "Change the machine settings too?" N; then wizard_global; fi
  wizard_project
}
