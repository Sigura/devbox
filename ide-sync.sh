#!/usr/bin/env bash
# devbox-ide-sync (in the image): installs DEVBOX_IDE_EXTENSIONS into every VS Code and Cursor
# server in the container that lacks them, with the server's own CLI. VS Code also installs them
# from the container label on attach; this covers Cursor and anything that label didn't.
#   devbox-ide-sync           once (postAttachCommand, devbox ide sync)
#   devbox-ide-sync --watch   every 30 s (session.sh), so a first attach needs no extra step
# A server is left alone for its first 90 s (the IDE is installing), then synced once per
# server version and list. Log: ~/.cache/devbox-ide-sync.log
set -uo pipefail
read -ra want <<<"${DEVBOX_IDE_EXTENSIONS:-}"
[ ${#want[@]} -gt 0 ] || exit 0
state="$HOME/.cache/devbox-ide-sync"; log="$HOME/.cache/devbox-ide-sync.log"; mkdir -p "$state"
grace="${DEVBOX_IDE_GRACE:-90}"

# Newest server CLI of each IDE (old and new layouts).
servers() {
  local root
  for root in "$HOME/.vscode-server" "$HOME/.cursor-server"; do
    # shellcheck disable=SC2012  # newest first; names have no newlines
    ls -1t "$root"/bin/*/bin/*-server "$root"/cli/servers/*/server/bin/*-server 2>/dev/null | head -1
  done
}

sync_one() {
  local srv="$1" stamp have id n=0
  stamp="$state/$(printf '%s %s' "$srv" "${want[*]}" | sha256sum | cut -c1-16)"
  [ -f "$stamp" ] && return 0
  [ "$grace" -gt 0 ] && [ $(( $(date +%s) - $(stat -c %Y "$srv") )) -lt "$grace" ] && return 0
  have=" $("$srv" --list-extensions 2>/dev/null | tr 'A-Z' 'a-z' | paste -sd' ' -) "
  for id in "${want[@]}"; do
    [[ $have == *" $id "* ]] && continue
    if "$srv" --install-extension "$id" >>"$log" 2>&1; then n=$((n + 1))
    else echo "$(date -Is) $id: not installed by $srv (not in its marketplace?)" >>"$log"; fi
  done
  echo "$(date -Is) $srv: $n installed" >>"$log"
  touch "$stamp"
}

sync_all() { local s; while read -r s; do [ -n "$s" ] && sync_one "$s"; done < <(servers); }

if [ "${1:-}" = --watch ]; then
  while :; do sync_all; sleep 30; done
else
  grace=0 sync_all
fi
