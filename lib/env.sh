# shellcheck shell=bash
# ROLE=ml's conda, ROLE=android's SDK and Gradle, and docker volumes. Sourced by devbox.

# ROLE=ml: conda, installed by Claude's container itself on its first start (devbox-conda, session.sh)
# into a docker volume of the project's own, mounted at ~/.devbox/conda: writable in Claude's
# container, read-only in jobs and services. Nothing on the host; the host's conda is never used.
# Other roles get none: the image's python3 and uv. devbox doesn't rebuild the env: devbox-conda
# leaves the hashes of the files it was made from in .devbox/conda-env.sha256, and doctor says
# when they changed.
conda_on() { [ "$ROLE" = ml ]; }
conda_vol() {
  printf 'devbox-conda-%s-%s' "$(basename "$PROJECT" | tr -d '\n' | tr -c 'a-zA-Z0-9_.-' '-')" "$(printf '%s' "$PROJECT" | sha256sum | cut -c1-8)"
}
conda_env() { echo "$CONDA_ROOT/envs/$(basename "$PROJECT")"; }
conda_stamp() { echo "$PROJECT/.devbox/conda-env.sha256"; }
conda_built() { vol_exists "$(conda_vol)" && [ -f "$(conda_stamp)" ]; }
# Jobs and services run what Claude's container installed: they can't install it (read-only).
conda_need() {
  ! conda_on || conda_built \
    || die "the project's conda isn't installed yet: the first devbox up installs it in Claude's container (log: .devbox/logs/conda-*.log)"
}
# The files the env was made from that changed since (deleted ones don't count).
conda_changed() {
  [ -s "$(conda_stamp)" ] || return 0
  (cd "$PROJECT" && sha256sum -c --quiet --ignore-missing "$(conda_stamp)" 2>/dev/null | sed -n 's/: FAILED$//p')
}
# ROLE=android: what a Kotlin/Gradle build needs, on top of the project's own settings and never
# written into them: a JDK in the project's image, the host's SDK read-only and Gradle's caches
# read-write at the same paths, and the hosts Gradle and AGP download from (docs/roles.md).
ANDROID_JDK=openjdk-17-jdk-headless
ANDROID_DOMAINS="services.gradle.org downloads.gradle.org plugins.gradle.org dl.google.com maven.google.com repo.maven.apache.org repo1.maven.org"
# APT_PACKAGES, plus the role's JDK unless the project names a JDK of its own.
box_packages() {
  local p jdk=0
  for p in ${APT_PACKAGES[@]+"${APT_PACKAGES[@]}"}; do printf '%s\n' "$p"; [[ $p != openjdk-* ]] || jdk=1; done
  [ "$ROLE" != android ] || [ $jdk = 1 ] || echo "$ANDROID_JDK"
}
in_mounts() { local m; for m in "${RO_MOUNTS[@]}" "${RW_MOUNTS[@]}"; do [ "${m%/}" != "${1%/}" ] || return 0; done; return 1; }
# Appends to box_args' a; $1 = its kind. A folder RO_MOUNTS/RW_MOUNTS already has keeps its mode there.
android_args() {
  [ "$ROLE" = android ] || return 0
  local d
  for d in $ANDROID_DOMAINS; do [[ " $ALLOW_DOMAINS " == *" $d "* ]] || ALLOW_DOMAINS+="${ALLOW_DOMAINS:+ }$d"; done
  if [ -z "$ANDROID_SDK" ]; then :
  elif [ -d "$ANDROID_SDK" ]; then
    in_mounts "$ANDROID_SDK" || a+=(-v "$ANDROID_SDK:$ANDROID_SDK:ro")
    a+=(-e ANDROID_HOME="$ANDROID_SDK" -e ANDROID_SDK_ROOT="$ANDROID_SDK")
  else
    warn "no Android SDK at $ANDROID_SDK (ANDROID_SDK): ${2:-the container} starts without one; install it on the host or set ANDROID_SDK in .devbox.conf, then devbox restart"
  fi
  [ -n "$GRADLE_CACHE" ] || return 0
  mkdir -p "$GRADLE_CACHE"
  in_mounts "$GRADLE_CACHE" || a+=(-v "$GRADLE_CACHE:$GRADLE_CACHE")
  [ "$GRADLE_CACHE" = "$HOME/.gradle" ] || a+=(-e GRADLE_USER_HOME="$GRADLE_CACHE")
}
vol_exists() { docker volume inspect "$1" >/dev/null 2>&1; }
# A new volume belongs to you (docker makes it root's).
vol_make() {
  vol_exists "$1" && return 0
  docker volume create --label devbox.volume=1 ${2:+--label devbox.project="$2"} "$1" >/dev/null
  docker run --rm --network none --entrypoint chown -v "$1:/v" "$IMAGE" "$(id -u):$(id -g)" /v
}
# docker exec as you: the image has no USER, so a bare exec is root (in the bounding set: NET_ADMIN,
# CHOWN) and can't write your ~/.claude (no DAC_OVERRIDE) or see your tmux socket.
ux() { docker exec -u "$(id -u):$(id -g)" "$@"; }
# docker logs -f that Ctrl+C always ends. As a background job of this non-interactive shell, docker
# ignores SIGINT, so the trap gets it and kills docker even when the CLI wouldn't exit on its own.
# The trap goes first: a SIGINT between the fork and the trap ended this shell and left docker running.
follow_logs() {
  local prev="${!:-}"
  trap '[ "${!:-}" = "$prev" ] || kill -9 "$!" 2>/dev/null; exit 130' INT TERM
  docker logs -f "$@" &
  wait "$!"
}
# jq on the host, or the image's.
json_query() { if command -v jq >/dev/null; then jq -r "$@"; else docker run --rm -i --entrypoint jq "$IMAGE" -r "$@"; fi; }
