# shellcheck shell=bash
# The project env (ENV_SETUP) and devbox's own conda, in docker volumes. Sourced by devbox.

# ENV_SETUP builds CONDA_ENV in a one-off container (same image, mounts and allowlist, no Claude),
# so the project's install scripts never run on the host. The env lives in a docker volume of its
# own, mounted at the env's folder in the project's containers: nothing is installed on the host.
# A stamp on the host holds a hash of ENV_SETUP and the dependency files, so a change rebuilds it.
STATE_DIR="$HOME/.devbox/state"
env_files() { (cd "$PROJECT" && for f in $ENV_SETUP_FILES; do if [ -f "$f" ]; then echo "$f"; fi; done) | paste -sd" " -; }
env_hash() {
  { printf '%s\n' "$ENV_SETUP"; local f; for f in $(env_files); do echo "== $f"; cat "$PROJECT/$f"; done; } \
    | sha256sum | cut -c1-16
}
# The env's volume: named after its folder (~/.devbox/envs/<project>), which it is mounted at.
env_volume() {
  local d; d="$(dirname "$(env_prefix)")"
  printf 'devbox-env-%s-%s' "$(basename "$d" | tr -d '\n' | tr -c 'a-zA-Z0-9_.-' '-')" "$(printf '%s' "$d" | sha256sum | cut -c1-8)"
}
vol_exists() { docker volume inspect "$1" >/dev/null 2>&1; }
# A new volume belongs to you (docker makes it root's).
vol_make() {
  vol_exists "$1" && return 0
  docker volume create --label devbox.volume=1 ${2:+--label devbox.project="$2"} "$1" >/dev/null
  docker run --rm --network none --entrypoint chown -v "$1:/v" "$IMAGE" "$(id -u):$(id -g)" /v
}
env_stamp() { echo "${STATE_DIR:?}/$(env_volume).setup"; }
env_built() { vol_exists "$(env_volume)" && [ -f "$(env_stamp)" ]; }
env_current() { [ -z "$ENV_SETUP" ] || [ "$(cat "$(env_stamp)" 2>/dev/null)" = "$(env_hash)" ]; }

# devbox's conda: Miniforge in the docker volume devbox-conda-<you>, one per machine, mounted
# read-only at ~/.devbox/conda in every project's containers (nothing on the host). Installed by a
# one-off container (same image and allowlist) on the first env build that needs conda. The release
# is looked up on the host (with $GITHUB_TOKEN if you have one: it never enters a container); the
# container downloads the installer and checks it against the sha256 GitHub publishes.
CONDA_VOL="devbox-conda-$(id -un)"
conda_ready() { [ -f "$STATE_DIR/$CONDA_VOL.installed" ] && vol_exists "$CONDA_VOL"; }
conda_install() {
  local dir="$CONDA_ROOT" log json url sum auth=()
  command -v curl >/dev/null || die "conda: installing devbox's conda needs curl on this machine"
  need_image
  log="$PROJECT/.devbox/logs/conda-$(date +%Y%m%d-%H%M%S).log"; mkdir -p "$(dirname "$log")"
  echo "devbox: installing devbox's own conda (Miniforge) into the docker volume $CONDA_VOL (at ~/.devbox/conda in containers), once for this machine; nothing goes on the host, and your own conda isn't used or changed. Log: $log" >&2
  [ ! -f "$dir/.devbox-conda" ] || echo "devbox: the conda an earlier devbox installed on the host, $dir, is no longer used; to free its space: rm -rf $dir" >&2
  [ -z "${GITHUB_TOKEN:-}" ] || auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  json="$(curl -fsSL ${auth[@]+"${auth[@]}"} https://api.github.com/repos/conda-forge/miniforge/releases/latest)" \
    || die "conda: can't look up the Miniforge release on api.github.com (rate limit? GITHUB_TOKEN raises it)"
  # shellcheck disable=SC2016  # jq, not shell
  read -r url sum < <(json_query '[.assets[] | select(.name == "Miniforge3-Linux-\($a).sh")][0] // {} | "\(.browser_download_url // "") \(.digest // "" | ltrimstr("sha256:"))"' \
    --arg a "$(uname -m)" <<<"$json") || true
  [ -n "${url:-}" ] && [ -n "${sum:-}" ] || die "conda: no Miniforge3-Linux-$(uname -m).sh with a sha256 digest in the latest release"
  vol_make "$CONDA_VOL"
  local a=(run --rm --name "$NAME-conda" --hostname "$NAME-conda" --label devbox.setup=1)
  box_args conda "$NAME-conda"
  # shellcheck disable=SC2016  # expanded in the container
  docker "${a[@]}" "$IMAGE" bash -lc 'set -eo pipefail; f="$(mktemp --suffix=.sh)"; curl -fsSL "$2" -o "$f"; echo "$3  $f" | sha256sum -c -; bash "$f" -b -u -p "$1"; rm -f "$f"; test -x "$1/bin/conda"' _ "$dir" "$url" "$sum" \
    2>&1 | tee "$log" >&2 || { docker volume rm "$CONDA_VOL" >/dev/null 2>&1; die "conda install failed (log: $log)"; }
  mkdir -p "$STATE_DIR"; echo "$url" > "$STATE_DIR/$CONDA_VOL.installed"
  echo "devbox: devbox's conda ready (volume $CONDA_VOL)" >&2
}
# docker exec as you: the image has no USER, so a bare exec is root (in the bounding set: NET_ADMIN,
# CHOWN) and can't write your ~/.claude (no DAC_OVERRIDE) or see your tmux socket.
ux() { docker exec -u "$(id -u):$(id -g)" "$@"; }
# jq on the host, or the image's.
json_query() { if command -v jq >/dev/null; then jq -r "$@"; else docker run --rm -i --entrypoint jq "$IMAGE" -r "$@"; fi; }

# Settings from when devbox used the host's conda, moved to devbox's own on up/restart/setup/job/init:
# a CONDA_ROOT line goes (the folder stays as it is), and a project whose CONDA_ENV is an env of the
# host's conda (a name, or a folder in it) gets its own env, built from its files. Nothing on the
# host is deleted.
conda_migrate() {
  local f r old CHANGED=0   # (conf_put's flag, unused here)
  for f in "$GLOBAL_CONF" "$PROJECT/.devbox.conf"; do
    grep -qs '^CONDA_ROOT=' "$f" || continue
    old="$(sed -n 's/^CONDA_ROOT=//p' "$f" | tail -1)"
    { grep -v '^CONDA_ROOT=' "$f" || true; } > "$f.new" && mv "$f.new" "$f"
    [ "$old" = "$CONDA_ROOT" ] \
      || echo "devbox: CONDA_ROOT=$old removed from ${f/#"$HOME"/\~}: devbox has its own conda in ${CONDA_ROOT/#"$HOME"/\~} now; your conda stays as it is" >&2
  done
  [ -n "$CONDA_ENV" ] || return 0
  if [[ $CONDA_ENV != /* ]]; then r="your conda"
  elif r="$(host_conda_of "$CONDA_ENV")"; then r="your conda in $r"
  else return 0; fi
  # shellcheck source=wizard.sh
  . "$DEVBOX_DIR/wizard.sh"
  local env setup; env="$HOME/.devbox/envs/$(basename "$PROJECT")/env"; setup="$(w_setup_guess)"
  echo "devbox: CONDA_ENV=$CONDA_ENV is an env of $r, which devbox no longer uses (it stays as it is)." >&2
  echo "devbox: the project gets its own env instead, at $env, built from: $(env_files | grep . || echo python + pip)" >&2
  conf_put CONDA_ENV "$(printf 'CONDA_ENV=%q' "$env")" >&2
  conf_put ENV_SETUP "$(printf 'ENV_SETUP=%q' "$setup")" >&2
  CONDA_ENV="$env" ENV_SETUP="$setup"
}

# A build that fails doesn't stop up or restart: Claude starts, told about it (session.sh), and can fix
# it. Marked as built for these deps, so the next start doesn't wipe the fix by building again;
# --rebuild or changed deps do. devbox setup and devbox job still fail: they are about the env itself.
env_failed() {
  case "$cmd" in up|restart) ;; *) die "setup failed (log: $1); fix ENV_SETUP or the deps, then: devbox setup" ;; esac
  echo "devbox: the env build failed (log: $1); starting anyway, Claude can fix it. To build again: devbox up --rebuild" >&2
  mkdir -p "$STATE_DIR"; env_hash > "$(env_stamp)"; echo "$1" > "$(env_stamp).failed"
}
env_setup() {
  [ -n "$ENV_SETUP" ] || die "setup: set ENV_SETUP in .devbox.conf (devbox init asks for it)"
  local envp dir log others vol; envp="$(env_prefix)"; dir="$(dirname "$envp")"
  [[ $CONDA_ENV == /* ]] || die "setup: CONDA_ENV must be a path for ENV_SETUP, e.g. $HOME/.devbox/envs/$(basename "$PROJECT")/env"
  case "$dir" in /|"$HOME"|"$CONDA_ROOT"|"$CONDA_ROOT"/*|"$PROJECT"|"$PROJECT"/*) die "setup: give the env a folder of its own, e.g. $HOME/.devbox/envs/$(basename "$PROJECT")/env" ;; esac
  others="$(docker ps --filter label=devbox.project="$PROJECT" --format '{{.Names}}' | paste -sd' ' -)"
  [ -z "$others" ] || die "setup: $others use $envp; stop them first (devbox down)"
  need_image
  if [[ $ENV_SETUP == *conda* ]] && ! conda_ready; then conda_install; fi   # a uv venv needs none
  vol="$(env_volume)"
  [ ! -f "$dir/.devbox-env" ] || [ -f "$(env_stamp)" ] \
    || echo "devbox: the env an earlier devbox built on the host, $dir, is no longer used (envs live in docker volumes now); to free its space: rm -rf $dir" >&2
  rm -f "$(env_stamp)" "$(env_stamp).failed"; vol_make "$vol" "$PROJECT"
  log="$PROJECT/.devbox/logs/setup-$(date +%Y%m%d-%H%M%S).log"; mkdir -p "$(dirname "$log")"
  echo "devbox: building $envp in the docker volume $vol (ENV_SETUP; deps: $(env_files)), log: $log" >&2
  local a=(run --rm --name "$NAME-setup" --hostname "$NAME-setup" --label devbox.setup=1 -e DEVBOX_ENV="$envp")
  box_args setup "$NAME-setup"
  # From scratch: the old env goes first; a build that makes no env fails.
  # shellcheck disable=SC2016  # expanded in the container
  docker "${a[@]}" "$IMAGE" bash -lc 'set -eo pipefail; rm -rf "${DEVBOX_ENV:?}"; '"$ENV_SETUP"'
    [ -d "$DEVBOX_ENV" ] || { echo "ENV_SETUP made no $DEVBOX_ENV"; exit 1; }' 2>&1 | tee "$log" >&2 \
    || { env_failed "$log"; return 0; }
  mkdir -p "$STATE_DIR"; env_hash > "$(env_stamp)"
  echo "devbox: env ready: $envp" >&2
}

# Before a container starts: build the env if it is missing or its deps changed.
env_ready() {
  if [ -n "$ENV_SETUP" ]; then
    { env_current && env_built; } || env_setup
    [[ $ENV_SETUP != *conda* ]] || conda_ready || conda_install   # its conda volume was removed
  elif [ -n "$CONDA_ENV" ]; then   # a folder of yours
    [ -d "$CONDA_ENV" ] || die "no env $CONDA_ENV (devbox up --conda-env new builds the project one)"
    [ ! -d "$CONDA_ENV/conda-meta" ] || conda_ready || conda_install   # a conda env: activated with devbox's conda
  fi
  return 0
}
