# shellcheck shell=bash
# PACKAGE_CACHE: one folder on the host for what image builds and package installs download, reused by
# every project and enough to do them again without a network (OFFLINE). Sourced by devbox.
#   docker/      the image and the projects' APT_PACKAGES images, as docker save tars; read-only in every
#                container: a tar is loaded by the host's docker
#   conda/       pkgs (CONDA_PKGS_DIRS) and installers (Miniforge)
#   pip/         cache (PIP_CACHE_DIR) and wheels: pip's cache needs the index, so offline installs take wheels
#   uv/ pnpm/ npm/ corepack/ bun/   each tool's own cache or store
#   installs.log what was added, when, by whom, for which project
CACHE_DIRS=(docker conda/pkgs conda/installers pip/cache pip/wheels uv pnpm npm corepack bun)

cache_on() { [ -n "$PACKAGE_CACHE" ] && [ -d "$PACKAGE_CACHE" ]; }
cache_writable() { cache_on && [ -w "$PACKAGE_CACHE" ]; }
cache_log() { ! cache_writable || echo "$(date -Is) $(id -un) $PROJECT: $*" >> "$PACKAGE_CACHE/installs.log"; }

# The ~/.cache, ~/.vscode-server or ~/.cursor-server volume (home_vol cache|vscode|cursor): one per user,
# shared by all their projects; CACHE_SCOPE=project gives each project its own, removed by devbox reset.
home_vol() {
  local v
  if [ "$CACHE_SCOPE" = project ]; then v="$(conda_vol)"; echo "devbox-$1-${v#devbox-conda-}"
  else echo "devbox-$1-$(id -un)"; fi
}
# home_mount KIND DIR: the -v of that volume at DIR; a project's own is made labelled with the project.
home_mount() {
  local v; v="$(home_vol "$1")"
  [ "$CACHE_SCOPE" != project ] || vol_make "$v" "$PROJECT"
  a+=(-v "$v:$2")
}

# OFFLINE=on|off; auto: when OFFLINE_PROBE (host:port) doesn't answer. Asked once a run.
offline() {
  case "$OFFLINE" in on) return 0 ;; off) return 1 ;; esac
  if [ -z "${OFFLINE_NOW:-}" ]; then
    OFFLINE_NOW=1
    ! timeout 3 bash -c ': </dev/tcp/$0/$1' "${OFFLINE_PROBE%:*}" "${OFFLINE_PROBE##*:}" 2>/dev/null || OFFLINE_NOW=0
    if [ "$OFFLINE_NOW" = 1 ]; then
      warn "no answer from $OFFLINE_PROBE in 3 s: working offline, $(if cache_on; then echo "from $PACKAGE_CACHE"; else echo "with what is already here (no PACKAGE_CACHE)"; fi); $(offline_fix)"
    fi
  fi
  [ "$OFFLINE_NOW" = 1 ]
}
# Settings are sourced over devbox's defaults, so OFFLINE in the environment changes nothing: name the file.
offline_fix() {
  if [ "$OFFLINE" = on ]; then
    echo "OFFLINE=on is set: OFFLINE=auto in ${GLOBAL_CONF/#$HOME/\~} or .devbox.conf once the network is back"
    return 0
  fi
  local proxy=""
  [ -z "${https_proxy:-${HTTPS_PROXY:-}}" ] || proxy=" (https_proxy is set: the probe connects directly, not through it)"
  echo "network there after all$proxy? Put OFFLINE=off, or OFFLINE_PROBE=HOST:PORT that answers, in ${GLOBAL_CONF/#$HOME/\~}, then run the command again (devbox restart for a running container). Check: timeout 3 bash -c ': </dev/tcp/${OFFLINE_PROBE%:*}/${OFFLINE_PROBE##*:}' && echo answers"
}

# box_args' part: the folder (writable in Claude's container and the Telegram one's engine, which install;
# read-only in jobs and services, which run what it installed) and where each tool keeps its downloads in it.
# Without one the tools keep their own caches (the ~/.cache volume) and the modes below apply to those.
cache_args() {  # cache_args claude|tg|job
  local c="$PACKAGE_CACHE" d
  if ! cache_on; then
    [ -z "$c" ] || warn "no $c (PACKAGE_CACHE): no package cache; mkdir it, then devbox restart"
  elif [[ $1 == @(claude|tg) ]] && cache_writable; then
    a+=(-e DEVBOX_PACKAGE_CACHE="$c")
    for d in "${CACHE_DIRS[@]}"; do mkdir -p "$c/$d"; done
    a+=(-v "$c:$c" -v "$c/docker:$c/docker:ro"
      -e CONDA_PKGS_DIRS="$c/conda/pkgs" -e PIP_CACHE_DIR="$c/pip/cache" -e UV_CACHE_DIR="$c/uv"
      -e pnpm_config_store_dir="$c/pnpm" -e npm_config_store_dir="$c/pnpm" -e npm_config_cache="$c/npm"
      -e COREPACK_HOME="$c/corepack" -e BUN_INSTALL_CACHE_DIR="$c/bun")
  else
    a+=(-e DEVBOX_PACKAGE_CACHE="$c" -v "$c:$c:ro")
  fi
  if offline; then
    a+=(-e DEVBOX_OFFLINE=1 -e CONDA_OFFLINE=1 -e UV_OFFLINE=1 -e PIP_NO_INDEX=1
      -e pnpm_config_offline=true -e npm_config_offline=true -e COREPACK_ENABLE_NETWORK=0)
    ! cache_on || a+=(-e PIP_FIND_LINKS="$c/pip/wheels")
  elif [ "$NO_CACHE" = 1 ]; then
    # --no-cache: indexes and metadata fetched again, and what comes renews the cache.
    a+=(-e DEVBOX_NO_CACHE=1 -e CONDA_LOCAL_REPODATA_TTL=0 -e UV_REFRESH=1 -e npm_config_prefer_online=true)
  else
    # The cache first, online too: conda's channel index as kept, npm's and pnpm's metadata unchecked
    # when cached; the network for what the cache lacks.
    a+=(-e CONDA_USE_INDEX_CACHE=true -e npm_config_prefer_offline=true -e pnpm_config_prefer_offline=true)
  fi
}

image_tar() { echo "$PACKAGE_CACHE/docker/$(printf '%s' "$1" | tr '/:' '__').tar"; }   # image_tar NAME
base_tar_name() { echo "$IMAGE_REPO-$(image_inputs)"; }   # the image built from this checkout's files
# image_save REF NAME [OLD_GLOB]: REF as NAME's tar; then the tars matching OLD_GLOB (earlier ones) go.
image_save() {
  if ! cache_writable; then
    if [ -z "$PACKAGE_CACHE" ]; then warn "no PACKAGE_CACHE: $1 isn't kept for offline runs; PACKAGE_CACHE=DIR in ${GLOBAL_CONF/#$HOME/\~} keeps it (docs/package-cache.md)"
    else warn "$PACKAGE_CACHE (PACKAGE_CACHE) isn't there or writable for $(id -un): $1 isn't kept for offline runs"; fi
    return 0
  fi
  local f old; f="$(image_tar "$2")"
  mkdir -p "${f%/*}"
  echo "devbox: saving $1 to $f: a missing image then loads from it instead of rebuilding, offline too" >&2
  if docker save -o "$f.part-$$" "$1" && mv "$f.part-$$" "$f"; then
    [ -z "${3:-}" ] || for old in "$PACKAGE_CACHE"/docker/$3; do [ "$old" = "$f" ] || rm -f "$old"; done
    cache_log "image $1 saved as ${f##*/}"
  else
    rm -f "$f.part-$$"; echo "devbox: warning: $1 not saved to $f (output above)" >&2
  fi
}
image_load() {  # image_load NAME: false when the cache has no such tar
  cache_on || return 1
  local f; f="$(image_tar "$1")"
  [ -f "$f" ] || return 1
  echo "devbox: loading the image from $f" >&2
  docker load -i "$f" >&2 || die "docker load -i $f failed (output above): remove the file, then devbox build"
}

cache_status() {
  [ -n "$PACKAGE_CACHE" ] || { echo "devbox: no package cache: set PACKAGE_CACHE=DIR in .devbox.conf or $GLOBAL_CONF (docs/package-cache.md)"; return 0; }
  cache_on || die "no $PACKAGE_CACHE (PACKAGE_CACHE): mkdir it"
  local d log="$PACKAGE_CACHE/installs.log" since
  echo "package cache: $PACKAGE_CACHE ($(cache_writable && echo writable || echo read-only) for $(id -un); now $(offline 2>/dev/null && echo offline || echo online), OFFLINE=$OFFLINE)"
  for d in "${CACHE_DIRS[@]}"; do
    [ -d "$PACKAGE_CACHE/$d" ] && printf '  %-18s %s\n' "$d" "$(du -sh "$PACKAGE_CACHE/$d" 2>/dev/null | cut -f1)"
  done
  [ -s "$log" ] || { echo "nothing added yet"; return 0; }
  since="$(date -Is -d '7 days ago')"
  echo "added in the last 7 days (all: $log):"
  awk -v s="$since" '$1 >= s {print "  " $0}' "$log"
}

# What this user's containers downloaded before there was a PACKAGE_CACHE (the devbox-cache volume at
# ~/.cache): conda's packages, pip's and uv's caches, corepack's package managers. And the image.
cache_seed() {
  cache_writable || die "cache seed: PACKAGE_CACHE must be a folder you can write (now: '${PACKAGE_CACHE}')"
  local c="$PACKAGE_CACHE" v d; v="$(home_vol cache)"
  for d in "${CACHE_DIRS[@]}"; do mkdir -p "$c/$d"; done
  if vol_exists "$v"; then
    echo "devbox: copying conda, pip, uv and corepack downloads from the $v volume to $c"
    # cp -u: what the cache already has stays. uv's downloaded Pythons stay on the volume (UV_PYTHON_INSTALL_DIR).
    docker run --rm --network none -u "$(id -u):$(id -g)" -v "$v:/from:ro" -v "$c:$c" --entrypoint sh "$IMAGE" -c '
      set -e
      copy() { [ ! -d "/from/$1" ] || cp -au "/from/$1/." "$2/"; }
      copy conda/pkgs "$0/conda/pkgs"; copy pip "$0/pip/cache"; copy node/corepack "$0/corepack"
      [ ! -d /from/uv ] || for e in /from/uv/* /from/uv/.[!.]*; do
        [ -e "$e" ] && [ "${e##*/}" != python ] || continue; cp -au "$e" "$0/uv/"; done' "$c" \
      || die "cache seed: copying from $v failed (output above)"
    cache_log "seeded from the $v volume"
  else
    echo "devbox: no $v volume: nothing downloaded by your containers to copy"
  fi
  if [ "$IMAGE" = "$IMAGE_REPO:latest" ] && docker image inspect "$IMAGE" >/dev/null 2>&1 && [ ! -f "$(image_tar "$(base_tar_name)")" ]; then
    local have; have="$(docker image inspect -f '{{index .Config.Labels "devbox.inputs"}}' "$IMAGE")"
    if [ "$have" = "$(image_inputs)" ]; then image_save "$IMAGE" "$(base_tar_name)" "$IMAGE_REPO-????????????????.tar"
    else echo "devbox: $IMAGE is older than this checkout: not saved; devbox build makes and saves the new one"; fi
  fi
  cache_status
}

# What no tool read or wrote in DAYS days (atime or mtime), removed whole: a package (conda's, a
# wheel, uv's or bun's entry, corepack's tool) only when none of its files was used, since a half-
# removed one looks installed; pip's, pnpm's and npm's content-addressed files one by one, which the
# tools check and fetch again. docker/ stays: each build replaces its tar.
CACHE_PRUNE=("conda/pkgs 1" "conda/installers 1" "pip/cache f" "pip/wheels 1" "uv 2" "pnpm f" "npm f" "corepack 2" "bun 1")
cache_unused() {  # cache_unused DIR DEPTH|f CUT: paths, NUL-separated
  if [ "$2" = f ]; then find "$1" -type f ! -newermt "$3" ! -newerat "$3" -print0; return; fi
  local u
  # -type f: find reads a folder to look in it, and that sets the folder's atime
  while IFS= read -r -d '' u; do
    [ -n "$(find "$u" -type f \( -newermt "$3" -o -newerat "$3" \) -print -quit)" ] || printf '%s\0' "$u"
  done < <(find "$1" -mindepth "$2" -maxdepth "$2" -print0)
}
cache_prune() {
  local days=90 dry=0 c="$PACKAGE_CACHE" spec d cut l f n=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --older-than) val --older-than "${2:-}" "a number of days"; [[ $2 == +([0-9]) ]] || die "--older-than takes a number of days, e.g. 90"
                    days="$2"; shift 2 ;;
      --dry-run)    dry=1; shift ;;
      *)            die "cache prune [--older-than DAYS] [--dry-run] [-y]" ;;
    esac
  done
  [ -n "$c" ] || die "cache prune: no package cache (PACKAGE_CACHE=DIR)"
  cache_on || die "no $c (PACKAGE_CACHE)"
  [ "$dry" = 1 ] || cache_writable || die "cache prune: $c is read-only for $(id -un)"
  cut="$(date -d "$days days ago" '+%F %T')"
  l="$(mktemp -d)"
  for spec in "${CACHE_PRUNE[@]}"; do
    d="${spec% *}"; f="$l/${d//\//_}"
    [ -d "$c/$d" ] || continue
    cache_unused "$c/$d" "${spec##* }" "$cut" > "$f"
    [ -s "$f" ] || { rm -f "$f"; continue; }
    n=$((n + 1))
    printf '  %-18s %6d unused, %s\n' "$d" "$(tr -cd '\0' < "$f" | wc -c)" "$(du -sch --files0-from="$f" | tail -n 1 | cut -f1)"
  done
  if [ "$n" = 0 ]; then echo "devbox: nothing in $c unused for $days days"; rm -rf "$l"; return 0; fi
  if [ "$dry" = 1 ]; then rm -rf "$l"; return 0; fi
  confirm "devbox: remove what wasn't used for $days days? Offline, it can't be installed again" || { rm -rf "$l"; return 1; }
  for f in "$l"/*; do xargs -0 rm -rf -- < "$f"; done
  rm -rf "$l"
  cache_log "removed what wasn't used for $days days"
  echo "devbox: removed; $c now $(du -sh "$c" | cut -f1)"
}
