# shellcheck shell=bash
# First-run wizard, sourced by `devbox` for `devbox init` and for `devbox up` on a terminal when a
# config file is missing. Plain prompts (Enter takes the default), so it works over SSH and can be
# driven by piped answers in tests. Writes ~/.config/devbox/default.conf (machine) and
# <project>/.devbox.conf (project); both stay plain bash you can edit later. Setup flags of
# up/restart/init answer questions instead (devbox up --help), and a second `devbox init` offers the
# current settings as the defaults.

# Which questions are asked: a flag's answer (ANS, the A_* lists) is never asked again; -y takes the
# default of every other one; questions marked advanced are asked only with --advanced.
w_flag() { [ -n "${ANS[$1]+x}" ]; }
w_asks() { [ "$YES" = 0 ] && { [ "${1:-}" != advanced ] || [ "$ADVANCED" = 1 ]; }; }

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
# relative to ~, one per line. `w_dotfiles ask` asks; all, none or a list (--dotfiles) don't.
# A picked symlink into a dotfiles repo (stow, a bare checkout) also brings that repo's folder
# (asked in the menu), since rc files there source their neighbours.
DOTFILE_CANDIDATES=".bashrc .bash_aliases .inputrc .dircolors .zshrc .zshenv .p10k.zsh powerlevel10k .oh-my-zsh
  .zsh_plugins.txt .zimrc .zim .config/starship.toml .fzf.bash .fzf.zsh .fzf .tmux.conf .config/tmux
  .tmux .vimrc .vim .editorconfig .config/bat .config/direnv .config/fish .config/nvim .config/eza
  .config/atuin"
w_dotfiles() {
  local have=() picks=() f t top tops=()
  for f in $DOTFILE_CANDIDATES; do [ -e "$HOME/$f" ] && have+=("$f"); done
  case "$1" in
    ask)  [ ${#have[@]} -gt 0 ] || return 0
          mapfile -t picks < <(w_multi "Your config to bring into the containers (read-only; Claude's Bash tool loads your rc file too):" "${have[@]}") ;;
    all)  picks=("${have[@]}") ;;
    none) return 0 ;;
    *)    read -ra picks <<<"${1//,/ }" ;;   # as given; ones missing on a machine are skipped at start
  esac
  for f in "${picks[@]}"; do
    t="$(readlink -f "$HOME/$f")"
    [[ $t == "$HOME"/* ]] && [ "$t" != "$HOME/$f" ] || continue
    top="${t#"$HOME"/}"; top="${top%%/*}"
    [[ " ${picks[*]} ${tops[*]} " == *" $top "* ]] || dotfile_secret "$HOME/$top" || tops+=("$top")
  done
  for top in "${tops[@]}"; do
    [ "$1" != ask ] || w_yn "Your config links into $top/ in your home. Bring that folder too?" Y && picks+=("$top")
  done
  for f in "${picks[@]}"; do
    [ -f "$HOME/$f" ] && grep -qsIE '(TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|ACCESS_KEY)[A-Za-z0-9_]*=' "$HOME/$f" \
      && w_note "$f seems to set a secret: anything in it is readable by Claude; move secrets to ENV_FILE"
  done
  [ ${#picks[@]} -eq 0 ] || printf '%s\n' "${picks[@]}"
}

# Folders next to the project, hidden ones too, but never credentials or history (dotfile_secret):
# `w_siblings ask` asks; none or NAME,NAME (--siblings) don't. all, unattended, takes only the git repos:
# next to a project in ~, every folder would be all of your home.
w_siblings() {
  local d n sib=() repos=() up; up="$(dirname "$PROJECT")"
  for d in "$up"/*/ "$up"/.[!.]*/; do
    d="${d%/}"
    [ -d "$d" ] && [ "$d" != "$PROJECT" ] || continue
    if dotfile_secret "$d" || dotfile_secret "$(readlink -f "$d")"; then continue; fi
    sib+=("$d"); [ ! -e "$d/.git" ] || repos+=("$d")
  done
  case "$1" in
    ask)  w_multi "Folders next to the project it reads: repos, weights, data (mounted read-only):" "${sib[@]}" ;;
    all)  [ ${#repos[@]} -eq 0 ] || printf '%s\n' "${repos[@]}" ;;
    none) ;;
    *)    for n in ${1//,/ }; do
            d="$up/$n"
            if [ ! -d "$d" ]; then w_note "--siblings: no folder $n next to the project; skipped"
            elif dotfile_secret "$d" || dotfile_secret "$(readlink -f "$d")"; then w_note "--siblings: $n holds credentials or history; skipped"
            else printf '%s\n' "$d"; fi
          done ;;
  esac
}

wizard_global() {
  w_say "Machine settings → $GLOBAL_CONF"
  docker info >/dev/null 2>&1 || die "docker is not reachable: install Docker and add yourself to the docker group (or use rootless Docker)"
  # A second `devbox init` offers the current settings as the defaults; the first run, the recommended ones.
  local again=0 d i n; [ -f "$GLOBAL_CONF" ] && again=1

  local gpus=none gl=() pick
  if w_flag gpus; then gpus="${ANS[gpus]}"
  elif command -v nvidia-smi >/dev/null && mapfile -t gl < <(nvidia-smi -L 2>/dev/null) && [ ${#gl[@]} -gt 0 ]; then
    docker info 2>/dev/null | grep -qi nvidia \
      || w_note "Docker has no NVIDIA runtime yet: install nvidia-container-toolkit, then: sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker"
    gpus="$GPUS"
    if w_asks; then
      d=1; [ "$GPUS" != none ] || d=$((${#gl[@]} + 2))
      for i in "${!gl[@]}"; do
        n="$(sed -n 's/^GPU \([0-9]*\):.*/\1/p' <<<"${gl[$i]}")"; [ "${GPUS//\"/}" != "device=$n" ] || d=$((i + 2))
      done
      pick="$(w_pick "GPUs for containers:" "$d" "all GPUs" "${gl[@]}" "no GPU")"
      case "$pick" in
        "all GPUs") gpus=all ;; "no GPU") gpus=none ;;
        *) gpus="device=$(sed -n 's/^GPU \([0-9]*\):.*/\1/p' <<<"$pick")" ;;
      esac
    fi
  else
    w_note "no NVIDIA GPU found (nvidia-smi): containers run without GPU"
  fi

  local fw="$FIREWALL"
  if w_flag network; then fw="${ANS[network]}"
  elif w_asks advanced; then
    case "$FIREWALL" in proxy) d=2 ;; 0) d=3 ;; *) d=1 ;; esac
    case "$(w_pick "Containers' network (allowlist: Anthropic, Telegram, GitHub, PyPI, conda… plus per-project hosts):" "$d" \
        "allowlist by IP, resolved at container start (recommended)" \
        "allowlist by host name through the devbox proxy, every request logged (new)" \
        "open, no limits")" in
      *IP*) fw=1 ;; *proxy*) fw=proxy ;; *) fw=0 ;;
    esac
  fi

  local args mode
  if [ $again = 1 ]; then args="$CLAUDE_ARGS"
  elif [ "$fw" = 0 ]; then args="--permission-mode acceptEdits"
  else args=--dangerously-skip-permissions; fi
  if w_flag ask; then args="${ANS[ask]}"
  elif w_asks advanced; then
    case "$args" in "") d=1 ;; *acceptEdits*) d=2 ;; *) d=3 ;; esac
    mode="$(w_pick "When should Claude ask before acting?" "$d" \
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
  elif [ "$fw" = 0 ] && [ "$args" = --dangerously-skip-permissions ]; then
    args="--permission-mode acceptEdits"   # never asking needs the allowlist, unless --ask never says so
  fi
  local appr=""
  if w_flag approvals; then appr="${ANS[approvals]}"
  elif [ "$args" = --dangerously-skip-permissions ]; then
    appr="$APPROVALS"; [ "$appr" != auto ] || appr=allow
    if w_asks advanced; then
      case "$appr" in deny) d=2 ;; ask) d=3 ;; *) d=1 ;; esac
      case "$(w_pick "Even then, some actions still ask (a project's ask rules, guard hooks, risky rm), and nobody may be at the prompt:" "$d" \
          "approve them all and log it (recommended)" \
          "refuse them and log it; Claude leaves them to you" \
          "wait for me (devbox attach)")" in
        approve*) appr=allow ;; refuse*) appr=deny ;; *) appr=ask ;;
      esac
    fi
  fi

  local home="$CLAUDE_HOME"
  if w_flag claude_home; then home="${ANS[claude_home]}"
  elif w_asks advanced; then
    case "$CLAUDE_HOME" in container) d=2 ;; host) d=3 ;; *) d=1 ;; esac
    case "$(w_pick "Claude's history, sessions and login inside containers:" "$d" \
        "separate from the host, shared by all containers (recommended)" \
        "separate for each project container" \
        "the same as on the host (a folder's sessions mix with the host's)")" in
      "separate from"*) home=devbox ;; "separate for"*) home=container ;; *) home=host ;;
    esac
  fi

  local shell="${SHELL##*/}" dots=()
  [ $again = 0 ] || shell="$LOGIN_SHELL"
  case "$shell" in bash|zsh|fish) ;; *) shell=bash ;; esac
  if w_flag shell; then shell="${ANS[shell]}"
  elif w_asks advanced; then
    shell="$(w_pick "Your shell in the containers:" "$(case "$shell" in zsh) echo 2 ;; fish) echo 3 ;; *) echo 1 ;; esac)" bash zsh fish)"
  fi
  if w_flag dotfiles; then mapfile -t dots < <(w_dotfiles "${ANS[dotfiles]}")
  elif w_asks advanced; then mapfile -t dots < <(w_dotfiles ask)
  elif [ $again = 1 ]; then dots=("${DOTFILES[@]}")
  else mapfile -t dots < <(w_dotfiles all); fi
  # devbox code in a Remote-SSH window goes through the laptop's Host for this machine.
  local sshn="$SSH_NAME"
  if w_flag ssh_name; then sshn="${ANS[ssh_name]}"
  elif w_asks advanced; then
    while :; do
      sshn="$(w_ask "This machine's name in your laptop's ~/.ssh/config (Host; for devbox code in a Remote-SSH window)" "${SSH_NAME:-$(hostname -s)}")"
      ssh_name_ok "$sshn" && break
      w_note "lowercase letters, digits, . _ - (VS Code lowercases it)"
    done
    [ "$sshn" != "$(hostname -s)" ] || sshn=""
  fi

  if ! w_asks advanced; then
    local net asks hm
    case "$fw" in 1) net="allowlist by IP" ;; proxy) net="allowlist through the proxy" ;; *) net=open ;; esac
    case "$args" in
      "") asks="before every edit and command" ;;
      *acceptEdits*) asks="before commands" ;;
      *) asks=never; case "$appr" in allow) asks+=", what still asks is approved" ;; deny) asks+=", what still asks is refused" ;; ask) asks+=", what still asks waits for you" ;; esac ;;
    esac
    case "$home" in devbox) hm="separate from the host, shared by the containers" ;; container) hm="one per container" ;; *) hm="the host's" ;; esac
    w_note "Set without asking (devbox init --advanced asks; flags: devbox up --help):"
    w_note "  network: $net; Claude asks: $asks"
    w_note "  Claude's history and login: $hm"
    w_note "  shell: $shell; your config, read-only: ${dots[*]:-none}"
  fi

  mkdir -p "$(dirname "$GLOBAL_CONF")"
  {
    echo "# devbox machine settings (devbox init). Projects override these in .devbox.conf."
    echo "GPUS='$gpus'"
    echo "FIREWALL=$fw"
    printf 'CLAUDE_ARGS=%q\n' "$args"
    [ -z "$appr" ] || echo "APPROVALS=$appr"
    echo "CLAUDE_HOME=$home"
    echo "LOGIN_SHELL=$shell"
    w_array DOTFILES "${dots[@]}"
    [ -z "$sshn" ] || echo "SSH_NAME=$sshn"
  } > "$GLOBAL_CONF"
  # shellcheck disable=SC2034  # globals of devbox, used by tg_setup / up right after
  GPUS="$gpus" FIREWALL="$fw" CLAUDE_ARGS="$args" CLAUDE_HOME="$home" APPROVALS="${appr:-auto}" LOGIN_SHELL="$shell" DOTFILES=("${dots[@]}") SSH_NAME="$sshn"
  w_note "saved $GLOBAL_CONF"

  if ! docker image inspect "$IMAGE" >/dev/null 2>&1 && { ! w_asks || w_yn "Build the devbox image now (a few minutes)?" Y; }; then build; fi
  if [ "$home" != host ] && [ ! -f "$CLAUDE_LOGIN_ENV" ]; then
    # The setup-token token can't load an organization's policy, so it keeps Telegram channels off
    # (and overrides a later /login): with Telegram set up, /login in the container is the default.
    local login=token def=1
    [ ! -f "$TG_STATE/.env" ] || { login=later def=2; }
    if w_flag login; then login="${ANS[login]}"
    elif w_asks; then
      case "$(w_pick "How should containers log in to Claude?" "$def" \
          "a long-lived token, made once with claude setup-token (no Telegram: it keeps channels off)" \
          "/login inside the container on first attach, once per machine (needed for Telegram)")" in
        a*) login=token ;; *) login=later ;;
      esac
    fi
    if [ "$login" = token ]; then claude_login; else w_note "later: devbox login"; fi
  fi

  if [ -f "$TG_STATE/.env" ] && [ -f "$TG_DAEMON_TS" ]; then
    w_note "Telegram is set up already (devbox tg check)"
  elif if w_flag telegram; then [ "${ANS[telegram]}" = yes ]; else ! w_asks || w_yn "Set up Telegram now (plugin, bot token, pairing your account)?" Y; fi; then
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
  if [ -z "$ROLE_GIVEN" ] && w_asks && [ ${#ROLE_TEMPLATES[@]} -gt 0 ] && project_clean; then
    mapfile -t roles < <(role_names); roles+=(none)
    for r in "${!roles[@]}"; do [ "${roles[$r]}" != "$ROLE" ] || rdef=$((r + 1)); done
    role="$(w_pick "The folder is empty. Agent setup to start with (.claude/ hooks, skills, settings from the role's template):" "$rdef" "${roles[@]}")"
    ROLE="$role"
  fi
  [ -z "$ROLE_GIVEN" ] || role="$ROLE"   # --role: kept, it also decides the conda env below
  [ -n "$role" ] || [ "$ROLE" = ml ] || role="$ROLE"   # a role set before survives a re-init

  # Every conda env is built with devbox's own conda (~/.devbox/conda, installed on the first build
  # that needs it); the host's conda and its envs are never used.
  local env="" cmode="$CONDA_MODE" setup="" deps new path conda_note=""
  deps="$(env_files)"
  new="a new env for this project, built in a container from: ${deps:-python + pip}"
  path="$HOME/.devbox/envs/$(basename "$PROJECT")/env"
  conda_ready || conda_note="  devbox installs its own conda (Miniforge) into a docker volume first, once for this machine (nothing on the host; your own conda isn't used)."
  if w_flag conda_env || w_flag env_setup; then
    env="${ANS[conda_env]:-new}"
    case "$env" in
      new)  env="$path"; setup="${ANS[env_setup]:-$(w_setup_guess)}" ;;
      none) env="" ;;
    esac
  elif [ "$ROLE" = ml ] && ! w_asks advanced; then
    # Role ml: the project's own env, built on the first up.
    env="$path"; setup="$(w_setup_guess)"
    w_note "Role ml: an env for the project at $env, built on the first devbox up from: ${deps:-python + pip}"
    w_note "  ($setup; --conda-env none for no env, --advanced asks)"
  elif [ "$ROLE" != ml ] && ! w_asks advanced; then
    w_note "Role ${ROLE:-none}: no Python env, the image's Python (--conda-env new builds one, --advanced asks)"
  elif w_asks; then
    # The project's own env is the default when it lists its deps.
    case "$(w_pick "Python env inside the container:" "$([ -n "$deps" ] && echo 1 || echo 2)" "$new" \
        "none: the image's Python (a .venv you make in the project works too)")" in
      none*) ;;
      *) env="$path"
         w_note "It is built at $env by a container with the network allowlist, so install scripts"
         w_note "never run on the host. devbox up/job rebuild it when these files change: $ENV_SETUP_FILES"
         setup="$(w_ask 'Command that builds it ($DEVBOX_ENV is the env path)' "$(w_setup_guess)")" ;;
    esac
  fi
  [[ $setup != *conda* ]] || [ -z "$conda_note" ] || w_note "$conda_note"
  if [ -n "$env" ]; then
    if w_flag conda_mode; then cmode="${ANS[conda_mode]}"
    elif w_asks; then
      case "$(w_pick "Can Claude install packages into $(basename "$env")?" "$([ "$CONDA_MODE" = ro ] && echo 2 || echo 1)" \
          "yes, writable (recommended; only its docker volume${setup:+, gone on a rebuild, so lasting deps go in the project files})" "no, read-only")" in
        yes*) cmode=rw ;;
        *)    cmode=ro ;;
      esac
    fi
  fi

  local ro=() rw=()
  if w_flag siblings; then mapfile -t ro < <(w_siblings "${ANS[siblings]}")
  elif w_asks; then mapfile -t ro < <(w_siblings ask); fi
  if [ ${#A_DATA[@]} -gt 0 ]; then ro+=("${A_DATA[@]}")
  elif [ "$ROLE" = ml ]; then w_note "data folders are mounted read-only with: devbox up --data DIR (repeatable)"; fi
  w_asks advanced && mapfile -t -O "${#ro[@]}" ro < <(w_paths "Another read-only folder")
  if [ ${#A_RW[@]} -gt 0 ]; then rw=("${A_RW[@]}")
  elif w_asks; then mapfile -t rw < <(w_paths "Writable folder for outputs, e.g. full dataset builds"); fi

  local samples=() sglob="$SAMPLES_GLOB" sseed="$SAMPLES_SEED" sanon="${ANS[anon]:-}"
  if [ ${#SAMPLES[@]} -gt 0 ]; then samples=("${SAMPLES[@]}")   # --samples on the command line
  elif w_asks && { [ "$ROLE" = ml ] || w_asks advanced; } && w_yn "Fill inputs/samples with samples from a dataset to develop on?" N; then
    local sdir n last=""
    [ ${#ro[@]} -eq 0 ] || last="${ro[${#ro[@]}-1]}"
    sdir="$(w_ask "Dataset folder" "$last")"; sdir="${sdir/#\~/$HOME}"
    if [ -d "$sdir" ]; then
      while n="$(w_ask "How many random samples (Enter for all)")"; [ -n "$n" ] && ! [[ $n =~ ^[0-9]+$ && $n -gt 0 ]]; do
        w_note "enter a whole number, e.g. 100, or Enter for all"
      done
      sglob="$(w_ask "Which entries count as a sample (glob)" '*')"
      sseed="$(w_ask "Seed, so everyone gets the same pick (Enter for random)")"
      samples=("$(readlink -f "$sdir")${n:+:$n}")
      w_note "Anything Claude reads goes to the API. Patient data must be anonymised first."
      if [ -z "$sanon" ] && [[ $(readlink -f "$sdir")/ != "$PROJECT"/* ]] \
         && [[ "$(w_pick "How should Claude see these samples?" 1 \
               "anonymised copies made by your script; the dataset stays outside (recommended for patient data)" \
               "as they are (read-only links into the dataset)")" == anon* ]]; then
        sanon="$(w_ask 'Command that anonymises one sample; gets IN and OUT as $1 $2' 'python scripts/anonymize.py "$1" "$2"')"
      fi
    else
      w_note "$sdir is not a folder; skipped (devbox samples DIR:N later)"
    fi
  fi

  local ports=("${A_PORTS[@]}") p
  if [ ${#ports[@]} -eq 0 ] && w_asks; then
    p="$(w_ask "Port to forward to localhost, e.g. 6006 for TensorBoard (Enter for none)")"
    [[ $p =~ ^[0-9]+$ ]] && ports+=("127.0.0.1:$p:$p")
  fi
  local envf="${ANS[env_file]:-}"
  if ! w_flag env_file && w_asks; then
    envf="$(w_ask "File with secrets as KEY=value, e.g. ~/.config/devbox/secrets.env (Enter for none)")"
    envf="${envf/#\~/$HOME}"
    [ -z "$envf" ] || [ -f "$envf" ] || { w_note "$envf not found; skipped"; envf=""; }
  fi
  local domains="${ANS[domains]:-}" ide=""
  if ! w_flag domains && [ "$FIREWALL" != 0 ] && w_asks; then domains="$(w_domains)"; fi
  case "${ANS[ide]-}" in
    "") if w_asks advanced; then ide="$(w_ide ask)"; else ide="$(w_ide project)"; fi ;;
    none) ;;
    all|project) ide="$(w_ide "${ANS[ide]}")" ;;
    *) ide="${ANS[ide]}" ;;
  esac

  local out
  out="$(
    echo "# devbox settings for this project (devbox init). Plain bash; see devbox.conf.example."
    [ -z "$role" ] || echo "ROLE=$role"
    [ -z "$env" ] || { printf 'CONDA_ENV=%q\n' "$env"; echo "CONDA_MODE=$cmode"; }
    [ -z "$setup" ] || printf 'ENV_SETUP=%q\n' "$setup"
    w_array RO_MOUNTS "${ro[@]}"
    w_array RW_MOUNTS "${rw[@]}"
    if [ ${#samples[@]} -gt 0 ]; then
      w_array SAMPLES "${samples[@]}"; printf 'SAMPLES_GLOB=%q\n' "$sglob"
      [ -z "$SAMPLES_N" ] || printf 'SAMPLES_N=%q\n' "$SAMPLES_N"
      [ "$SAMPLES_COPY" = 0 ] || echo "SAMPLES_COPY=1"
      [ -z "$sanon" ] || printf 'SAMPLES_ANONYMIZE=%q\n' "$sanon"
      [ -z "$sseed" ] || printf 'SAMPLES_SEED=%q\n' "$sseed"
    fi
    w_array PORTS "${ports[@]}"
    [ -z "$envf" ] || printf 'ENV_FILE=%q\n' "$envf"
    [ -z "$domains" ] || printf 'ALLOW_DOMAINS=%q\n' "$domains"
    [ -z "$ide" ] || printf 'IDE_EXTENSIONS=%q\n' "$ide"
  )"
  w_say "Settings for $(basename "$PROJECT"):"; sed 's/^/    /' <<<"$out" >&2
  if w_asks && ! w_yn "Write them to .devbox.conf?" Y; then w_note "nothing written"; return 1; fi
  printf '%s\n' "$out" > "$conf"
  conf_exclude
  w_note "saved $conf (kept out of git)"
}

# `devbox init`: both parts; existing machine settings change when you say so (or a machine flag,
# or --advanced, asks for it). The menus then offer the current settings as the defaults.
wizard_init() {
  local k machine=0
  for k in gpus network ask approvals claude_home shell dotfiles ssh_name login telegram; do w_flag "$k" && machine=1; done
  [ "$ADVANCED" = 0 ] || machine=1
  if [ ! -f "$GLOBAL_CONF" ] || [ $machine = 1 ] || { w_asks && w_yn "Change the machine settings too?" N; }; then wizard_global; fi
  wizard_project
}
