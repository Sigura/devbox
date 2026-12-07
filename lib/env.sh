# shellcheck shell=bash
# ROLE=ml's conda, and docker volumes. Sourced by devbox.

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
