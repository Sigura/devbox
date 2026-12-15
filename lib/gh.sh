# shellcheck shell=bash
# devbox-gh: pull requests from the container, credentials on the host (GH_PR=on). Sourced by devbox.

# --- devbox-gh: PRs from the container, credentials on the host (GH_PR=on) -----------------------
# A detached host process per container (gh-mcp.py serve) runs git push and gh with your login, from
# its own copy of the repo (gh_mirror), never in the project folder; the container gets only its
# socket's folder, and Claude an MCP server (devbox-gh-mcp bridge) that relays to it.
gh_dir() { echo "$HOME/.devbox/gh/$1"; }
gh_mirror() { echo "$HOME/.devbox/gh-mirror/$1.git"; }
# origin as the project's .git/config file says, read as a file: git itself would follow a
# .git/commondir the container can write.
gh_origin() { git config -f "$PROJECT/.git/config" --get remote.origin.url 2>/dev/null; }
gh_running() { command -v python3 >/dev/null && python3 -I "$DEVBOX_DIR/gh-mcp.py" ping "$(gh_dir "$1")/sock"; }
gh_lack() { local t; for t in python3 gh git; do command -v $t >/dev/null || { echo $t; return; }; done; }
gh_on() { [ "$GH_PR" = on ] && [ -z "$(gh_lack)" ]; }
gh_up() {
  [ "$GH_PR" = on ] || return 0
  local d t; d="$(gh_dir "$NAME")"; t="$(gh_lack)"
  if [ -n "$t" ]; then
    echo "devbox: GH_PR=on needs $t on the host (devbox-gh runs there), so $NAME has no PR tools: install it, or GH_PR=off" >&2
    return 0
  fi
  gh_running "$NAME" && return 0
  mkdir -p "$d" "$(dirname "$(gh_mirror "$NAME")")" "$PROJECT/.devbox/logs"; chmod 700 "$d"
  # RW_MOUNTS and rw live mounts that are git repos: their PRs too, each tool's repo argument picks one.
  local m repos=() live
  mapfile -t live < <(live_mounts | sed -n 's/^rw //p' | while read -r m; do in_mounts "$m" || echo "$m"; done)
  for m in "${RW_MOUNTS[@]}" ${live[@]+"${live[@]}"}; do [ ! -f "${m%/}/.git/config" ] || repos+=(--repo "${m%/}"); done
  # A watchdog loop starts the server again if it dies; the bridge in the container reconnects.
  (cd "$PROJECT" || exit; setsid bash -c 'while :; do python3 -I "$0" serve --project "$1" --sock "$2" --branches "$3" --mirror "$4" --force "$5" "${@:6}"
    echo "$(date -Is) devbox-gh exited ($?), starting it again"; sleep 2; done' \
    "$DEVBOX_DIR/gh-mcp.py" "$PROJECT" "$d/sock" "$GH_PUSH_BRANCHES" "$(gh_mirror "$NAME")" "$GH_FORCE_PUSH" "${repos[@]}" </dev/null >>"$PROJECT/.devbox/logs/gh.log" 2>&1 & echo $! > "$d/pid")
  local _; for _ in $(seq 20); do gh_running "$NAME" && return 0; sleep 0.1; done
  echo "devbox: devbox-gh didn't start: $PROJECT/.devbox/logs/gh.log" >&2
}
gh_stop() {
  local d p
  # devbox-jobs (JOB_MCP) is the same script on a socket of its own.
  for d in "$(gh_dir "$1")" "$(jobmcp_dir "$1")"; do
    p=""; [ ! -f "$d/pid" ] || p="$(cat "$d/pid")"
    # setsid made the watchdog a process group leader: the group is it and its server.
    if [ -n "$p" ] && grep -qs gh-mcp.py "/proc/$p/cmdline"; then kill -- "-$p"; fi
    rm -rf "$d"
  done
  projects_stop "$1"
}
# A container made before GH_PR=on has no socket mount.
gh_missing() {
  gh_on && ! docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$NAME" | grep -q '^DEVBOX_GH_SOCK='
}
