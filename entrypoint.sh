#!/usr/bin/env bash
# PID 1 (under docker --init), starts as root with only SETUID/SETGID/CHOWN/KILL (KILL: tini,
# root, forwards docker stop's SIGTERM to your processes; +NET_ADMIN/NET_RAW for the firewall): creates the host user (DEVBOX_UID/GID/USER, HOME), applies the optional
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
# Docker creates $HOME (parent of the mounts), the parents of nested mounts (~/.local/share/X makes
# ~/.local/share, ~/.config/git/config makes ~/.config) and fresh volumes as root. Create everything before handing $HOME over: without
# CAP_DAC_OVERRIDE, root can't write into a dir it no longer owns.
mkdir -p "$HOME/.cache" "$HOME/.vscode-server" "$HOME/.cursor-server" "$HOME/.local/share" "$HOME/.config"
# zsh with no ~/.zsh* file (none in DOTFILES) opens its first-run menu in every shell; an empty ~/.zshrc stops it.
if [ "${sh##*/}" = zsh ] && [ ! -e "$HOME/.zshrc" ]; then
  : > "$HOME/.zshrc" && chown "$DEVBOX_UID:$DEVBOX_GID" "$HOME/.zshrc" || true
fi
for d in "$HOME" "$HOME/.cache" "$HOME/.vscode-server" "$HOME/.cursor-server" "$HOME/.local" "$HOME/.local/share" "$HOME/.config"; do
  [ "$(stat -c %u "$d")" = "$DEVBOX_UID" ] || chown "$DEVBOX_UID:$DEVBOX_GID" "$d"
done

# APPROVALS: Claude Code still asks in bypass mode (ask rules, hooks answering "ask", flagged
# removals) and nobody is at the prompt, so a PermissionRequest hook answers instead. A root-owned
# file session.sh passes with --settings, not managed settings: once the organization pushes remote
# managed settings (~/.claude/remote-settings.json), Claude Code ignores /etc/claude-code's file.
# One line: tests/test_approvals.sh runs it.
approvals_json() { printf '{%s"hooks": {"PermissionRequest": [{"hooks": [{"type": "command", "command": "/usr/local/bin/devbox-approve %s", "timeout": 10}]}]}}\n' "$([ "$2" = 1 ] && echo '"skipDangerousModePermissionPrompt": true, ')" "$1"; }
case "${DEVBOX_APPROVALS:-ask}" in
  allow|deny) approvals_json "$DEVBOX_APPROVALS" "${DEVBOX_BYPASS:-0}" > /etc/devbox/approvals.json ;;
  *) rm -f /etc/devbox/approvals.json ;;
esac

[ "${DEVBOX_FIREWALL:-0}" = 0 ] || /usr/local/bin/firewall.sh
[ $# -gt 0 ] || set -- /usr/local/bin/session.sh
# CAP_ADD (DEVBOX_CAPS=sys_nice,ipc_lock): ambient, so the user's processes keep them across exec.
caps=""
for c in ${DEVBOX_CAPS:+${DEVBOX_CAPS//,/ }}; do caps+=",+$c"; done
exec setpriv --reuid="$DEVBOX_UID" --regid="$DEVBOX_GID" --init-groups --inh-caps="-all$caps" ${caps:+--ambient-caps="${caps#,}"} "$@"
