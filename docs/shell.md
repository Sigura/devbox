# Your shell and dotfiles (`LOGIN_SHELL`, `DOTFILES`)
By default the container's shell is plain bash with an empty `$HOME`: your `~/.bashrc`, aliases and
prompt stay on the host. To bring them, list them in `~/.config/devbox/default.conf` (`devbox init`
offers the ones it finds) and `devbox restart`:

```bash
LOGIN_SHELL=zsh                 # bash | zsh | fish: tmux windows, devbox sh, VS Code terminals, Claude's Bash tool
DOTFILES=( .zshrc .p10k.zsh .oh-my-zsh .inputrc .tmux.conf .tmux .vimrc .config/starship.toml )
```

- Each entry is relative to `~` (or absolute) and mounted **read-only at the same path**, so the
  container can't change what later runs on the host. Missing entries are skipped, so one list
  fits every machine.
- **Your rc file runs for Claude too**, as on the host: Claude Code loads it into its Bash tool. Wrap
  what Claude shouldn't get in `if [ -z "$CLAUDECODE" ]; then … fi`.
- **fish** (`LOGIN_SHELL=fish`, `DOTFILES=( .config/fish … )`) is your shell in tmux windows, `devbox sh`
  and VS Code terminals; it gets the project's conda env (role `ml`) from `/etc/fish/conf.d/devbox.fish`. Claude
  Code's Bash tool only runs bash or zsh, so Claude gets bash (with your `~/.bashrc` if you list it).
  `~/.config/fish` is read-only: `set -U` and `fish_config` changes don't stick, and fish is the
  distro's (3.3 on Ubuntu 22.04, 3.7 on 24.04).
- **Secrets:** Claude can read anything you mount. Keep tokens out of rc files (use `ENV_FILE`).
  `~/.ssh`, `~/.aws`, `~/.config/gh`, `~/.config` as a whole, `~/.claude`, devbox's own state and
  shell history are refused, also through a symlink.
- **Dotfiles repos** (stow, chezmoi, yadm, a bare repo): a symlinked `~/.zshrc` works; if it sources
  files next to its target, add that folder too (`devbox init` offers it). chezmoi and yadm write real
  files into `~`, so nothing extra is needed.
- **In the image** for what rc files usually init: zsh with zsh-autosuggestions and
  zsh-syntax-highlighting (`/usr/share/zsh-*`), bash-completion, fish, starship, fzf (new enough for
  `fzf --bash` / `fzf --zsh`), zoxide, direnv, bat, ripgrep, fd, vim, neovim, eza and atuin (the last
  three from their latest GitHub releases at build time; pin with `--build-arg NVIM_VERSION=v…`,
  `EZA_VERSION`, `ATUIN_VERSION`). oh-my-zsh, powerlevel10k, antidote, zim and tpm are plain
  folders: bring them in `DOTFILES`, or let your rc file bring them (next point).
- **What your rc files source from `~` comes too**, read-only, without listing it: `source
  ~/powerlevel10k/powerlevel10k.zsh-theme` or `[[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh` in a
  `DOTFILES` rc file mounts `~/powerlevel10k` and `~/.p10k.zsh` (the folder or file directly under `~`).
  `devbox up` says which. Not brought: credentials and history (as above), and a sourced file that
  seems to set a secret (`…TOKEN=`, `…API_KEY=`): move that to `ENV_FILE`. Only literal `~/…` or
  `$HOME/…` paths are seen; one built from a variable still needs a `DOTFILES` entry.
- **Shell history is the project's own**, kept in `~/.devbox/history/<project>` on the host and shared by
  the project's sessions: `~/.bash_history`, `~/.zsh_history`, `~/.local/share/fish` and
  `~/.local/share/atuin` in the container link there, so it survives `devbox down`/`restart` and never
  mixes with the host's. It works when your rc file keeps `HISTFILE` at one of those paths (and
  `SAVEHIST` above 0 for zsh); zsh's `HIST_SAVE_BY_COPY` is turned off so a rewrite keeps the link.
- **neovim keeps its data in the container**: plugins that lazy.nvim or packer install go to
  `~/.local/share/nvim` and are fetched again after a restart (GitHub is on the allowlist), and a
  lockfile in the read-only `~/.config/nvim` isn't updated. atuin starts with the project's history,
  not yours: your history and sync key (`~/.local/share/atuin`) are refused like other history.
- **Host-only lines** in your rc file run in the container too. A `conda init` block works (conda is
  at the same path) and doesn't switch away from the project env; lines for tools the image lacks
  (nvm, pyenv, cargo) fail with "command not found" unless they are guarded with
  `command -v`. Tools you need daily go in a thin `FROM devbox-claude:latest` image (design doc 3.5).
- The `[devbox]` prompt marker is replaced by your theme's prompt (fish keeps its own prompt);
  starship shows the container through its `container` module.
