# ml2claude-devbox: Claude Code in a sandbox

`devbox` runs Claude Code for a project inside its own Docker container. Claude can only see what
you mount and can only reach allowlisted hosts, but it still works with your real tools: the host
conda env, NVIDIA GPUs, read-only datasets and sibling repos. You drive it from Telegram, or attach
from VS Code.

- **Same paths inside and out.** The project, `~/.claude`, conda and datasets are mounted at their
  host paths, and the container runs as your user. Conda envs, symlinks, file ownership and
  Claude's session history (`--continue` / `--resume`) work unchanged.
- **Safe by default.**
  - Conda and datasets are mounted read-only.
  - All capabilities are dropped, with `no-new-privileges`.
  - Outbound traffic is limited to a domain allowlist ([`allowlist.txt`](allowlist.txt) plus
    the project's `ALLOW_DOMAINS`). With `FIREWALL=proxy`, every request goes through a devbox
    proxy that checks the hostname and logs it. See [Network](#network-allowlist).
  - Files that would later run on the host (git hooks, `.git/config`, Claude hooks and settings)
    are read-only.
- **Telegram, one bot for everything.** Each project gets its own DM topic. A single poller runs
  in a small daemon container; sessions in containers and on the host share it. `/restart`, `/new`
  and `/resume` work, and questions and tool events reach Telegram. See [telegram/](telegram/README.md).
- **House rules for Claude.** [`devbox-rules.md`](devbox-rules.md) is appended to Claude's prompt
  in every container: use samples, print full runs instead of starting them, don't push, don't
  work around the sandbox. The project's and your own CLAUDE.md take precedence.
- **Develop on samples, run at full size.**
  - `--samples DIR` symlinks a dataset's entries into the project, kept out of git; `DIR:100`
    takes a reproducible random sample of 100 instead.
  - `devbox job -- …` starts the full run in its own container (same env, mounts and GPU, no
    Claude), with logs; `--gpus device=1` picks its GPU. `devbox jobs` lists them, and when one
    ends its exit code, run time and last log lines arrive in the project's Telegram topic.
    `devbox run -- …` runs it in a tmux window of Claude's container. See [Jobs](#jobs).
- **Project env built in a container.** `ENV_SETUP` builds the project's conda env or venv from its
  own files (`environment.yaml`, `requirements.txt`, `pyproject.toml`) inside a sandboxed container,
  and rebuilds it when they change. `uv` is in the image. See [Project env](#project-env-conda-or-uv).
- **GPU-ready.** `--gpus`, EGL/video capabilities for rendering, and a large `/dev/shm` for PyTorch.
- **VS Code and Cursor.** `devbox code` attaches through Dev Containers, with no SSH into the
  container. Your extensions come along: pick them once from your editor's list (`devbox init` or
  `devbox ide import code`), and each one is installed once per machine. See
  [Editors](#editors-vs-code-and-cursor).
- **One image, many containers.** `ls`, `stats`, `upgrade`, `images`, `prune`, and `--all` across
  projects.

## Requirements
- A Linux workstation with Docker (your user in the `docker` group, or rootless Docker), or
  Windows with WSL2: see [Windows and WSL2](#windows-and-wsl2).
- [nvidia-container-toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/) for GPUs.
- conda (optional; the host env is mounted, not rebuilt).
- A Claude login in `~/.claude`. Claude Code itself doesn't need to be installed on the host: the
  image has it.

## Quick start
```bash
git clone git@github.com:smile2impress/ml2claude-devbox.git ~/ml2claude-devbox
ln -s ~/ml2claude-devbox/devbox ~/.local/bin/devbox
```
`devbox` with no command in this clone prints these first steps and exits (`devbox up` there runs
Claude on devbox itself). In a project, `devbox` alone is `devbox up`.
```bash
cd ~/ml2perfect-smile
devbox up --data /mnt/ml2datasets/diseases   # first time: a few menus; data folders as flags
devbox attach        # tmux with Claude; detach with C-b d
```
The first `devbox up` asks a few questions, with numbered menus where Enter takes the recommended
choice:
- **Machine, once** (`~/.config/devbox/default.conf`): which GPUs, building the image, the Claude
  login, and Telegram. Telegram setup installs the plugin, asks for the bot token, checks topics,
  and pairs your account: you message the bot and confirm in the terminal.
- **Project, once per repo** (`.devbox.conf`, kept out of git): the agent template of an empty
  folder, conda env (an existing one, or a new one built from the project's files), sibling repos
  to mount read-only, writable output folders, dataset samples, a port to forward, a secrets file,
  and extra domains for the network allowlist (it suggests S3 buckets, the Gemini API and Hugging
  Face when the project's code uses them).

Data folders aren't offered in a menu: give each one as `--data DIR` (mounted read-only). Without
asking, it takes the recommended answers for the rest and prints them: network allowlist, Claude
never asks (what still asks is approved and logged), Claude's history apart from the host's, your
shell, all your shell/editor config found in `~`, and the editor extensions for the project's
languages. `devbox up --advanced` asks those too. Every question has a flag, so a first run can be
a single command with `-y` (no questions at all); see
[Setup flags](#setup-flags-and-changing-answers-later).

**Telegram in 5 minutes.** Have Telegram open on your phone. You create the bot yourself in
@BotFather (`/newbot`, a name, a username ending in `bot`, copy the token) and turn on its topics;
setup walks you through both and checks each. Then you press Start in your bot's chat and confirm
your name in the terminal. Details and fixes: [telegram/README.md](telegram/README.md).

Something not working, or a new machine? `devbox doctor` checks what a first run needs and says how to fix
each problem. A wrong answer: `devbox restart --FLAG VALUE` changes it
([how](#setup-flags-and-changing-answers-later)), and `devbox init` runs the menus again. Both files
are plain bash, and [`devbox.conf.example`](devbox.conf.example) lists every setting.

## Commands
| Per project (run in the project, or `devbox -n <container> …` from anywhere) | |
|---|---|
| `devbox up [--continue\|--resume ID] [--rebuild] [--role ROLE] [--samples DIR[:N] …] [setup flags]` | create or start the container; Claude runs in tmux. An empty folder first gets the role's agent template (default `ml`, see [Roles](#roles-agent-templates-for-new-projects)). [Setup flags](#setup-flags-and-changing-answers-later) answer the first-run questions, or change a saved answer |
| `devbox` | in a project: `devbox up`; in devbox's own clone: the first steps, nothing started |
| `devbox init [setup flags]` | the first-run questions again; the current settings are the defaults (`--advanced` asks every one) |
| `devbox approvals` | what still makes Claude ask in the container, how `APPROVALS` answers it, the last answers |
| `devbox attach` / `sh` / `code` | tmux / login shell (`LOGIN_SHELL`) with conda / VS Code attached |
| `devbox run -- CMD…` | long job in a new tmux window, log in `.devbox/logs/` |
| `devbox job [--gpus G] -- CMD…` | full run in its own container (same env/mounts/GPU, no Claude), log in `.devbox/logs/`; `--gpus` for this job only |
| `devbox jobs` | this project's jobs: state or exit code, start, run time, GPUs, log |
| `devbox job logs [-f] [ID]` / `job stop ID` | a job's log (`-f` follows it until the job ends) / stop it; ID = name or timestamp suffix, none = the newest |
| `devbox setup [--force]` | build the project env with `ENV_SETUP` (`up` and `job` do it when the deps change) |
| `devbox samples DIR[:N]` | only (re)fill `inputs/samples/<DIR>`: all entries, or N random ones; `--samples-refresh` re-picks |
| `devbox mount SRC [rw]` / `umount NAME` | live-mount a folder at `/mnt/devbox/<name>` (sudo) |
| `devbox ide list` / `import FILE\|code\|cursor` / `sync` | editor extensions for the container: show / add from a shared list or your editor's / install now |
| `devbox restart [--rebuild] [setup flags]` / `stop` / `down` | recreate with `--continue`, so changed settings apply / stop / remove (history stays in `~/.claude`) |
| `devbox doctor` | what a first run needs, one line each: Docker access, image vs this checkout, Claude login, Telegram (`tg check`), firewall/proxy, conda env, mounts, GPUs. Each FAIL names its fix; exit 1 if any |
| `devbox help` / `help CMD` / `CMD --help` | every command, with its options / just the lines about CMD |
| `devbox --version` | this checkout's commit, and whether the image was built from it |

| Fleet | |
|---|---|
| `devbox ls` / `stats` | all containers and jobs, current or outdated image / CPU, memory, GPU |
| `devbox build` / `upgrade [-y]` | new image (`:latest` + `:<date>`) / build, then restart the running containers (asks first on a terminal) |
| `devbox images` / `prune [--cache] [--dry-run] [-y]` | tags and who uses them / clean up stopped containers, finished jobs, old tags, caches; lists what goes and asks first on a terminal, `--dry-run` only lists |
| `devbox stop\|down\|restart --all [-y]` | whole fleet (asks first on a terminal) |

| Telegram ([setup](telegram/README.md)) | |
|---|---|
| `devbox login` | long-lived Claude login for containers (`claude setup-token`) |
| `devbox tg setup` | first run (also offered by `devbox init`): plugin, patch, token, topics, pairing, hooks; safe to re-run |
| `devbox tg check` | token, topics on, paired chats, patch, daemon; what to do when one fails ([troubleshooting](telegram/README.md#troubleshooting)) |
| `devbox tg up\|down\|restart\|status\|logs` | the daemon container (`devbox up` starts it when needed) |

| Network ([details](#network-allowlist)) | |
|---|---|
| `devbox net allow HOST…` | add hosts to this project's `ALLOW_DOMAINS`; with the proxy, in effect at once; with the IP allowlist, a running container is restarted with them (Claude continues) |
| `devbox net denied` | hosts the proxy refused for this project, with counts |
| `devbox net log [-f]` | every proxied request: time, ALLOW/DENY, container, host |
| `devbox net up\|down\|status` | the proxy container (`devbox up` starts it when needed) |

The container name is the project folder name (plus `-<session>` with `-s`). Every setting is in
[`devbox.conf.example`](devbox.conf.example).

## Security in one paragraph
The container sees only its mounts. It has no `~/.ssh`, no `~/.aws`, no docker socket, and no
push credentials; your `DOTFILES` come in read-only, and credential folders are refused. Network egress is allowlisted, and there are no capabilities after start-up. What
remains is shown in the [design doc](docs/design.md#4-security-model-and-what-you-may-have-missed):
project files that you later run on the host, shared `~/.claude`, and VS Code Dev Containers
forwarding your git credentials by default (turn that off, see
[VS Code](docs/design.md#36-vs-code)). **Patient data:** anything Claude reads goes to the API, so
sample from anonymised datasets.

**Signed commits.** Your git config comes in read-only, so the container uses it as is. Signing
keys don't: with `commit.gpgsign=true`, commits made in the container fail, and `devbox up` tells
you. Commit on the host, or set `GIT_SIGNING=off` in `.devbox.conf` (unsigned commits in containers
only; your config files stay unchanged) and `devbox restart`.

## Approvals: nothing waits for you (`APPROVALS`)
`--dangerously-skip-permissions` doesn't silence every prompt. Claude Code still asks for a
settings file's `permissions.ask` rules (ml2perfect-smile has 30), for a PreToolUse hook that answers
`"ask"` (its `guard_bash.py`), and for `rm` commands its own check flags. In a container nobody is at
that prompt, so Claude would sit there until you attach. devbox answers instead:

| `APPROVALS` | What happens to those prompts |
|---|---|
| `auto` (default) | `allow` with `--dangerously-skip-permissions` (the default, "never ask"), else `ask` |
| `allow` | approved, flagged `rm` included (the container reaches only its mounts; the project is in git) |
| `deny` | refused; Claude is told to print the command for you and go on |
| `ask` | they wait for you (`devbox attach`), as before |

- Every answer goes to `.devbox/logs/approvals.log`, so you see what would have asked.
- `deny` rules and hooks that block (exit 2) still apply: those are refusals, not prompts.
  AskUserQuestion still reaches you on Telegram.
- `devbox approvals` lists what makes Claude ask in the settings the container loads (your
  `~/.claude/settings.json`, the project's `.claude/settings*.json`) and in the plugins they enable
  (their `hooks/hooks.json` and `plugin.json` hooks): ask rules, hooks that can
  answer "ask", `disableBypassPermissionsMode` (the flag is then refused), `disableAllHooks` (turns the
  answering off), plus the last answers.
- **Never asking is the default**: without `CLAUDE_ARGS` in your config, Claude runs with
  `--dangerously-skip-permissions` behind the network allowlist. With `FIREWALL=0` it falls back to
  `--permission-mode acceptEdits` (every command outside the allow rules is a prompt), unless you set
  `CLAUDE_ARGS` yourself. Set `CLAUDE_ARGS="--permission-mode acceptEdits"` to be asked again.
- How: entrypoint.sh writes `/etc/claude-code/managed-settings.json` (root-owned, so Claude can't
  change it) with a `PermissionRequest` hook (`devbox-approve.py`) and, in bypass mode,
  `skipDangerousModePermissionPrompt`, so the one-time bypass consent dialog doesn't stop a fresh
  container either.

## Your shell and dotfiles (`LOGIN_SHELL`, `DOTFILES`)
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
  and VS Code terminals; it gets the conda env or venv from `/etc/fish/conf.d/devbox.fish`. Claude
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
  folders: bring them in `DOTFILES`.
- **neovim and atuin keep their data in the container**: plugins that lazy.nvim or packer install go to
  `~/.local/share/nvim` and are fetched again after a restart (GitHub is on the allowlist), and a
  lockfile in the read-only `~/.config/nvim` isn't updated. atuin starts with an empty history: your
  history and sync key (`~/.local/share/atuin`) are refused like other history.
- **Host-only lines** in your rc file run in the container too. A `conda init` block works (conda is
  at the same path) and doesn't switch away from the project env; lines for tools the image lacks
  (nvm, pyenv, cargo) fail with "command not found" unless they are guarded with
  `command -v`. Tools you need daily go in a thin `FROM devbox-claude:latest` image (design doc 3.5).
- The `[devbox]` prompt marker is replaced by your theme's prompt (fish keeps its own prompt);
  starship shows the container through its `container` module.

## Editors (VS Code and Cursor)
Attach with `devbox code`, or *Dev Containers: Attach to Running Container…* in VS Code or Cursor
(Cursor needs its own `anysphere.remote-containers`). Both IDEs install a server in the container;
devbox keeps it on a per-user volume (`devbox-vscode-<user>`, `devbox-cursor-<user>`), so servers and
extensions survive restarts and are shared by every container on the machine.

Which extensions a container gets:
- **The project's `.vscode/extensions.json`** (`recommendations`), if the team commits one.
- **`IDE_EXTENSIONS`** in `.devbox.conf`. `devbox init` reads `code --list-extensions` and
  `cursor --list-extensions` from your machine and shows a menu. Extensions for the project's
  languages (found from its files) and general tools (GitLens, CSV, PDF…) are marked, and Enter
  takes them. Extensions that stay on your machine (remote tools, Docker, themes, keymaps) aren't
  offered. Later: `devbox ide import code` (or `cursor`).
- **A shared list:** `devbox ide import FILE` takes `code --list-extensions [--show-versions]`
  output, `code --install-extension …` lines, an `extensions.json` or a VS Code profile export
  (`.code-profile`).

How they get there: the list goes into the container's `devcontainer.metadata` label, so VS Code
installs it on attach. The same label sets `python.defaultInterpreterPath` to the container's conda
env. `devbox-ide-sync` runs in the container after each attach and every 30 s. It installs whatever
is still missing into each VS Code or Cursor server, which covers Cursor and anything the label
didn't. Cursor installs from Open VSX, so Microsoft-only extensions (Pylance, C/C++) are skipped
there and noted in `~/.cache/devbox-ide-sync.log`. `devbox ide import` restarts a running container
so it gets the new list (Claude continues); `devbox ide sync` installs at once.

## Network allowlist
`FIREWALL` in the machine or project settings (`devbox init` asks):
- **`1`** (default): the allowlist's hosts are resolved to IPs when a container starts, and
  iptables allows only those. It's simple, but DNS stays open, CDN hosts change IPs (long sessions
  start failing until `devbox restart`), and an allowed IP also serves other sites on the same CDN.
- **`proxy`**: one `devbox-proxy` container per machine, on the `devbox-net` network. Containers
  can reach nothing but the proxy, not even DNS. Each container gets its own proxy credentials
  (`HTTPS_PROXY`), and the proxy checks each request's hostname against that container's list,
  so allowing `ml2datasets.s3.eu-west-1.amazonaws.com` doesn't open other buckets. HTTPS is
  tunnelled, not decrypted. Every request is logged (`devbox net log`), and `devbox net allow`
  takes effect without a restart. Tools that ignore `HTTPS_PROXY` can't get out at all. The
  Telegram daemon keeps the IP allowlist.
- **`0`**: no limits.

## Claude's home in containers (`CLAUDE_HOME`)
- **`devbox`** (default): containers keep history, sessions and login in `~/.claude-devbox/shared`.
  Your host sessions and the container sessions of the same folder don't mix, and `--continue`
  stays inside its own world.
- **`container`**: one home per container (`~/.claude-devbox/<container>`), so projects don't see
  each other's history either.
- **`host`**: your `~/.claude`, shared with the host as before.

Outside `host` mode, these stay shared from `~/.claude`: settings and hooks, your CLAUDE.md,
plugins, agents, commands, skills and scripts (read-only), plus the Telegram state (writable,
so one bot serves everyone). To log in once for every container, run **`devbox login`**: it runs
`claude setup-token` and stores the long-lived token in `~/.config/devbox/claude.env` (mode 600).
The first-run menus offer it.

To log in with a browser profile other than your default (a company one, say): Claude opens your
default browser (from a VS Code or Cursor terminal, the host's), and 3 seconds later shows the login
URL. Press `c` to copy it, open it in the profile you want, and paste the code that page shows at
Claude's prompt. Both ways stay open until one finishes, so ignore or close the first tab.

## Project env (conda or uv)
The image has no conda of its own: conda envs use, and are built with, the host's conda. devbox
finds it on `PATH`, at `$CONDA_EXE` (set by `conda init`; in zsh and fish `conda` is a shell
function that scripts don't see), or in the usual folders (`~/miniforge3`, `~/miniconda3`,
`~/anaconda3`, `/opt/conda`, …). Elsewhere: `CONDA_ROOT=<folder>` in `~/.config/devbox/default.conf`.

**Role `ml` (the default)** sets this up without asking:
- The project gets its own env (`~/.devbox/envs/<project>/env`), built on the first `devbox up`
  from `environment.yaml` (and `requirements*.txt`), or from `python` + `pip` when there is none.
  `--conda-env NAME` reuses an existing env instead; `--advanced` shows the menu.
- No conda on the machine: devbox installs Miniforge into `~/.devbox/conda` first, inside a one-off
  container (same image and allowlist; the installer never runs on the host), from its GitHub
  release checked against the published sha256. `CONDA_ROOT` then points there. Your shell rc
  files are not touched; `~/.devbox/conda/bin/conda` works on the host too.
- Other roles (`--role backend`, `none`) get the conda menu as before, and no install: devbox
  says how to get conda, and `devbox doctor` fails, when a project has an `environment.yaml`.

Two ways to give the container a Python env:
- **Reuse a host env** (`CONDA_ENV=perfectsmile`): `$CONDA_ROOT` is mounted read-only at its path.
  Nothing to build, but the env must already exist on this machine.
- **Build one for the project** (`ENV_SETUP`): devbox builds `CONDA_ENV`, a path such as
  `~/.devbox/envs/<project>/env`, in a one-off container. That container uses the same image,
  mounts and network allowlist, with no Claude and no GPU, so the project's install scripts never
  run on the host. The env sits at the same path inside and out, so it also works on the host.
  For ml2perfect-smile, `devbox init` suggests:
  ```bash
  CONDA_ENV=~/.devbox/envs/ml2perfect-smile/env
  ENV_SETUP='conda env create -p "$DEVBOX_ENV" -f environment.yaml && "$DEVBOX_ENV/bin/pip" install -r requirements-dev.txt'
  ```
  `devbox up` and `devbox job` run it when the env is missing, or when `ENV_SETUP` or one of
  `ENV_SETUP_FILES` (`environment.y*ml requirements*.txt setup.py setup.cfg pyproject.toml`) has
  changed since the last build (`ENV_SETUP_FILES` also covers `uv.lock`). When the container is
  already running, `devbox up` leaves it as it is and warns that its env is older than the
  project's files; `devbox up --rebuild` then builds the env again and remakes the container
  (Claude continues). `--rebuild` also forces a build when nothing changed; `devbox setup --force`
  builds without touching the container (none may be running on the env). The log goes to `.devbox/logs/setup-*.log`. The package cache lives on the
  `devbox-cache-<user>` volume, so rebuilds don't download everything again. The env is rebuilt
  from scratch, never patched: what Claude installed by hand (with `CONDA_MODE=rw`) is gone after
  a rebuild. Put lasting changes in the project's files.

**venv projects (uv).** The image has [uv](https://docs.astral.sh/uv/) (pinned, `UV_VERSION` in the
Dockerfile), so a repo whose `make setup` runs `uv venv -p 3.10 .venv && uv pip install -e '.[dev]'`
(ml2modules) works in two ways:
- **By hand:** `devbox sh`, then `make setup`. The `.venv` lives in the project and survives restarts.
- **With `ENV_SETUP`:** `CONDA_ENV` is then the venv's path, and the containers activate it like a
  conda env. `devbox init` proposes the command from the project's Makefile or `uv.lock`:
  ```bash
  CONDA_ENV=~/.devbox/envs/ml2modules/env
  ENV_SETUP='uv venv -p 3.10 "$DEVBOX_ENV" && uv pip install -p "$DEVBOX_ENV/bin/python" -e ".[dev]"'
  ```

uv downloads a Python the image doesn't have (3.10 on an Ubuntu 24.04 image) from
`releases.astral.sh`, falling back to GitHub releases; both are on the allowlist. Downloaded Pythons
and uv's package cache live on the cache volume (`~/.cache/uv`), so venvs keep working after
`devbox restart`. Such a venv points at that Python, which exists only in containers: on the host,
run `make setup` again.

## Jobs
`devbox job -- CMD` starts `<name>-job-<date>-<time>`: the same image, env, mounts, GPUs, firewall
and secrets as Claude's container, but no Claude, no `~/.claude`, no ports and the env read-only.
The output goes to `.devbox/logs/<job>.log` (same path inside and out).
```bash
devbox job --gpus device=1 -- python train.py --epochs 50   # GPU 1 only; GPUS stays for Claude
devbox jobs                                                 # name, running / exit N, started, ran, GPUs, log
devbox job logs -f 101500                                   # follow until it ends (ID: timestamp suffix or name)
devbox job stop 101500                                      # SIGTERM, SIGKILL after 30 s
```
`--gpus` takes what docker takes (`all`, `none`, a count, `device=1`, `device=0,1`) and overrides
`GPUS` for that job only. `devbox prune` removes finished job containers; their logs stay, and
`devbox jobs` still lists them as `removed`.

**Telegram notice.** If Telegram is set up, a finished job posts its exit code, how long it ran,
the command and the last 20 log lines to the project's topic. It goes to the chat itself if the
project has no topic yet. A small process on the host (`setsid`, survives closing the terminal)
waits for the job, then calls the Bot API with the bot's token. The token never enters the job
container. `JOB_NOTIFY=off` turns it off. Its own log is `.devbox/logs/notify.log`.

## Samples and patient data
Claude builds and tests the scripts on samples; you run them on the full data with
`devbox job -- …` (or `devbox run -- …`). Anything Claude reads goes to the API, so samples from patient data must be
anonymised:
- **`SAMPLES_ANONYMIZE`**: a command run on the host for each picked sample, with IN and OUT as
  `$1 $2`, e.g. `python scripts/anonymize.py "$1" "$2"`. Claude sees only the output, and the
  dataset isn't mounted into the container at all.
- Or keep an **anonymised folder inside the project** and sample from it; nothing extra gets
  mounted.

## Roles: agent templates for new projects
`devbox up` in an **empty folder** (nothing but `.git`, `.devbox.conf`, `.devbox/`) first gives it
the agent setup of a role: hooks, skills, rules and `settings.json` in `.claude/`. The default role
is `ml`, the ML template [ml2danlapko-agent-template](https://github.com/smile2impress/ml2danlapko-agent-template).
- `devbox up --role NAME` (or `ROLE=NAME` in `.devbox.conf`; the first-run menu asks in an empty
  folder) picks another role. A role without a template, or `--role none`, adds nothing, so the
  folder gets no ml files.
- `ROLE_TEMPLATES` maps roles to git URLs, e.g. in `~/.config/devbox/default.conf`:
  `ROLE_TEMPLATES+=( "backend=git@github.com:smile2impress/<backend-template>.git" )`.
- A folder with files in it is never touched: an existing repo keeps its own setup.
- Role `ml` also gives every project a conda env built on the first `up`, and installs conda if the
  machine has none ([Project env](#project-env-conda-or-uv)). Other roles don't.
- The template is cloned on the host with your git credentials (containers have none) and copied
  the way its `sync.sh` does: `claude/` → `.claude/`, `templates/settings.json` →
  `.claude/settings.json`, plus `.claude/template-version`. Per-repo files (`AGENTS.md`, `CLAUDE.md`,
  prod S3 prefixes) are the template's `agent-bootstrap` skill's job. A failed clone only warns.

## Setup flags and changing answers later
Every first-run question has a flag on `devbox up`, `devbox restart` and `devbox init`. A question
answered by a flag isn't asked. Answers are words, not menu numbers. `devbox up --help` lists the
same flags, one line each.
- `-y`: ask nothing; the recommended answer for every question no flag answers. Those include the
  Claude login (a token, made in your browser) and Telegram setup, which still talk to you: skip
  them with `--login later --telegram no`.
- `--advanced`: also ask the questions marked "no" below.

| Question | Flag | Asked by default | Setting, file |
|---|---|---|---|
| GPUs for containers | `--gpus all\|none\|device=1\|device=0,1` | yes | `GPUS`, machine |
| Containers' network | `--network ip\|proxy\|open` | no: `ip` (allowlist by IP) | `FIREWALL` (1, proxy, 0), machine |
| When should Claude ask before acting | `--ask always\|commands\|never` | no: `never` (`commands` with an open network) | `CLAUDE_ARGS`, machine |
| What still asks, with nobody at the prompt | `--approvals approve\|refuse\|wait` | no: `approve`, logged | `APPROVALS` (allow, deny, ask), machine |
| Claude's history, sessions and login in containers | `--claude-home shared\|container\|host` | no: `shared` (apart from the host, shared by the containers) | `CLAUDE_HOME` (devbox, container, host), machine |
| Your shell in containers | `--shell bash\|zsh\|fish` | no: your `$SHELL` | `LOGIN_SHELL`, machine |
| Your config to bring along | `--dotfiles all\|none\|'.bashrc .tmux.conf'` | no: `all` found in `~` (and the dotfiles repo they link into) | `DOTFILES`, machine |
| Build the image now | — (`-y`: yes; `up` builds it anyway) | yes | — |
| Claude login for containers | `--login token\|later` | yes | `devbox login` |
| Set up Telegram | `--telegram yes\|no` | yes | `devbox tg setup` |
| Agent template of an empty folder; `ml` also means a conda env (and conda) | `--role ml\|none\|…` | yes, in an empty folder (default `ml`) | `ROLE`, project |
| Conda env | `--conda-env NAME\|PATH\|new` (new: built in a container from the project's files), `--env-setup CMD` (the build command; implies new) | role `ml`: no, `new`; other roles: yes | `CONDA_ENV`, `ENV_SETUP`, project |
| Can Claude install into it | `--conda-mode ro\|rw` | yes | `CONDA_MODE`, project |
| Sibling repos (read-only) | `--siblings all\|none\|ml2cv,ml2txparser` | yes | `RO_MOUNTS`, project |
| Data folders (read-only) | `--data DIR` (repeatable) | no menu: flag only | `RO_MOUNTS`, project |
| Another read-only folder | `--data DIR` | no | `RO_MOUNTS`, project |
| Writable folder for outputs | `--rw DIR` (repeatable) | yes | `RW_MOUNTS`, project |
| Dataset samples | `--samples DIR[:N]`, `--samples-glob`, `--samples-seed`, `--samples-anonymize CMD` | yes | `SAMPLES…`, project |
| Port to forward | `--port 6006` (repeatable) | yes | `PORTS`, project |
| Secrets file | `--env-file FILE` | yes | `ENV_FILE`, project |
| Extra domains for the allowlist | `--allow-domains 'a.com b.com'` | yes (not with an open network) | `ALLOW_DOMAINS`, project |
| Editor extensions | `--ide project\|all\|none\|ID,ID` | no: `project` (those for the project's languages) | `IDE_EXTENSIONS`, project |

The first run with nothing asked:
```bash
devbox up -y --gpus device=1 --data /mnt/ml2datasets/diseases --conda-env new --login later --telegram no
```

**Changing an answer later.** Give the same flag to `devbox up` (or `devbox restart`). devbox saves
the answer and, when the container exists already, remakes it with the new settings; Claude
continues with `--continue`:
```bash
devbox up --gpus device=1          # another GPU
```
```bash
devbox up --claude-home container  # the "history, sessions and login" answer
```
```bash
devbox up --data /mnt/ml2datasets/diseases --port 6006   # lists grow: one more mount, one more port
```
- The answer goes into the file its question writes: machine answers into
  `~/.config/devbox/default.conf` (every project, from its next restart), project answers into
  `.devbox.conf`. If the project's `.devbox.conf` already sets a machine key (say `GPUS=…` for
  this project only), it is changed there.
- A flag that changes nothing saved (the same answer again) leaves a running container alone.
- `--login token` logs in again (as `devbox login`), `--telegram yes` sets up Telegram if it isn't
  yet (as `devbox tg setup`), `--ide all|project` adds extensions from your editor.
- The same goes for `devbox up --samples DIR`: a container without a mount for DIR is remade with
  one.
- Removing a mount, port or domain: edit the file (plain bash), then `devbox restart`.
- `devbox init` asks again, with your current settings as the defaults. It changes the machine part
  only if you say so, give a machine flag, or add `--advanced`. Then `devbox restart` to apply.
- `devbox restart --all` restarts every running container, for a machine setting that should apply
  everywhere now.

## Who decides what Claude does
1. The **project's CLAUDE.md**, for its conventions and guardrails.
2. **Your `~/.claude/CLAUDE.md`**, for personal preferences.
3. **[`devbox-rules.md`](devbox-rules.md)**, the container defaults. These apply only where the two
   above say nothing. Use `CLAUDE_RULES=none` or `CLAUDE_RULES=/path/to/rules.md` in
   `.devbox.conf` to replace them.

## Windows and WSL2
devbox runs inside a WSL2 distro (Ubuntu) as on Linux; `devbox doctor` checks the points below.
Not yet tried on a real machine: tell us what breaks.
- **Everything in the distro**: clone devbox and the projects into `~` with the distro's git, and
  install conda there. A project on `/mnt/c` is slow and file modes (`chmod 600` on tokens) don't
  hold. Line endings are LF whatever `core.autocrlf` says (`.gitattributes`).
- **Docker Engine in the distro** (recommended): turn on systemd, `[boot]` `systemd=true` in
  `/etc/wsl.conf`, then `wsl --shutdown`. Without it `/` is a private mount and `devbox up` fails
  ("not a shared or slave mount": the live mounts at `/mnt/devbox` need a shared one);
  `sudo mount --make-rshared /` after each start also does. For VS Code, set
  `dev.containers.executeInWSL` so Dev Containers finds this Docker.
- **Docker Desktop** (WSL integration on) works too, but `devbox mount` doesn't reach the containers:
  edit `.devbox.conf` and `devbox restart` instead.
- **Firewall**: `FIREWALL=1` needs ipset in the WSL kernel. Without it every container stops at
  start; use `FIREWALL=proxy`.
- **GPUs**: the Windows NVIDIA driver plus nvidia-container-toolkit in the distro (Docker Desktop has
  it). CUDA works; EGL rendering and NVENC (`NVIDIA_CAPS` graphics, video) may not, and `devbox stats`
  can't tell which container holds GPU memory.
- **Uptime**: containers live as long as the WSL VM. Windows sleep, a reboot or `wsl --shutdown`
  stops Claude and running jobs; `devbox up --continue` picks the conversation up again.

## Development
```bash
make check   # shellcheck + unit tests, no Docker (~5 s)
make smoke   # build the image and run real containers, with and without the firewall
```
CI runs both on every push. The design, the trade-offs and the rollout plan are in
[docs/design.md](docs/design.md).
