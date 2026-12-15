# shellcheck shell=bash
# Every interactive shell (tmux windows, `devbox sh`, `devbox run`, VS Code terminals) gets the
# project's conda env (ROLE=ml). Sourced from /etc/profile.d and /etc/bash.bashrc (bash), /etc/zsh/zprofile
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
# ROLE=ml: the project env, once devbox-conda has made it (first start).
if [ -d "${DEVBOX_CONDA_ENV:-/nonexistent}/conda-meta" ] && command -v conda >/dev/null; then
  conda activate "$DEVBOX_CONDA_ENV"
fi
# ROLE=android: the SDK's adb and sdkmanager.
if [ -n "${ANDROID_HOME:-}" ]; then case ":$PATH:" in *":$ANDROID_HOME/platform-tools:"*) ;; *) export PATH="$PATH:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin" ;; esac; fi
# LLM_TOOLS_DIR of the provider file: after everything else, so its commands shadow none.
if [ -n "${DEVBOX_LLM_TOOLS:-}" ]; then case ":$PATH:" in *":$DEVBOX_LLM_TOOLS:"*) ;; *) export PATH="$PATH:$DEVBOX_LLM_TOOLS" ;; esac; fi
[ -n "${DEVBOX_PROJECT:-}" ] && [ "$PWD" = "$HOME" ] && { cd "$DEVBOX_PROJECT" || true; }
if [ -n "${ZSH_VERSION:-}" ]; then
  PS1='[devbox] %~ %# '   # an inherited PS1 is bash syntax; your ~/.zshrc theme replaces this
  # By copy, zsh renames a new file over ~/.zsh_history and so drops session.sh's link to DEVBOX_HISTORY.
  [ -z "${DEVBOX_HISTORY:-}" ] || unsetopt HIST_SAVE_BY_COPY
else
  export PS1="[devbox] ${PS1:-\$ }"
  # A login bash reads ~/.profile, not ~/.bashrc. $HOME holds only your DOTFILES, so without a
  # ~/.profile there, do what Ubuntu's default one does.
  if [[ $- == *i* ]] && shopt -q login_shell && [ -f "$HOME/.bashrc" ] \
     && [ ! -e "$HOME/.bash_profile" ] && [ ! -e "$HOME/.bash_login" ] && [ ! -e "$HOME/.profile" ]; then
    . "$HOME/.bashrc"
  fi
fi
