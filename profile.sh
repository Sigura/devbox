# shellcheck shell=bash
# Every interactive shell (tmux windows, `devbox sh`, `devbox run`, VS Code terminals) gets the
# mounted host conda env. Sourced from /etc/profile.d and /etc/bash.bashrc (bash), /etc/zsh/zprofile
# and /etc/zsh/zshrc (zsh); once per shell. Your own ~/.bashrc / ~/.zshrc (DOTFILES) run after it.
[ -n "${__devbox_profiled:-}" ] && return 0
__devbox_profiled=1
# uv: downloaded Pythons next to its package cache on the cache volume, so venvs made in a container
# keep working after a restart. Hard links can't reach the project from that volume, so copy.
export UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR:-$HOME/.cache/uv/python}" UV_LINK_MODE="${UV_LINK_MODE:-copy}"
# A `conda init` block in your rc file must not switch back to base after the project env is
# active. Only the new name (auto_activate; devbox's conda is a recent Miniforge): conda 25.5+
# refuses to run when both it and the old auto_activate_base are set. oh-my-zsh can't update a
# read-only ~/.oh-my-zsh.
export CONDA_AUTO_ACTIVATE=false DISABLE_AUTO_UPDATE=true
if [ -n "${DEVBOX_CONDA_ROOT:-}" ] && [ -f "$DEVBOX_CONDA_ROOT/etc/profile.d/conda.sh" ]; then
  . "$DEVBOX_CONDA_ROOT/etc/profile.d/conda.sh"
fi
# The env is a venv (ENV_SETUP with uv venv) or a conda env.
if [ -f "${DEVBOX_CONDA_ENV:-}/pyvenv.cfg" ]; then
  VIRTUAL_ENV_DISABLE_PROMPT=1 . "$DEVBOX_CONDA_ENV/bin/activate"
elif [ -d "${DEVBOX_CONDA_ENV:-/nonexistent}" ] && command -v conda >/dev/null; then   # a failed build may leave none
  conda activate "$DEVBOX_CONDA_ENV"
fi
[ -n "${DEVBOX_PROJECT:-}" ] && [ "$PWD" = "$HOME" ] && { cd "$DEVBOX_PROJECT" || true; }
if [ -n "${ZSH_VERSION:-}" ]; then
  PS1='[devbox] %~ %# '   # an inherited PS1 is bash syntax; your ~/.zshrc theme replaces this
else
  export PS1="[devbox] ${PS1:-\$ }"
  # A login bash reads ~/.profile, not ~/.bashrc. $HOME holds only your DOTFILES, so without a
  # ~/.profile there, do what Ubuntu's default one does.
  if [[ $- == *i* ]] && shopt -q login_shell && [ -f "$HOME/.bashrc" ] \
     && [ ! -e "$HOME/.bash_profile" ] && [ ! -e "$HOME/.bash_login" ] && [ ! -e "$HOME/.profile" ]; then
    . "$HOME/.bashrc"
  fi
fi
