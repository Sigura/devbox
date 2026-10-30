# profile.sh for fish (LOGIN_SHELL=fish): /etc/fish/conf.d/devbox.fish, read by every fish before
# your ~/.config/fish/config.fish (DOTFILES). Keep it in step with profile.sh. Claude's Bash tool
# runs bash, which gets profile.sh.
set -q UV_PYTHON_INSTALL_DIR; or set -gx UV_PYTHON_INSTALL_DIR "$HOME/.cache/uv/python"
set -q UV_LINK_MODE; or set -gx UV_LINK_MODE copy
set -gx CONDA_AUTO_ACTIVATE false   # not also CONDA_AUTO_ACTIVATE_BASE: conda 25.5+ refuses both
set -gx DISABLE_AUTO_UPDATE true
if set -q DEVBOX_CONDA_ROOT; and test -f "$DEVBOX_CONDA_ROOT/etc/fish/conf.d/conda.fish"
    source "$DEVBOX_CONDA_ROOT/etc/fish/conf.d/conda.fish"
end
# The env is a venv (ENV_SETUP with uv venv) or a conda env.
if set -q DEVBOX_CONDA_ENV; and test -f "$DEVBOX_CONDA_ENV/pyvenv.cfg"
    set -gx VIRTUAL_ENV_DISABLE_PROMPT 1
    source "$DEVBOX_CONDA_ENV/bin/activate.fish"
else if set -q DEVBOX_CONDA_ENV; and test -n "$DEVBOX_CONDA_ENV"; and functions -q conda
    conda activate "$DEVBOX_CONDA_ENV"
end
if set -q DEVBOX_PROJECT; and test "$PWD" = "$HOME"
    cd "$DEVBOX_PROJECT"
end
