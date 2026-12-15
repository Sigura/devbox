# shellcheck shell=bash
# The image and the whole fleet: build, images, ls, stats, prune, clean, reset. Sourced by devbox.

# The image's build inputs: the Dockerfile and what it COPYs. Their hash is a label on the image, so
# `devbox doctor` can tell whether the image matches this checkout without comparing clocks.
image_files() { echo Dockerfile; awk '/^COPY/ {for (i = 2; i < NF; i++) if ($i !~ /^--/) print $i}' "$DEVBOX_DIR/Dockerfile"; }
# The commit of this checkout, and how far a container's (its devbox.commit label) is behind it.
devbox_commit() { git -C "$DEVBOX_DIR" rev-parse --short HEAD 2>/dev/null || true; }
commits_behind() {
  local c; c="$(label "$1" devbox.commit 2>/dev/null || true)"
  [ -n "$c" ] && [ "$c" != "<no value>" ] || return 1
  git -C "$DEVBOX_DIR" rev-list --count "$c..HEAD" 2>/dev/null
}
# After a pull, one line when something is behind this checkout; devbox upgrade brings it all up to date.
update_notice() {
  local what=() have now
  have="$(docker image inspect -f '{{index .Config.Labels "devbox.inputs"}}' "$IMAGE" 2>/dev/null || true)"
  if [ -n "$have" ] && [ "$have" != "<no value>" ] && [ "$have" != "$(image_inputs)" ]; then what+=("image")
  else
    have="$(docker inspect -f '{{.Image}}' "$NAME" 2>/dev/null || true)"; now="$(docker image inspect -f '{{.Id}}' "$(box_image)" 2>/dev/null || true)"
    if [ -n "$have" ] && [ -n "$now" ] && [ "$have" != "$now" ]; then what+=("container's image"); fi
  fi
  if tg_behind; then what+=("Telegram patch"); fi
  [ ${#what[@]} -eq 0 ] || echo "devbox: behind this checkout ($(IFS=,; echo "${what[*]}" | sed 's/,/, /g')): devbox upgrade" >&2
}
image_inputs() {   # a COPYd folder counts as its files
  (cd "$DEVBOX_DIR" && image_files | while IFS= read -r f; do find "$f" -type f | sort; done | xargs -d '\n' sha256sum) | sha256sum | cut -c1-16
}

# Plain `docker build`: no BuildKit needed. With $GITHUB_TOKEN (and jq) the release lookups of
# gh-release.sh run here, authenticated, and only their public "URL SHA256" goes into the build; without,
# the build looks them up anonymously (fine at home, short of the limit on shared CI runners).
build() {
  local tag; tag="$IMAGE_REPO:$(date +%Y%m%d-%H%M)"
  local a=(build --build-arg BASE="$BASE" ${CLAUDE_VERSION:+--build-arg CLAUDE_VERSION="$CLAUDE_VERSION"}
    --label devbox.image=1 --label devbox.inputs="$(image_inputs)" -t "$tag" -t "$IMAGE")
  if [ -n "${GITHUB_TOKEN:-}" ] && command -v jq >/dev/null && command -v curl >/dev/null; then
    local arch nvarch x nv=latest ez=latest at=latest gr="$DEVBOX_DIR/gh-release.sh" nva eza ata
    arch="$(uname -m)"; nvarch="$arch"; [ "$arch" != aarch64 ] || nvarch=arm64
    for x in "$@"; do case "$x" in NVIM_VERSION=*) nv="${x#*=}" ;; EZA_VERSION=*) ez="${x#*=}" ;; ATUIN_VERSION=*) at="${x#*=}" ;; esac; done
    nva="$("$gr" --resolve neovim/neovim "$nv" "^nvim-linux-$nvarch\\.tar\\.gz\$")" \
      && eza="$("$gr" --resolve eza-community/eza "$ez" "^eza_$arch-unknown-linux-gnu\\.tar\\.gz\$")" \
      && ata="$("$gr" --resolve atuinsh/atuin "$at" "^atuin-$arch-unknown-linux-gnu\\.tar\\.gz\$")" \
      || die "build: can't look up the neovim/eza/atuin releases on api.github.com"
    a+=(--build-arg "NVIM_ASSET=$nva" --build-arg "EZA_ASSET=$eza" --build-arg "ATUIN_ASSET=$ata")
  fi
  docker "${a[@]}" "$@" "$DEVBOX_DIR"
  echo "devbox: built $tag (= $IMAGE)"
  [ "$IMAGE" != "$IMAGE_REPO:latest" ] || image_save "$IMAGE" "$(base_tar_name)" "$IMAGE_REPO-????????????????.tar"
}

# The image, built first when it is missing or (ours only, not a custom IMAGE) older than this checkout.
# With a package cache it comes first, online too: the image of this checkout from it, else the one
# already here, else the newest the cache has; only with none of them is one built (offline: none is).
# --no-cache (NO_CACHE=1) builds afresh, Docker's layer cache skipped, and saves it to the cache.
need_image() {
  local have why old=""
  if [ "$NO_CACHE" = 1 ] && offline; then
    warn "offline: --no-cache skipped, it needs the network; devbox up --no-cache once it is back"
    NO_CACHE=0
  fi
  if [ "$NO_CACHE" = 1 ] && [ -z "${NO_CACHE_BUILT:-}" ]; then
    NO_CACHE_BUILT=1
    echo "devbox: --no-cache: building $IMAGE afresh (a few minutes)" >&2
    build --no-cache >&2
    return 0
  fi
  if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    why="no image $IMAGE yet; building it first (a few minutes)"
  elif [ "$IMAGE" = "$IMAGE_REPO:latest" ] \
       && have="$(docker image inspect -f '{{index .Config.Labels "devbox.inputs"}}' "$IMAGE")" \
       && [ -n "$have" ] && [ "$have" != "<no value>" ] && [ "$have" != "$(image_inputs)" ]; then   # unlabelled: can't tell
    why="$IMAGE was built from older files than $DEVBOX_DIR has; building it again first (a few minutes)"; old=1
  else return 0; fi
  if [ "$IMAGE" = "$IMAGE_REPO:latest" ] && cache_on; then
    ! image_load "$(base_tar_name)" || return 0
    local f off="" fix="devbox up --no-cache builds the new one"
    ! offline || { off="offline: "; fix="devbox build once the network is back"; }
    f="$(find "$PACKAGE_CACHE/docker" -maxdepth 1 -name "$IMAGE_REPO-????????????????.tar" -printf '%T@ %f\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2)"
    if [ -n "$old" ]; then
      warn "$off$IMAGE was built from older files than $DEVBOX_DIR has, and stays; $fix"
      return 0
    elif [ -n "$f" ]; then
      image_load "${f%.tar}"
      warn "${off}that image was built from other files than $DEVBOX_DIR has; $fix"
      return 0
    fi
    ! offline || die "offline, and no image in $PACKAGE_CACHE/docker: devbox build needs the network once; $(offline_fix)"
  elif offline; then
    # Without a cache only the image already here can stand in; the next run online builds the new one.
    [ -z "$old" ] || { warn "offline: $IMAGE was built from older files than $DEVBOX_DIR has, and stays; the first devbox up with the network builds it again"; return 0; }
    die "offline, and no image $IMAGE: devbox build needs the network once (PACKAGE_CACHE=DIR then keeps it for offline runs, docs/package-cache.md); $(offline_fix)"
  fi
  echo "devbox: $why" >&2
  build >&2
}

# A project's system packages (APT_PACKAGES, .devbox/Dockerfile.extra) go into a thin image FROM the
# base, named per project and tagged from a hash of the base's ID and that spec: a new base or a
# changed spec is a tag that doesn't exist yet, so it gets built. An IMAGE of your own is left alone.
EXTRA_DOCKERFILE=.devbox/Dockerfile.extra
derived_on() { [ "$IMAGE" = "$IMAGE_REPO:latest" ] && { [ -n "$(box_packages)" ] || [ -s "$PROJECT/$EXTRA_DOCKERFILE" ]; }; }
derived_repo() {
  local n="${NAME%"${SESSION:+-$SESSION}"}"
  printf '%s-%s' "$IMAGE_REPO" "$(printf '%s' "$n" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_.-' '-' | sed 's/[^a-z0-9]*$//')"
}
# Dockerfile.extra first: a repo it adds is there for APT_PACKAGES. FROM the tag, not the ID: BuildKit
# reads an image ID as a name to pull. The tag's hash covers the ID.
derived_dockerfile() {
  local pk; pk="$(box_packages | paste -sd' ' -)"
  echo "FROM $IMAGE"
  [ ! -s "$PROJECT/$EXTRA_DOCKERFILE" ] || cat "$PROJECT/$EXTRA_DOCKERFILE"
  [ -z "$pk" ] \
    || echo "RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pk && rm -rf /var/lib/apt/lists/*"
}
# The image this project's containers run: $IMAGE or its derived one; empty while the base is missing.
box_image() {
  derived_on || { echo "$IMAGE"; return 0; }
  local id; id="$(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null)" || return 0
  echo "$(derived_repo):$({ echo "$id"; derived_dockerfile; } | sha256sum | cut -c1-12)"
}
# After need_image: BOX_IMAGE, built first when its tag is missing.
need_box_image() {
  BOX_IMAGE="$(box_image)"
  [ "$BOX_IMAGE" != "$IMAGE" ] || return 0
  if [ "$NO_CACHE" != 1 ]; then
    ! docker image inspect "$BOX_IMAGE" >/dev/null 2>&1 || return 0
    ! image_load "$BOX_IMAGE" || return 0
  fi
  if offline; then
    # Nothing is built offline: the project's last image (base or spec changed since) stands in, else the
    # base without them, until a run with the network builds this one.
    local last; last="$(docker images "$(derived_repo)" --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | head -1)"
    if [ -n "$last" ]; then
      warn "offline: $BOX_IMAGE (APT_PACKAGES, $EXTRA_DOCKERFILE or the base changed) can't be built; $last stands in until the first devbox up with the network builds it"
      BOX_IMAGE="$last"
    else
      warn "offline: $BOX_IMAGE can't be built, so $IMAGE runs without ${APT_PACKAGES[*]:-}$([ ! -s "$PROJECT/$EXTRA_DOCKERFILE" ] || echo " $EXTRA_DOCKERFILE") until the first devbox up with the network adds them"
      BOX_IMAGE="$IMAGE"
    fi
    return 0
  fi
  local id; id="$(docker image inspect -f '{{.Id}}' "$IMAGE")"
  echo "devbox: building $BOX_IMAGE: $IMAGE + $(box_packages | paste -sd' ' -)$([ ! -s "$PROJECT/$EXTRA_DOCKERFILE" ] || echo " + $EXTRA_DOCKERFILE")" >&2
  local nc=(); [ "$NO_CACHE" != 1 ] || nc=(--no-cache)
  docker build "${nc[@]}" --label devbox.derived=1 --label devbox.base="$id" --label devbox.project="$PROJECT" -t "$BOX_IMAGE" - <<<"$(derived_dockerfile)" >&2 \
    || die "$BOX_IMAGE didn't build (output above): fix APT_PACKAGES or $EXTRA_DOCKERFILE, then devbox up again"
  image_save "$BOX_IMAGE" "$BOX_IMAGE" "$(printf '%s' "$(derived_repo)" | tr '/:' '__')_????????????.tar"
}
# Whether a container's image is current: the base itself or a derived image FROM it ($1, $2: image IDs).
image_current() {
  [ "$1" = "$2" ] || [ "$(docker image inspect -f '{{index .Config.Labels "devbox.base"}}' "$1" 2>/dev/null)" = "$2" ]
}

ls_boxes() {
  local cur c img state; cur="$(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null || true)"
  printf '%-36s %-11s %-9s %s\n' CONTAINER STATE IMAGE PROJECT
  for c in $(all_boxes) $(all_jobs) $(all_serves); do
    # A job's watcher may remove it while this runs.
    img="$(docker inspect -f '{{.Image}}' "$c" 2>/dev/null)" || continue
    state="$(docker inspect -f '{{.State.Status}}{{if eq .State.Status "exited"}}({{.State.ExitCode}}){{end}}' "$c" 2>/dev/null)" || continue
    printf '%-36s %-11s %-9s %s\n' "$c" "$state" "$(image_current "$img" "$cur" && echo current || echo OUTDATED)" \
      "$(label "$c" devbox.project)"
  done
}

stats() {
  local running; running="$(docker ps --filter label=devbox=1 --format '{{.Names}}')"
  [ -n "$running" ] || { echo "devbox: nothing running"; return; }
  # shellcheck disable=SC2086
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.PIDs}}' $running
  command -v nvidia-smi >/dev/null || return 0
  echo; echo "GPU processes:"
  local pid gpu mem c
  nvidia-smi --query-compute-apps=pid,gpu_uuid,used_memory --format=csv,noheader 2>/dev/null \
    | while IFS=', ' read -r pid gpu mem _; do
        c="$(grep -ao 'docker[-/][0-9a-f]\{12\}' "/proc/$pid/cgroup" 2>/dev/null | head -1 | grep -o '[0-9a-f]\{12\}$' || true)"
        c="${c:+$(docker inspect -f '{{.Name}}' "$c" 2>/dev/null | tr -d /)}"
        printf '  %-28s pid %-8s %s MiB on %s\n' "${c:-host}" "$pid" "$mem" "${gpu:0:12}"
      done
}

images() {
  local id used
  docker images "$IMAGE_REPO" --format '{{.Tag}} {{.ID}} {{.Size}} {{.CreatedSince}}' | sort -r \
    | while read -r tag id size created; do
        used="$(docker ps -a --filter label=devbox=1 --filter "ancestor=$id" --format '{{.Names}}' | paste -sd, -)"
        printf '%-28s %s %8s  %-16s %s\n' "$IMAGE_REPO:$tag" "$id" "$size" "$created" "${used:+used by $used}"
      done
  local cur base ref; cur="$(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null || true)"
  docker images --filter label=devbox.derived=1 --format '{{.Repository}}:{{.Tag}} {{.ID}} {{.Size}} {{.CreatedSince}}' \
    | while read -r ref id size created; do
        base="$(docker image inspect -f '{{index .Config.Labels "devbox.base"}}' "$id")"
        used="$(docker ps -a --filter label=devbox.project --filter "ancestor=$id" --format '{{.Names}}' | paste -sd, -)"
        printf '%-28s %s %8s  %-16s %s\n' "$ref" "$id" "$size" "$created" \
          "$([ "$base" = "$cur" ] && echo "on the current base" || echo "OUTDATED base")${used:+, used by $used}"
      done
}

# prune and clean act on this project's containers by default; with --all (ALL=1) on every
# project's, and then also on what the projects share (image tags, caches, Telegram daemon, proxy).
scope() { [ "$ALL" = 1 ] || printf '%s\n' --filter "label=devbox.project=$PROJECT"; }
stopped_boxes() {
  local f; mapfile -t f < <(scope)
  docker ps -a --filter label=devbox=1 ${f[@]+"${f[@]}"} --filter status=exited --filter status=created --format '{{.Names}}'
}
finished_jobs() {
  local f; mapfile -t f < <(scope)
  docker ps -a --filter label=devbox.job=1 ${f[@]+"${f[@]}"} --filter status=exited --format '{{.Names}}'
}

# What prune removes that someone may still want: stopped containers (`devbox stop` keeps them),
# finished jobs, and with --cache ($1 = 1) the cache volumes.
prune_plan() {
  local c
  for c in $(stopped_boxes); do echo "  stopped container $c ($(label "$c" devbox.project))"; done
  for c in $(finished_jobs); do echo "  finished job $c (its log stays)"; done
  [ "$1" = 0 ] || echo "  cache volumes devbox-cache-$(id -un) devbox-vscode-$(id -un) devbox-cursor-$(id -un)"
  return 0
}

# The host-side dirs of containers that are gone, whichever project they were.
prune_stale() {
  local d c
  for d in "$HOME"/.devbox/plugins/*/; do
    [ -d "$d" ] || continue
    docker inspect "$(basename "$d")" >/dev/null 2>&1 || { rm -rf "$d" && echo "devbox: removed stale $d"; }
  done
  for d in "$PROXY_DIR"/clients/*; do
    [ -f "$d" ] || continue
    docker inspect "$(basename "$d")" >/dev/null 2>&1 || { rm -f "$d" && echo "devbox: removed stale proxy client $(basename "$d")"; }
  done
  for d in "$HOME"/.devbox/mounts/*/; do
    [ -d "$d" ] || continue; c="$(basename "$d")"
    if ! docker inspect "$c" >/dev/null 2>&1 && rmdir "$d" 2>/dev/null; then echo "devbox: removed stale $d"; fi
  done
}

# Our dated tags beyond the newest $KEEP_IMAGES, and our untagged ones; docker refuses to remove
# ones a container still uses.
prune_images() {
  { docker images "$IMAGE_REPO" --format '{{.Tag}}' | grep -E '^[0-9]{8}-[0-9]{4}$' || true; } | sort -r \
    | tail -n +"$((KEEP_IMAGES + 1))" | while read -r t; do
        if docker rmi "$IMAGE_REPO:$t" >/dev/null 2>&1; then echo "devbox: removed image $IMAGE_REPO:$t"; fi
      done
  local r
  for r in $(docker images --filter label=devbox.derived=1 --format '{{.Repository}}' | sort -u); do
    docker images "$r" --format '{{.Tag}} {{.CreatedAt}}' | sort -k2 -r | tail -n +"$((KEEP_IMAGES + 1))" \
      | while read -r t _; do
          if docker rmi "$r:$t" >/dev/null 2>&1; then echo "devbox: removed image $r:$t"; fi
        done
  done
  docker image prune -f --filter label=devbox.image=1 >/dev/null
}

prune() {
  local c
  for c in $(stopped_boxes); do docker rm "$c" >/dev/null && echo "devbox: removed stopped $c"; done
  for c in $(finished_jobs); do job_end "$c" && echo "devbox: removed finished job $c"; done
  prune_stale
  [ "$ALL" = 1 ] || return 0
  prune_images
  if [ "${1:-}" = --cache ]; then
    docker volume rm "devbox-cache-$(id -un)" "devbox-vscode-$(id -un)" "devbox-cursor-$(id -un)" >/dev/null && echo "devbox: removed cache volumes"
  fi
}

# clean: this project's containers (sessions, jobs, services, env builds), running or not. With --all
# every devbox container (also the Telegram daemon and proxy), every devbox image, and the proxy
# network. Volumes (conda, envs, caches) and ~/.claude stay.
DEVBOX_KINDS="devbox devbox.job devbox.serve devbox.setup devbox.tg devbox.proxy"
every_container() {
  local k; for k in $DEVBOX_KINDS; do docker ps -a --filter "label=$k=1" --format '{{.Names}}'; done | sort -u
}
clean_containers() { if [ "$ALL" = 1 ]; then every_container; else reset_containers; fi; }
clean_images() {
  [ "$ALL" = 1 ] || return 0
  { docker images --filter label=devbox.derived=1 --format '{{.Repository}}:{{.Tag}}' | grep -v '<none>' || true
    docker images "$IMAGE_REPO" --format '{{.Tag}}' | grep -vx '<none>' | sed "s|^|$IMAGE_REPO:|" || true
    docker images -q --filter label=devbox.image=1 --filter dangling=true; } | sort -u
}
clean() {
  local c i rc=0
  for c in $(clean_containers); do
    if docker rm -f "$c" >/dev/null; then echo "devbox: removed $c"; else rc=1; fi
    [ "$ALL" = 1 ] || gh_stop "$c"
  done
  if [ "$ALL" != 1 ]; then
    prune_stale
    echo "devbox: kept this project's volumes, the image, Telegram and the proxy; devbox reset also removes its volumes and settings"
    return $rc
  fi
  for i in $(clean_images); do
    if docker rmi "$i" >/dev/null; then echo "devbox: removed image $i"; else rc=1; fi
  done
  if docker network inspect "$PROXY_NET" >/dev/null 2>&1; then
    docker network rm "$PROXY_NET" >/dev/null && echo "devbox: removed network $PROXY_NET" || rc=1
  fi
  rm -rf "$HOME"/.devbox/plugins/*/ "$PROXY_DIR"/clients/*
  for d in "$HOME"/.devbox/mounts/*/; do rmdir "$d" 2>/dev/null || true; done
  echo "devbox: volumes kept (projects' conda, caches): docker volume ls --filter label=devbox.volume=1; devbox build makes a new image"
  return $rc
}

# reset: this project back to before its first `devbox up` (every session and job of it, by label).
reset_containers() { docker ps -a --filter "label=devbox.project=$PROJECT" --format '{{.Names}}' | sort -u; }
reset_volumes() {
  docker volume ls -q --filter label=devbox.volume=1 --filter "label=devbox.project=$PROJECT" | sort -u
}
reset_files() {
  local f; for f in "$PROJECT/.devbox.conf" "$PROJECT/.devbox" "$PROJECT/${SAMPLES_DEST:?}"; do
    [ ! -e "$f" ] || echo "$f"; done
  [ "$1" = 0 ] || [ ! -f "$GLOBAL_CONF" ] || echo "$GLOBAL_CONF"
}
reset() {
  local c v f rc=0
  for c in $(reset_containers); do
    if docker rm -f "$c" >/dev/null; then echo "devbox: removed $c"; else rc=1; fi
    rm -f "$PROXY_DIR/clients/$c"; gh_stop "$c"
  done
  for v in $(reset_volumes); do
    if docker volume rm "$v" >/dev/null; then echo "devbox: removed volume $v"; else rc=1; fi
  done
  while IFS= read -r f; do
    [ -z "$f" ] || { rm -rf "$f" && echo "devbox: removed $f"; } || rc=1
  done <<<"$(reset_files "$1")"
  echo "devbox: kept the Claude login, Telegram, the image and caches; devbox up starts as the first time"
  return $rc
}
