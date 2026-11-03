# shellcheck shell=bash
# Setup answers: options of up/restart/init, role templates, saving answers to the config files. Sourced by devbox.

# `val OPT "${2:-}" WHAT`: dies with a usage hint when OPT got no value.
val() { [ -n "$2" ] || die "$1 needs ${3:-a value} (devbox $cmd --help)"; }

# Setup options are words, checked here: `pick_word OPT VALUE word=setting...` → the setting.
pick_word() {
  local o="$1" v="$2" w words=""; shift 2
  for w; do words+="${words:+|}${w%%=*}"; [ "${w%%=*}" != "$v" ] || { printf '%s' "${w#*=}"; return 0; }; done
  die "$o takes $words"
}
# GPUS for --gpus (up and job): all, none, a count, device=1, device=0,1 (a list quoted for docker's CSV).
gpus_value() {
  [[ $2 =~ ^(all|none|[0-9]+|\"?device=[A-Za-z0-9,:-]+\"?)$ ]] || die "$1 takes all, none, a count or device=0,1"
  if [[ $2 == device=*,* ]]; then printf '"%s"' "$2"; else printf '%s' "$2"; fi
}
# --conda-env: new, none, or an env folder. A name meant an env of the host's conda, which devbox
# no longer uses, so it gets the way to the same result instead.
conda_env_value() {
  local p r
  case "$1" in
    new|none) printf '%s' "$1"; return 0 ;;
    */*|.*|~*) p="$(readlink -m "${1/#\~/$HOME}")" ;;
    *) die "--conda-env $1: devbox no longer uses your own conda, so its envs can't be reused; --conda-env new builds the project its own from environment.yaml / requirements*.txt (your env stays as it is)" ;;
  esac
  ! r="$(host_conda_of "$p")" || die "--conda-env $1 is inside your own conda ($r), which devbox no longer mounts; --conda-env new builds the project its own"
  printf '%s' "$p"
}
dir_value() { [ -d "${2/#\~/$HOME}" ] || die "$1: no folder ${2}"; readlink -f "${2/#\~/$HOME}"; }

# Parses up/restart/init/samples options into globals. ANS[key] and the A_* lists hold setup answers.
RESUME="" REST=() REBUILD=0 ROLE_GIVEN="" ADVANCED=0 A_DATA=() A_RW=() A_PORTS=()
declare -A ANS=()
parse_opts() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --continue)        RESUME=--continue ;;
      --resume)          val "$1" "${2:-}" "a session ID"; RESUME="--resume $2"; shift ;;
      --samples)         val "$1" "${2:-}" "DIR[:N]"; SAMPLES+=("$2"); shift ;;
      --samples-n)       val "$1" "${2:-}" "a number"; SAMPLES_N="$2"; shift ;;
      --samples-glob)    val "$1" "${2:-}" "a glob, e.g. '*.txp'"; SAMPLES_GLOB="$2"; shift ;;
      --samples-seed)    val "$1" "${2:-}" "a seed"; SAMPLES_SEED="$2"; shift ;;
      --samples-copy)    SAMPLES_COPY=1 ;;
      --samples-refresh) SAMPLES_REFRESH=1 ;;
      --rebuild)         REBUILD=1 ;;
      --role)            val "$1" "${2:-}" "a role: $(role_names | sed 's/$/ /' | tr -d '\n')none"; ROLE="$2"; ROLE_GIVEN=1; shift ;;
      --samples-anonymize) val "$1" "${2:-}" "a command"; ANS[anon]="$2"; shift ;;
      --gpus)            val "$1" "${2:-}"; ANS[gpus]="$(gpus_value "$1" "$2")" || exit 1; shift ;;
      --network)         val "$1" "${2:-}"; ANS[network]="$(pick_word "$1" "$2" ip=1 proxy=proxy open=0)" || exit 1; shift ;;
      --ask)             val "$1" "${2:-}"
                         ANS[ask]="$(pick_word "$1" "$2" always= commands='--permission-mode acceptEdits' \
                           never=--dangerously-skip-permissions)" || exit 1; shift ;;
      --approvals)       val "$1" "${2:-}"; ANS[approvals]="$(pick_word "$1" "$2" approve=allow refuse=deny wait=ask)" || exit 1; shift ;;
      --claude-home)     val "$1" "${2:-}"; ANS[claude_home]="$(pick_word "$1" "$2" shared=devbox container=container host=host)" || exit 1; shift ;;
      --shell)           val "$1" "${2:-}"; ANS[shell]="$(pick_word "$1" "$2" bash=bash zsh=zsh fish=fish)" || exit 1; shift ;;
      --dotfiles)        val "$1" "${2:-}" "all, none or a list"; ANS[dotfiles]="$2"; shift ;;
      --ssh-name)        val "$1" "${2:-}" "a name"; ssh_name_ok "$2" || die "--ssh-name takes this machine's Host name in your laptop's ~/.ssh/config: lowercase letters, digits, . _ - (e.g. anton)"
                         ANS[ssh_name]="$2"; shift ;;
      --login)           val "$1" "${2:-}"; ANS[login]="$(pick_word "$1" "$2" token=token later=later)" || exit 1; shift ;;
      --telegram)        val "$1" "${2:-}"; ANS[telegram]="$(pick_word "$1" "$2" yes=yes no=no)" || exit 1; shift ;;
      --conda-env)       val "$1" "${2:-}" "new, none or a path"; ANS[conda_env]="$(conda_env_value "$2")" || exit 1; shift ;;
      --env-setup)       val "$1" "${2:-}" "a command"; ANS[env_setup]="$2"; shift ;;
      --conda-mode)      val "$1" "${2:-}"; ANS[conda_mode]="$(pick_word "$1" "$2" ro=ro rw=rw)" || exit 1; shift ;;
      --siblings)        val "$1" "${2:-}" "all, none or repo names"; ANS[siblings]="$2"; shift ;;
      --data)            val "$1" "${2:-}" "a folder"; A_DATA+=("$(dir_value "$1" "$2")") || exit 1; shift ;;
      --rw)              val "$1" "${2:-}" "a folder"; A_RW+=("$(dir_value "$1" "$2")") || exit 1; shift ;;
      --port)            val "$1" "${2:-}" "a port number"; [[ $2 == +([0-9]) ]] || die "--port takes a number, e.g. 6006"
                         A_PORTS+=("127.0.0.1:$2:$2"); shift ;;
      --env-file)        val "$1" "${2:-}" "a file"; [ -f "${2/#\~/$HOME}" ] || die "--env-file: no file $2"
                         ANS[env_file]="$(readlink -f "${2/#\~/$HOME}")"; shift ;;
      --allow-domains)   val "$1" "${2:-}" "host names"; ANS[domains]="$2"; shift ;;
      --ide)             val "$1" "${2:-}" "project, all, none or extension IDs"; ANS[ide]="${2//,/ }"; shift ;;
      -y|--yes)          YES=1 ;;
      --advanced)        ADVANCED=1 ;;
      -s|-n)             die "$1 goes before the command: devbox $1 NAME $cmd" ;;
      -*)                die "unknown option $1 (devbox $cmd --help)" ;;
      *)                 REST+=("$1") ;;
    esac
    shift
  done
  [[ -z $SAMPLES_N || $SAMPLES_N == +([0-9]) ]] || die "--samples-n needs a number"
  # the same DIR from .devbox.conf and the command line is one sample set
  [ ${#SAMPLES[@]} -eq 0 ] || mapfile -t SAMPLES < <(printf '%s\n' "${SAMPLES[@]}" | awk '!seen[$0]++')
}
answers_given() { [ ${#ANS[@]} -gt 0 ] || [ ${#A_DATA[@]} -gt 0 ] || [ ${#A_RW[@]} -gt 0 ] || [ ${#A_PORTS[@]} -gt 0 ]; }

REMOUNT=()   # sample sources the existing container lacks
fill_samples() { local s; for s in "${SAMPLES[@]}"; do sample "$s"; done; }

# --- role templates: the agent setup an empty project starts with -----------------------------
# Only a folder with nothing in it yet (besides .git and devbox's own files) gets one, so a repo's
# own setup is never touched, and a role without a template (or none) gets nothing.
project_clean() {
  local f
  for f in "$PROJECT"/* "$PROJECT"/.*; do
    case "${f##*/}" in .|..|.git|.devbox.conf|.devbox) ;; *) [ ! -e "$f" ] && [ ! -L "$f" ] || return 1 ;; esac
  done
}
role_names() { local e; for e in "${ROLE_TEMPLATES[@]}"; do printf '%s\n' "${e%%=*}"; done; }
role_url() { local e; for e in "${ROLE_TEMPLATES[@]}"; do [ "${e%%=*}" != "$1" ] || { printf '%s' "${e#*=}"; return 0; }; done; return 1; }

# SOURCE: a name in ROLE_TEMPLATES, a folder, or a git URL cloned on the host with your git credentials
# (containers have none). Copied the way the template's sync.sh does: claude/ → .claude/,
# templates/settings.json → .claude/settings.json. Files already there are kept.
template_apply() {
  local label="$1" src="$2" tmp dir f v rev kept=0 note=""
  src="$(role_url "$src" || printf '%s' "$src")"
  tmp="$(mktemp -d)"; dir="$src"
  if [ ! -d "$src" ]; then
    dir="$tmp/t"
    if ! GIT_TERMINAL_PROMPT=0 git clone -q --depth 1 "$src" "$dir" 2>"$tmp/err"; then
      echo "devbox: ${label}can't clone $src ($(tail -1 "$tmp/err")); no template added" >&2
      rm -rf "$tmp"; return 1
    fi
  fi
  if [ ! -d "$dir/claude" ]; then
    echo "devbox: ${label}$src has no claude/ folder; nothing added" >&2
    rm -rf "$tmp"; return 1
  fi
  mkdir -p "$PROJECT/.claude"
  while IFS= read -r f; do
    if [ -e "$PROJECT/.claude/$f" ] || [ -L "$PROJECT/.claude/$f" ]; then kept=$((kept + 1)); continue; fi
    mkdir -p "$(dirname "$PROJECT/.claude/$f")"
    cp -P "$dir/claude/$f" "$PROJECT/.claude/$f"
  done < <(cd "$dir/claude" && find . ! -type d | sed 's|^\./||')
  [ ! -f "$dir/templates/settings.json" ] || [ -f "$PROJECT/.claude/settings.json" ] \
    || cp "$dir/templates/settings.json" "$PROJECT/.claude/settings.json"
  v="$(cat "$dir/VERSION" 2>/dev/null || true)"
  rev="$(git -C "$dir" rev-parse --short HEAD 2>/dev/null || true)"
  src="$(basename "${src%/}" .git)"
  echo "$src${v:+ v$v}${rev:+ @ $rev}" > "$PROJECT/.claude/template-version"
  [ "$kept" = 0 ] || note=" (files already there kept: $kept)"
  echo "devbox: ${label}agent template $src copied into .claude/$note"
  rm -rf "$tmp"
}

# An empty folder's first up, for a role with a template. A failed template only warns: the container starts.
role_apply() {
  [ "$ROLE" != none ] && project_clean || return 0
  if ! role_url "$ROLE" >/dev/null; then
    [ "$ROLE" = ml ] && [ -z "$ROLE_GIVEN" ] || echo "devbox: role $ROLE has no template in ROLE_TEMPLATES: nothing added" >&2
    return 0
  fi
  template_apply "role $ROLE: " "$ROLE" || return 0
}

template_cmd() {
  [ $# -eq 1 ] || die "template NAME|DIR|GIT_URL: the agent template to add to this project's .claude/ (names: $(role_names | paste -sd' ' -))"
  in_project
  template_apply "" "$1"
  ! exists || echo "devbox: Claude loads it on its next start: devbox restart"
}

# --- setup answers given as flags after the first run ------------------------------------------
# Each is saved in the file its menu question writes: the machine file for machine questions, unless
# this project's .devbox.conf sets the key already (that one wins, so it is changed there).
MACHINE_KEYS=" GPUS FIREWALL CLAUDE_ARGS APPROVALS CLAUDE_HOME LOGIN_SHELL DOTFILES SSH_NAME "
# VS Code lowercases a URI's authority, so a Host name with capitals wouldn't match the laptop's.
ssh_name_ok() { [[ $1 =~ ^[a-z0-9][a-z0-9._-]*$ ]]; }
# A fingerprint of both config files, to tell whether `devbox init` changed anything.
conf_sum() { local f; for f in "$GLOBAL_CONF" "$PROJECT/.devbox.conf"; do [ ! -f "$f" ] || cat "$f"; done | cksum; }
conf_exclude() {  # .devbox.conf and .devbox/ stay out of git
  [ -d "$PROJECT/.git" ] || return 0
  local x="$PROJECT/.git/info/exclude" p; mkdir -p "$(dirname "$x")"
  for p in /.devbox.conf /.devbox/; do grep -qxF "$p" "$x" 2>/dev/null || echo "$p" >> "$x"; done
}
conf_put() {  # conf_put KEY LINE: LINE replaces KEY's line
  local f="$PROJECT/.devbox.conf"
  [[ $MACHINE_KEYS != *" $1 "* ]] || grep -qs "^$1=" "$f" || f="$GLOBAL_CONF"
  mkdir -p "$(dirname "$f")"
  { grep -v "^$1=" "$f" 2>/dev/null || true; printf '%s\n' "$2"; } > "$f.new" && mv "$f.new" "$f"
  [ "$f" = "$GLOBAL_CONF" ] || conf_exclude
  echo "devbox: saved $2 in ${f/#"$HOME"/\~}"
  CHANGED=1
}
conf_add() {  # conf_add ARRAY item...: the items it lacks are appended
  local -n arr="$1"; local i n=0
  for i in "${@:2}"; do [[ " ${arr[*]} " == *" $i "* ]] || { arr+=("$i"); n=1; }; done
  [ $n = 0 ] || conf_put "$1" "$(w_array "$1" "${arr[@]}")"
}
# → 0 when a file changed. Scopes in DEVBOX_ASKED were just written by the menus: skipped.
save_answers() {
  local CHANGED=0 v d sib=() dots=()
  if [[ " ${DEVBOX_ASKED:-} " != *" machine "* ]]; then
    [ -z "${ANS[gpus]+x}" ] || [ "${ANS[gpus]}" = "$GPUS" ] || conf_put GPUS "GPUS='${ANS[gpus]}'"
    [ -z "${ANS[network]+x}" ] || [ "${ANS[network]}" = "$FIREWALL" ] || conf_put FIREWALL "FIREWALL=${ANS[network]}"
    [ -z "${ANS[ask]+x}" ] || [ "${ANS[ask]}" = "$CLAUDE_ARGS" ] || conf_put CLAUDE_ARGS "$(printf 'CLAUDE_ARGS=%q' "${ANS[ask]}")"
    [ -z "${ANS[approvals]+x}" ] || [ "${ANS[approvals]}" = "$APPROVALS" ] || conf_put APPROVALS "APPROVALS=${ANS[approvals]}"
    [ -z "${ANS[claude_home]+x}" ] || [ "${ANS[claude_home]}" = "$CLAUDE_HOME" ] || conf_put CLAUDE_HOME "CLAUDE_HOME=${ANS[claude_home]}"
    [ -z "${ANS[shell]+x}" ] || [ "${ANS[shell]}" = "$LOGIN_SHELL" ] || conf_put LOGIN_SHELL "LOGIN_SHELL=${ANS[shell]}"
    [ -z "${ANS[ssh_name]+x}" ] || [ "${ANS[ssh_name]}" = "$SSH_NAME" ] || conf_put SSH_NAME "SSH_NAME=${ANS[ssh_name]}"
    if [ -n "${ANS[dotfiles]+x}" ]; then
      mapfile -t dots < <(w_dotfiles "${ANS[dotfiles]}" 2>/dev/null)
      [ "${dots[*]}" = "${DOTFILES[*]}" ] || conf_put DOTFILES "$(w_array DOTFILES "${dots[@]}")"
    fi
    [ "${ANS[login]:-}" != token ] || claude_login          # what devbox login does
    [ "${ANS[telegram]:-}" != yes ] || tg_wanted || tg_setup  # what devbox tg setup does, unless done
  fi
  [[ " ${DEVBOX_ASKED:-} " != *" project "* ]] || { [ $CHANGED = 1 ]; return; }
  if [ "${ANS[conda_env]:-}" = new ] || { [ -n "${ANS[env_setup]+x}" ] && [ -z "${ANS[conda_env]+x}" ]; }; then
    v="$HOME/.devbox/envs/$(basename "$PROJECT")/env"
    [ "$v" = "$CONDA_ENV" ] || conf_put CONDA_ENV "$(printf 'CONDA_ENV=%q' "$v")"
    v="${ANS[env_setup]:-${ENV_SETUP:-$(w_setup_guess)}}"
    [ "$v" = "$ENV_SETUP" ] || conf_put ENV_SETUP "$(printf 'ENV_SETUP=%q' "$v")"
  elif [ -n "${ANS[conda_env]+x}" ]; then   # an existing env, or none: nothing to build
    v="${ANS[conda_env]}"; [ "$v" != none ] || v=""
    [ "$v" = "$CONDA_ENV" ] || conf_put CONDA_ENV "$(printf 'CONDA_ENV=%q' "$v")"
    [ -z "$ENV_SETUP" ] || conf_put ENV_SETUP "ENV_SETUP=''"
  fi
  [ -z "${ANS[conda_mode]+x}" ] || [ "${ANS[conda_mode]}" = "$CONDA_MODE" ] || conf_put CONDA_MODE "CONDA_MODE=${ANS[conda_mode]}"
  [ -z "${ANS[siblings]+x}" ] || mapfile -t sib < <(w_siblings "${ANS[siblings]}")
  conf_add RO_MOUNTS "${sib[@]}" "${A_DATA[@]}"
  conf_add RW_MOUNTS "${A_RW[@]}"
  conf_add PORTS "${A_PORTS[@]}"
  [ -z "${ANS[env_file]+x}" ] || [ "${ANS[env_file]}" = "$ENV_FILE" ] || conf_put ENV_FILE "$(printf 'ENV_FILE=%q' "${ANS[env_file]}")"
  if [ -n "${ANS[domains]+x}" ]; then
    v="$ALLOW_DOMAINS"; for d in ${ANS[domains]}; do [[ " $v " == *" $d "* ]] || v="${v:+$v }$d"; done
    [ "$v" = "$ALLOW_DOMAINS" ] || conf_put ALLOW_DOMAINS "$(printf 'ALLOW_DOMAINS=%q' "$v")"
  fi
  [ -z "${ANS[anon]+x}" ] || [ "${ANS[anon]}" = "$SAMPLES_ANONYMIZE" ] || conf_put SAMPLES_ANONYMIZE "$(printf 'SAMPLES_ANONYMIZE=%q' "${ANS[anon]}")"
  if [ -n "${ANS[ide]+x}" ]; then
    case "${ANS[ide]}" in
      none) v="" ;;
      *) v="$IDE_EXTENSIONS"   # all|project: from your editor, as the menu picks them
         for d in $(case "${ANS[ide]}" in all|project) w_ide "${ANS[ide]}" ;; *) echo "${ANS[ide]}" ;; esac); do
           [[ " $v " == *" $d "* ]] || v="${v:+$v }$d"
         done ;;
    esac
    [ "$v" = "$IDE_EXTENSIONS" ] || conf_put IDE_EXTENSIONS "$(printf 'IDE_EXTENSIONS=%q' "$v")"
  fi
  [ $CHANGED = 1 ]
}

# shellcheck source=ide.sh
. "$DEVBOX_DIR/ide.sh"
