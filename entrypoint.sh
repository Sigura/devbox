#!/usr/bin/env bash
# PID 1 (under docker --init), starts as root with only SETUID/SETGID/CHOWN (+NET_ADMIN/NET_RAW
# for the firewall): creates the host user (DEVBOX_UID/GID/USER, HOME), applies the optional
# egress firewall, then drops to that user for good and runs session.sh, or the given command
# (the Telegram daemon container).
set -euo pipefail
: "${DEVBOX_UID:?}" "${DEVBOX_GID:?}" "${DEVBOX_USER:?}" "${HOME:?}"

getent group "$DEVBOX_GID" >/dev/null || groupadd -g "$DEVBOX_GID" "$DEVBOX_USER" 2>/dev/null \
  || groupadd -g "$DEVBOX_GID" devbox
# Login shell: LOGIN_SHELL in .devbox.conf (an image built before zsh was added falls back to bash)
sh="$(command -v "${DEVBOX_SHELL:-bash}" || echo /bin/bash)"
getent passwd "$DEVBOX_UID" >/dev/null || useradd -u "$DEVBOX_UID" -g "$DEVBOX_GID" -d "$HOME" -M -s "$sh" "$DEVBOX_USER" 2>/dev/null \
  || useradd -u "$DEVBOX_UID" -g "$DEVBOX_GID" -d "$HOME" -M -s "$sh" devbox
DEVBOX_USER="$(getent passwd "$DEVBOX_UID" | cut -d: -f1)"; export DEVBOX_USER
# Docker creates $HOME (parent of the mounts) and fresh volumes as root. Create everything before
# handing $HOME over: without CAP_DAC_OVERRIDE, root can't write into a dir it no longer owns.
mkdir -p "$HOME/.cache" "$HOME/.vscode-server" "$HOME/.cursor-server"
# zsh with no ~/.zsh* file (none in DOTFILES) opens its first-run menu in every shell; an empty ~/.zshrc stops it.
if [ "${sh##*/}" = zsh ] && [ ! -e "$HOME/.zshrc" ]; then
  : > "$HOME/.zshrc" && chown "$DEVBOX_UID:$DEVBOX_GID" "$HOME/.zshrc" || true
fi
for d in "$HOME" "$HOME/.cache" "$HOME/.vscode-server" "$HOME/.cursor-server"; do
  [ "$(stat -c %u "$d")" = "$DEVBOX_UID" ] || chown "$DEVBOX_UID:$DEVBOX_GID" "$d"
done

[ "${DEVBOX_FIREWALL:-0}" = 0 ] || /usr/local/bin/firewall.sh
[ $# -gt 0 ] || set -- /usr/local/bin/session.sh
exec setpriv --reuid="$DEVBOX_UID" --regid="$DEVBOX_GID" --init-groups --inh-caps=-all "$@"
