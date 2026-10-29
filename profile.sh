# shellcheck shell=bash
# Every interactive shell (tmux windows, `devbox sh`, `devbox run`, VS Code terminals) gets the
# mounted host conda env. Sourced from /etc/profile.d and /etc/bash.bashrc; once per shell.
[ -n "${__devbox_profiled:-}" ] && return 0
__devbox_profiled=1
# uv: downloaded Pythons next to its package cache on the cache volume, so venvs made in a container
# keep working after a restart. Hard links can't reach the project from that volume, so copy.
export UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR:-$HOME/.cache/uv/python}" UV_LINK_MODE="${UV_LINK_MODE:-copy}"
if [ -n "${DEVBOX_CONDA_ROOT:-}" ] && [ -f "$DEVBOX_CONDA_ROOT/etc/profile.d/conda.sh" ]; then
  . "$DEVBOX_CONDA_ROOT/etc/profile.d/conda.sh"
fi
# The env is a venv (ENV_SETUP with uv venv) or a conda env.
if [ -f "${DEVBOX_CONDA_ENV:-}/pyvenv.cfg" ]; then
  VIRTUAL_ENV_DISABLE_PROMPT=1 . "$DEVBOX_CONDA_ENV/bin/activate"
elif [ -n "${DEVBOX_CONDA_ENV:-}" ] && command -v conda >/dev/null; then
  conda activate "$DEVBOX_CONDA_ENV"
fi
[ -n "${DEVBOX_PROJECT:-}" ] && [ "$PWD" = "$HOME" ] && { cd "$DEVBOX_PROJECT" || true; }
export PS1="[devbox] ${PS1:-\$ }"
