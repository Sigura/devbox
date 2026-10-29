# shellcheck shell=bash
# Every interactive shell (tmux windows, `devbox sh`, `devbox run`, VS Code terminals) gets the
# mounted host conda env. Sourced from /etc/profile.d and /etc/bash.bashrc; once per shell.
[ -n "${__devbox_profiled:-}" ] && return 0
__devbox_profiled=1
if [ -n "${DEVBOX_CONDA_ROOT:-}" ] && [ -f "$DEVBOX_CONDA_ROOT/etc/profile.d/conda.sh" ]; then
  . "$DEVBOX_CONDA_ROOT/etc/profile.d/conda.sh"
  [ -n "${DEVBOX_CONDA_ENV:-}" ] && conda activate "$DEVBOX_CONDA_ENV"
fi
[ -n "${DEVBOX_PROJECT:-}" ] && [ "$PWD" = "$HOME" ] && { cd "$DEVBOX_PROJECT" || true; }
export PS1="[devbox] ${PS1:-\$ }"
