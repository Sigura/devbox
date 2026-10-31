# ml2claude-devbox: Claude Code in a sandbox

`devbox` runs Claude Code for a project inside its own Docker container. Claude can only see what
you mount and can only reach allowlisted hosts, but it still works with your real tools: the
project's own conda env or venv, NVIDIA GPUs, read-only datasets and sibling repos. You drive it from Telegram, or attach
from VS Code.

- **Same paths inside and out.** The project, `~/.claude` and datasets are mounted at their
  host paths, and the container runs as your user. Conda envs, symlinks, file ownership and
  Claude's session history (`--continue` / `--resume`) work unchanged.
- **Safe by default.**
  - Conda, the project env and datasets are mounted read-only. Your own conda is never mounted.
  - Nothing is installed on the host: devbox's conda and project envs live in Docker volumes.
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
  into a Docker volume, with devbox's own conda, and rebuilds it when they change. `uv` is in the image. See [Project env](#project-env-conda-or-uv).
- **GPU-ready.** `--gpus`, EGL/video capabilities for rendering, and a large `/dev/shm` for PyTorch.
- **VS Code and Cursor.** `devbox code` attaches through Dev Containers, with no SSH into the
  container. Your extensions come along: pick them once from your editor's list (`devbox init` or
  `devbox ide import code`), and each one is installed once per machine. See
  [Editors](#editors-vs-code-and-cursor).
- **One image, many containers.** `ls`, `stats`, `upgrade`, `images`, `prune`, `clean`, and `--all` across
  projects.

## Requirements
- A Linux workstation with Docker (your user in the `docker` group, or rootless Docker), or
  Windows with WSL2: see [Windows and WSL2](#windows-and-wsl2).
- [nvidia-container-toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/) for GPUs.
- To reach the containers from a laptop's Docker client, Docker 25 or newer on the workstation
  ([Docker versions](#docker-versions-workstation-and-laptop)).
- No conda needed: devbox installs its own when a project needs one ([Project env](#project-env-conda-or-uv)).
  Your conda, if you have one, isn't used or changed.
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
If Claude starts with `--channels ignored … Channels are not currently available`, Claude Code refused
Telegram for your account. Check on the host with `claude --channels plugin:telegram@claude-plugins-official`.
If the host refuses it too, an Owner of your claude.ai Team/Enterprise organization has to enable
*Organization settings → Claude Code → Channels*. If it works on the host, the `devbox login` token may
not carry channels: `/login` in the container, then `rm ~/.config/devbox/claude.env` and `devbox restart`.
`--channels blocked by org policy` is the same refusal from the organization's policy: the topic still
opens, but Claude never gets the messages (`devbox tg check` fails on it).

Something not working, or a new machine? `devbox doctor` checks what a first run needs and says how to fix
each problem. A wrong answer: `devbox restart --FLAG VALUE` changes it
([how](#setup-flags-and-changing-answers-later)), and `devbox init` runs the menus again. Both files
are plain bash, and [`devbox.conf.example`](devbox.conf.example) lists every setting.

## From a laptop, step by step
The usual setup: the containers run on a GPU workstation, and you work from a laptop. Nothing runs
on the laptop but VS Code and the Docker client, and nothing listens on a new port: everything goes
over your normal SSH login to the workstation. Below, `ws` is the workstation's name in the laptop's
`~/.ssh/config` and `~/project` the project's folder on the workstation.

**Once per laptop**
1. `ssh ws` works without a password prompt (an SSH key), and Docker's client is installed
   (Docker Desktop, or just `docker-ce-cli`; no daemon needed).
2. A Docker context, so the laptop's Docker drives the workstation's:
   ```bash
   docker context create ws --docker "host=ssh://ws" && docker context use ws
   ```
   `docker ps` now lists the workstation's containers; `docker context use default` switches back
   to the laptop's own Docker. `client version … is too new` here means the workstation's Docker is
   too old: see [Docker versions](#docker-versions-workstation-and-laptop).
3. VS Code with the **Dev Containers** extension, and in your user settings (so your git
   credentials stay out of the containers):
   ```jsonc
   "dev.containers.copyGitConfig": false,
   "dev.containers.gitCredentialHelperConfigLocation": "none"
   ```

**Once per workstation** (`ssh ws`)
1. devbox itself ([Quick start](#quick-start)): the clone and the `~/.local/bin/devbox` link.
2. `devbox doctor`: each FAIL names its fix. It also warns when Docker there is too old for your
   laptop's client.
3. The first `devbox up` asks the machine questions. **Claude login: with Telegram, choose "log in
   inside the container"**, not the token: the `devbox login` token can't load an organization's
   policy, so Telegram stays off, and it overrides a later `/login` on every start.

**First start of a project** (on the workstation)
```bash
cd ~/project                                  # always in the project folder, never in ~
devbox up --data /mnt/ml2datasets/diseases/   # first time: the project's questions
devbox attach                                 # Claude in tmux
```
A new, empty project starts with a role's agent template ([Roles](#roles-agent-templates-for-new-projects)):
```bash
mkdir ~/newproject && cd ~/newproject && git init
devbox up --role ml     # the default: the ML template (hooks, skills, rules in .claude/)
devbox up --role web    # a role without a template in ROLE_TEMPLATES adds nothing: no ML files
```
In Claude, `/login` once per machine (it prints a link: open it on the laptop, paste the code back).
`/status` then shows your claude.ai login and, with Telegram, the channel as active; if it isn't,
`/mcp` → reconnect `telegram`. `C-b d` leaves Claude running; closing the SSH session does too.

**VS Code** (on the laptop), either way:
- *Dev Containers: Attach to Running Container…* → the project's container (named after its folder),
  then *File → Open Folder* → `~/project`'s full path (later *Open Recent*). One window, no SSH
  window.
- Or a *Remote-SSH* window to `ws`, and in its terminal `cd ~/project && devbox code`: it opens a
  second window attached to the container, through the same SSH host. devbox needs the laptop's
  name for the workstation (the `Host` in the laptop's `~/.ssh/config`; default the workstation's
  `hostname -s`): if they differ, `devbox up --ssh-name ws` once (`SSH_NAME` in the machine settings).

Pick the project's container: the list also has **`devbox-tg`** (the Telegram daemon, one per
machine) and **`devbox-proxy`** (with `FIREWALL=proxy`), devbox's own services. In the attached
window the terminal is inside the container; `tmux attach -t claude` there is Claude's session.

**Every day after that**: `ssh ws`, `cd ~/project && devbox up` (it only starts what's stopped), then
VS Code's *Attach* (or *Open Recent*), or Telegram. `devbox ls` shows what runs.

**What went wrong on the first real setup, and the fix** (why each happens: [FAQ](#faq))

| You see | Why, and what to do |
|---|---|
| `client version 1.52 is too new. Maximum supported API version is 1.41` | Docker on the workstation is older than the laptop's client: upgrade it there ([Docker versions](#docker-versions-workstation-and-laptop)) |
| Claude asks for `/login` on every start; `/status` shows `CLAUDE_CODE_OAUTH_TOKEN` | The `devbox login` token wins over `/login`: `rm ~/.config/devbox/claude.env`, `devbox restart`, `/login` once more |
| `Channels are not currently available`, or `Organization policy: Couldn't load … (401)` | The same token. If it remains after `/login`: your claude.ai organization's Owner enables *Claude Code → Channels* |
| The project's topic opens (*Session started*), but Claude never answers there; Claude's first lines say `--channels blocked by org policy` | The organization of the account logged in inside the container has Channels off. Its Owner enables *Organization settings → Claude Code → Channels* (`channelsEnabled`). `devbox tg check` fails on it; `/status` in `devbox attach` says `Channels: Configured but not active (blocked by org policy)` and shows the account |
| `devbox: /home/you is not a project folder` | A new terminal starts in `~`: `cd ~/project` first |
| `no such file or directory: ~/powerlevel10k/…` in the container's shell | Run `devbox restart` with a current devbox: what your rc file sources from `~` is mounted read-only ([dotfiles](#your-shell-and-dotfiles-login_shell-dotfiles)) |
| `devbox code` does nothing | Run it in the Remote-SSH window's own terminal, or use *Attach* on the laptop |
| `devbox code` from Remote-SSH: *Could not resolve host*, or *cannot attach to the container … it no longer exists* | The new window needs the laptop's name for the workstation: `devbox up --ssh-name <Host in the laptop's ~/.ssh/config>` ([FAQ](#faq)) |
| `no sessions` from `devbox attach`, or `EACCES` for transcripts | An old devbox ran `docker exec` as root: update devbox |
| `devbox tg logs`: `getUpdates 409` for a minute after a restart | The old daemon's request was still open at Telegram; it clears by itself. Lasting 409s (`devbox tg check` warns once the daemon is up 2 minutes): another program reads the same bot ([FAQ](#faq)) |
| `devbox tg setup`: `3 conflict(s); resolve …/merged.ts` | Fixed in a current devbox: update it and run `devbox tg setup` again |
| No topic for the project; `devbox tg logs` has no `session pid … in <project>` line | Telegram is off for the project: `devbox tg check` says where (a settings file's `enabledPlugins`, or switched off in `/mcp`, which the container undoes at start); then `devbox restart` |
| `devbox tg setup` stops at "waiting up to 5 min" | You chose to pair another account (n to "Keep them as they are"): message the bot from it, or `Ctrl-C` to stop waiting (setup goes on) |

## Commands
| Per project (run in the project, or `devbox -n <container> …` from anywhere) | |
|---|---|
| `devbox up [--continue\|--resume ID] [--rebuild] [--role ROLE] [--samples DIR[:N] …] [setup flags]` | create or start the container; Claude runs in tmux. An empty folder first gets the role's agent template (default `ml`, see [Roles](#roles-agent-templates-for-new-projects)). [Setup flags](#setup-flags-and-changing-answers-later) answer the first-run questions, or change a saved answer |
| `devbox` | in a project: `devbox up`; in devbox's own clone: the first steps, nothing started |
| `devbox init [setup flags]` | the first-run questions again; the current settings are the defaults (`--advanced` asks every one) |
| `devbox approvals` | what still makes Claude ask in the container, how `APPROVALS` answers it, the last answers |
| `devbox attach` / `sh` / `code` | tmux / login shell (`LOGIN_SHELL`) with conda / VS Code attached; a stopped container is started first. Run them in the project folder (devbox refuses `~`); from a laptop see [step by step](#from-a-laptop-step-by-step) |
| `devbox run -- CMD…` | long job in a new tmux window, log in `.devbox/logs/` |
| `devbox job [--gpus G] -- CMD…` | full run in its own container (same env/mounts/GPU, no Claude), log in `.devbox/logs/`; `--gpus` for this job only |
| `devbox jobs` | this project's jobs: state or exit code, start, run time, GPUs, log |
| `devbox job logs [-f] [ID]` / `job stop ID` | a job's log (`-f` follows it until the job ends) / stop it; ID = name or timestamp suffix, none = the newest |
| `devbox setup [--force]` | build the project env with `ENV_SETUP` (`up` and `job` do it when the deps change) |
| `devbox samples DIR[:N]` | only (re)fill `inputs/samples/<DIR>`: all entries, or N random ones; `--samples-refresh` re-picks |
| `devbox mount SRC [rw]` / `umount NAME` | live-mount a folder at `/mnt/devbox/<name>` (sudo) |
| `devbox ide list` / `import FILE\|code\|cursor` / `sync` | editor extensions for the container: show / add from a shared list or your editor's / install now |
| `devbox restart [--rebuild] [setup flags]` / `stop` / `down` | recreate with `--continue`, so changed settings apply / stop / remove (history stays in `~/.claude`) |
| `devbox doctor` | what a first run needs, one line each: Docker access, image vs this checkout, Claude login (fails on the `devbox login` token with Telegram, notes it when it overrides a `/login`), Telegram (`tg check`), firewall/proxy, conda env, mounts, GPUs (fails on `no-cgroups = true` in NVIDIA's runtime config and when the running container can't open its GPU, "Failed to initialize NVML"; notes Docker's systemd cgroup driver). Each FAIL names its fix; exit 1 if any. `info` lines: the Claude account (email) the host and the containers are logged in with, the sshd port for VS Code Remote-SSH, the `docker context create` line for VS Code on a laptop, Docker's API version (and a warning when it's too old for current clients, or when `docker-ce` comes from another Ubuntu release's repository), the `ssh -t … devbox attach` line for a terminal on another machine, what to check when Telegram channels are refused, CPUs/load/memory, free disk where Docker keeps images and volumes, each GPU's memory and load and which devbox containers have it, which host GPU is `cuda:N` in the containers (and, while running, what the container sees), the container's and jobs' CPU and memory, forwarded ports (or one taken on the host), the project's Telegram topic and job notices, every devbox container running or stopped (this project's in bold) |
| `devbox help` / `help CMD` / `CMD --help` | every command, with its options / just the lines about CMD |
| `devbox --version` | this checkout's commit, and whether the image was built from it |

| Fleet | |
|---|---|
| `devbox ls` / `stats` | all containers and jobs, current or outdated image / CPU, memory, GPU |
| `devbox build` / `upgrade [-y]` | new image (`:latest` + `:<date>`) / build, then restart the running containers (asks first on a terminal) |
| `devbox images` / `prune [--cache] [--dry-run] [-y]` | tags and who uses them / clean up stopped containers, finished jobs, old tags, caches; lists what goes and asks first on a terminal, `--dry-run` only lists |
| `devbox stop\|down\|restart --all [-y]` | whole fleet (asks first on a terminal) |
| `devbox clean [--dry-run] [-y]` | stop and remove every devbox container (projects, jobs, Telegram daemon, proxy) and every `devbox-claude` image; volumes (conda, envs, caches) and `~/.claude` stay; lists them and asks first on a terminal |

| Telegram ([setup](telegram/README.md)) | |
|---|---|
| `devbox login` | long-lived Claude login for containers (`claude setup-token`). Not with Telegram: it keeps channels off and overrides `/login`; there, `/login` in `devbox attach` once per machine (`doctor` fails on the mix) |
| `devbox tg setup` | first run (also offered by `devbox init`): plugin, patch, token, topics, pairing, hooks; safe to re-run |
| `devbox tg check` | token, topics on, paired chats, patch, daemon (and lasting `getUpdates 409`s: another program reads the bot); what to do when one fails ([troubleshooting](telegram/README.md#troubleshooting)) |
| settings | `TG_BOT=NAME` (`.devbox.conf`): a bot of its own for this project, then `devbox tg setup` in it; `TG_DAEMON=off`: no daemon container; `JOB_NOTIFY=off`: no message when a job ends |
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
- Claude's folder-trust question ("Yes, I trust this folder") doesn't stop it either: session.sh
  marks the project folder trusted in the container's Claude config before Claude starts (that
  path only; the container is the sandbox).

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
  folders: bring them in `DOTFILES`, or let your rc file bring them (next point).
- **What your rc files source from `~` comes too**, read-only, without listing it: `source
  ~/powerlevel10k/powerlevel10k.zsh-theme` or `[[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh` in a
  `DOTFILES` rc file mounts `~/powerlevel10k` and `~/.p10k.zsh` (the folder or file directly under `~`).
  `devbox up` says which. Not brought: credentials and history (as above), and a sourced file that
  seems to set a secret (`…TOKEN=`, `…API_KEY=`): move that to `ENV_FILE`. Only literal `~/…` or
  `$HOME/…` paths are seen; one built from a variable still needs a `DOTFILES` entry.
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

**From another machine** (your laptop, with the containers on a workstation): there is no SSH into a
container and no port to open. You SSH to the host, on its usual port, and reach the container from there.

The whole first-time setup is in [From a laptop, step by step](#from-a-laptop-step-by-step); in short:
1. **Laptop, once:** a Docker context, so the laptop's Docker CLI drives the workstation's Docker
   over SSH (details below):
   ```bash
   docker context create ws --docker "host=ssh://ws" && docker context use ws
   ```
2. **Workstation** (`ssh ws`): in the project folder, `devbox up` with its options, e.g.
   `cd ~/project && devbox up --data /mnt/datasets/x`. The first run asks the setup questions.
   Always run devbox **in the project folder**: a new terminal starts in `~`, and devbox refuses `~`
   as a project.
3. **Claude login, once per machine:** `devbox attach` (from step 2's terminal, or
   `ssh -t ws 'cd ~/project && ~/.local/bin/devbox attach'`), then `/login` in Claude. With Telegram,
   if the channel didn't connect, `/mcp` and reconnect `telegram` (or `devbox restart`).
   `C-b d` leaves Claude running.
4. **VS Code on the laptop:** *Dev Containers: Attach to Running Container…* → the project's
   container (named after the folder), then *File → Open Folder* → the project's path on the
   workstation (later *Open Recent*). Its terminal is in the container: `tmux attach -t claude` there
   is Claude's session.
   - Instead of a local window, a *Remote-SSH* window to `ws` works too: `cd ~/project && devbox code`
     in its terminal opens the container in a new window, through that SSH host (`devbox up
     --ssh-name ws` once if the laptop calls the workstation something else than its `hostname -s`).
   - The list also shows **`devbox-tg`** (the Telegram daemon: one per machine, polls the bot for
     every project, restarts with Docker) and **`devbox-proxy`** (with `FIREWALL=proxy`). They are
     devbox's own services, kept running on purpose; don't attach to them. `devbox ls` lists the
     project containers.

More on each way in:
- **VS Code (recommended): a Docker context over SSH.** Your laptop's Docker CLI talks to the
  workstation's Docker through your normal SSH login, so VS Code attaches in one step, with no
  Remote-SSH window. The laptop needs only the Docker CLI (Docker Desktop or `docker-ce-cli`, no
  daemon needed) and an SSH key that logs in to the workstation without a password prompt:
  ```bash
  docker context create workstation --docker "host=ssh://you@workstation"
  ```
  ```bash
  docker context use workstation
  ```
  Then in local VS Code: *Dev Containers: Attach to Running Container…* → the project's container.
  The folder is at the same path as on the workstation (*File → Open Folder* the first time; later
  *Open Recent*). Back to the laptop's own Docker: `docker context use default`. `docker context ls`
  marks the active one. `docker context use` is global for your user; to target the workstation
  without switching, use `docker --context workstation ps` for one command, or
  `export DOCKER_CONTEXT=workstation` in one shell. `devbox doctor` on the workstation prints the
  `docker context create` line for it. `client version … is too new`: the workstation's Docker is
  older than the laptop's client ([Docker versions](#docker-versions-workstation-and-laptop)).
- **VS Code, the other way:** *Remote-SSH: Connect to Host…* → `you@workstation`, then in that
  window's integrated terminal `cd` to the project and run `devbox code` (or *Dev Containers: Attach
  to Running Container…*). The `code` command exists only in VS Code's own terminal, not in a plain
  `ssh` session.
- **Terminal:** join Claude's tmux session; `C-b d` detaches and leaves Claude running:
  ```bash
  ssh -t you@workstation 'cd ~/project && ~/.local/bin/devbox attach'
  ```
  `ssh host 'CMD'` doesn't read `~/.zshrc`, so give devbox's full path, or put
  `export PATH="$HOME/.local/bin:$PATH"` in `~/.zshenv`. `devbox doctor` prints this line for your
  host and project.
- **By hand**, without devbox: `docker exec -it -u "$(id -u):$(id -g)" <container> tmux attach -t claude`.
  Always pass `-u`: a bare `docker exec` is root, which can't write your `~/.claude` (Claude reports
  EACCES) and doesn't see your tmux session ("no sessions").
- Before the first remote attach, turn off Dev Containers' credential forwarding
  ([design doc 3.6](docs/design.md#36-vs-code)). With a Docker context it copies your *laptop's*
  `~/.gitconfig` and git credentials.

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
**Nothing is installed on the host.** devbox has its own conda and builds every project env in a
container, into Docker volumes that the project's containers mount at fixed paths:
- **devbox's conda:** [Miniforge](https://github.com/conda-forge/miniforge) in the volume
  `devbox-conda-<you>`, one per machine, shared by every project, at `~/.devbox/conda` in
  containers. Your own conda (`~/miniconda3`, `~/anaconda3`, `/opt/conda`, …) is never mounted, run
  or written to, and keeps working on the host as it is.
- **Installed on first use:** the first env build that needs conda installs it, in a one-off
  container (same image and allowlist). The release is looked up on the host (with `$GITHUB_TOKEN`
  if you have one; it never enters a container), and the installer is checked against the sha256
  GitHub publishes. It takes a minute and ~700 MB, once. The log goes to `.devbox/logs/conda-*.log`.
  A uv project (a venv) never triggers it.
- **One env per project**, in a volume of its own (`devbox-env-<project>-<hash>`, labelled with the
  project), at `~/.devbox/envs/<project>/env` in containers.
- **Read-only** in every container but the one that builds it: conda and the env can't be broken
  by Claude. `pip install` in Claude's container goes to the container's own `~/.local` and is gone
  after a restart; lasting deps go in the project's files. `CONDA_MODE=rw` makes the env's volume
  writable for Claude (still not on the host; a rebuild drops what was added by hand).
- Package caches (conda, pip, uv) are on the `devbox-cache-<you>` volume, so rebuilds don't
  download everything again.
- Small state files on the host: `~/.devbox/state/` (which volume was built from which deps).
- Volumes stay when containers go (`down`, `restart`, `upgrade`). To free the space:
  `docker volume ls --filter label=devbox.volume=1`, then `docker volume rm …`. devbox installs or
  builds again when one is missing.

**Which projects get an env.** Role `ml` (the default) gives every project one without asking,
built on the first `devbox up` from `environment.yaml` (and `requirements*.txt`), or from
`python` + `pip` when there is none. Other roles (`--role backend`, `none`) get a menu: a new env
(the default when the project lists its deps) or none (the image's Python; a `.venv` you make in
the project works too, but lives in the project folder on the host). `--conda-env new|none|PATH`
answers it; `--advanced` shows the menu for role `ml` too. `PATH` is an env folder of yours that
already exists, mounted read-only; devbox builds nothing there.

**Moving from your own conda.** devbox used to mount the host's conda and build envs on the host.
On the next `devbox up` (or `restart`, `setup`, `job`, `init`) it moves such settings over, says
what it does, and deletes nothing on the host:
- a `CONDA_ROOT=…` line in `~/.config/devbox/default.conf` or `.devbox.conf` is removed (your conda
  stays where it is);
- `CONDA_ENV=<name>` (an env of your conda), or a path inside your conda, becomes the project's own
  env, `CONDA_ENV=~/.devbox/envs/<project>/env` with an `ENV_SETUP` built from the project's files
  (the env you had stays as it is);
- an env an earlier devbox built in `~/.devbox/envs/<project>`, or a conda it installed in
  `~/.devbox/conda`, is built again in a volume; devbox says it is no longer used and how to free
  its space (`rm -rf …`), and leaves it to you;
- a running container made with your conda is remade with devbox's (Claude continues).
`devbox doctor` lists what the next `up` will move. Reusing an env of your own conda by name
(`--conda-env perfectsmile`) is refused with the way to the same result: `--conda-env new`.

**How the env is built and kept up to date** (`ENV_SETUP`). devbox builds `CONDA_ENV` in a one-off
container: the same image, mounts and network allowlist, with no Claude and no GPU, so the
project's install scripts never run on the host. For ml2perfect-smile, `devbox init` suggests:
```bash
CONDA_ENV=~/.devbox/envs/ml2perfect-smile/env
ENV_SETUP='conda env create -p "$DEVBOX_ENV" -f environment.yaml && "$DEVBOX_ENV/bin/pip" install -r requirements-dev.txt'
```
`devbox up` and `devbox job` run it when the env is missing, or when `ENV_SETUP` or one of
`ENV_SETUP_FILES` (`environment.y*ml requirements*.txt setup.py setup.cfg pyproject.toml uv.lock`)
has changed since the last build. When the container is already running, `devbox up` leaves it as
it is and warns that its env is older than the project's files; `devbox up --rebuild` then builds
the env again and remakes the container (Claude continues). `--rebuild` also forces a build when
nothing changed; `devbox setup --force` builds without touching the container (none may be running
on the env). The log goes to `.devbox/logs/setup-*.log`. The env is rebuilt from scratch, never
patched. Put lasting changes in the project's files.

**venv projects (uv).** The image has [uv](https://docs.astral.sh/uv/) (pinned, `UV_VERSION` in the
Dockerfile), so a repo whose `make setup` runs `uv venv -p 3.10 .venv && uv pip install -e '.[dev]'`
(ml2modules) works in two ways:
- **With `ENV_SETUP`** (nothing on the host): `CONDA_ENV` is then the venv's path, in its volume,
  and the containers activate it like a conda env. `devbox init` proposes the command from the
  project's Makefile or `uv.lock`:
  ```bash
  CONDA_ENV=~/.devbox/envs/ml2modules/env
  ENV_SETUP='uv venv -p 3.10 "$DEVBOX_ENV" && uv pip install -p "$DEVBOX_ENV/bin/python" -e ".[dev]"'
  ```
- **By hand:** `devbox sh`, then `make setup`. The `.venv` lives in the project folder (on the
  host) and survives restarts.

uv downloads a Python the image doesn't have (3.10 on an Ubuntu 24.04 image) from
`releases.astral.sh`, falling back to GitHub releases; both are on the allowlist. Downloaded Pythons
and uv's package cache live on the cache volume (`~/.cache/uv`), so venvs keep working after
`devbox restart`.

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
- Role `ml` also gives every project an env built on the first `up` without asking
  ([Project env](#project-env-conda-or-uv)). Other roles get a menu for it. Every conda env, whatever
  the role, is built with devbox's own conda.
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
| This machine's name in the laptop's `~/.ssh/config` (for `devbox code` in a Remote-SSH window) | `--ssh-name NAME` (lowercase) | no: `hostname -s` | `SSH_NAME`, machine |
| Your config to bring along | `--dotfiles all\|none\|'.bashrc .tmux.conf'` | no: `all` found in `~` (and the dotfiles repo they link into) | `DOTFILES`, machine |
| Build the image now | — (`-y`: yes; `up` builds it anyway) | yes | — |
| Claude login for containers (`later` = `/login` on first attach; needed for Telegram, and the default once Telegram is set up) | `--login token\|later` | yes | `devbox login` |
| Set up Telegram | `--telegram yes\|no` | yes | `devbox tg setup` |
| Agent template of an empty folder; `ml` also means an env without asking | `--role ml\|none\|…` | yes, in an empty folder (default `ml`) | `ROLE`, project |
| Python env | `--conda-env new\|none\|PATH` (new: built in a container from the project's files with devbox's own conda; none: the image's Python; PATH: an env or venv folder, not one of your own conda's), `--env-setup CMD` (the build command; implies new) | role `ml`: no, `new`; other roles: yes | `CONDA_ENV`, `ENV_SETUP`, project |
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

## Docker versions (workstation and laptop)
With a Docker context, your laptop's Docker client talks to the workstation's Docker daemon, so the
two have to be close enough in version. A client newer than the daemon can handle stops with:
```
Error response from daemon: client version 1.52 is too new. Maximum supported API version is 1.41
```
Docker 29.0–29.2 clients don't step down below API 1.44 (Docker 25); 29.3 and later go down to API
1.40 (Docker 19.03) ([release notes](https://docs.docker.com/engine/release-notes/29/), 29.0.0 and
29.3.0; the client may also say `API version 1.41 is not supported by this client`). `devbox doctor`
on the workstation shows its API version and warns when it's older than either. To compare both ends, run on the laptop:
```bash
docker --context workstation version --format '{{.Client.Version}} (API {{.Client.APIVersion}}) → {{.Server.Version}} (API {{.Server.APIVersion}})'
```
**Fix: upgrade Docker on the workstation** (the containers stop while Docker restarts; images, volumes
and `~/.claude` stay; `devbox up` afterwards). On Ubuntu, from Docker's apt repository:
1. `doctor` also warns when `docker-ce` is built for another Ubuntu release than the one running
   (`…~ubuntu-focal` on 24.04 "noble"): an OS upgrade left Docker's repository behind, so apt never
   offered a newer Docker. Remove the old entry (`grep -rn download.docker.com /etc/apt/sources.list
   /etc/apt/sources.list.d/`) and add the current one as in
   [Docker's install guide](https://docs.docker.com/engine/install/ubuntu/).
2. `sudo apt-get update && sudo apt-get install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin`
   (remove Ubuntu's `docker-compose-v2` and the retired `docker-scan-plugin` first if you have them).
3. GPUs: `sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker`.
4. `devbox doctor`, then `devbox up` in each project.

**Stopgap on the laptop**, when the workstation can't be upgraded yet: pin the client's API to the
daemon's, for example `DOCKER_API_VERSION=1.41 docker --context workstation ps`. VS Code started
from the desktop doesn't see your shell's variables, so give Dev Containers a wrapper:
`printf '#!/bin/sh\nDOCKER_API_VERSION=1.41 exec /usr/bin/docker "$@"\n' > ~/bin/docker-ws && chmod +x ~/bin/docker-ws`,
then `"dev.containers.dockerPath": "/home/you/bin/docker-ws"` in your user settings. If the client
still refuses it, update the laptop's Docker to 29.3 or later (API 1.40 and up) or install an older
client.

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

## FAQ
Answers from setting devbox up on a remote workstation, kept here because the fixes they led to
make the symptoms rare. Each says why, so the next odd case is easier to place. The short version
of the fixes is the table in [From a laptop, step by step](#from-a-laptop-step-by-step).

**Access**

*Can I SSH into the container?* No, and you don't need to: a container has no sshd and opens no
port. SSH goes to the workstation, and from there to the container: VS Code's *Attach* through a
Docker context (one step) or a Remote-SSH window, a terminal with `ssh -t ws 'cd ~/project &&
~/.local/bin/devbox attach'`. sshd in each container would add a daemon, a port and host keys per
container for the same result ([design doc 3.6](docs/design.md#36-vs-code)).

*`ssh ws 'devbox …'` says `command not found`.* A command given to `ssh` runs in a non-interactive
shell, which skips `~/.zshrc`, where `~/.local/bin` usually joins `PATH`. Give the full path
(`~/.local/bin/devbox`) or put `export PATH="$HOME/.local/bin:$PATH"` in `~/.zshenv`.

*Why does devbox refuse to run in `~`?* devbox takes the current folder as the project. In `~`,
`devbox code` or `attach` would start a container named after you with your whole home mounted
read-write. New terminals (VS Code, ssh) open in `~`, so this was easy to do by accident.

*What are `devbox-tg` and `devbox-proxy` in VS Code's container list?* devbox's own services:
the Telegram daemon (one per machine and bot) and the egress proxy (`FIREWALL=proxy`). They run
on purpose, restart with Docker, and are never attached to; your project's container is named after
its folder.

*`devbox code` opens a picker, or nothing.* Over SSH, `code` is VS Code's remote CLI and works only
in the Remote-SSH window's own terminal; elsewhere devbox stops and says so. *Attach* on the laptop
through a Docker context skips it.

*`devbox code` from a Remote-SSH window: "cannot attach to the container … it no longer exists", or
"Could not resolve host".* The new window belongs to the laptop's VS Code. Given only the container,
it looks in the laptop's own Docker (even with a Docker context for the workstation, it can miss a
container that `devbox restart` just made again). So `devbox code` names the SSH host too
(`attached-container+…@ssh-remote+<host>`, the form Dev Containers builds for a container on a
Remote-SSH host), and that has to be the laptop's name for the workstation: the `Host` in its
`~/.ssh/config`, as in the Remote-SSH window's `SSH: …` corner. It defaults to the workstation's
`hostname -s`; when the laptop says something else, `devbox up --ssh-name <it>` once. Lowercase only:
VS Code lowercases that part of the address.

*Why `docker exec -u "$(id -u):$(id -g)"` and never a bare `docker exec`?* The image has no user;
devbox creates yours at start. A bare `docker exec` is root, which (with the capabilities dropped)
can't write your `~/.claude` (Claude: `EACCES` for transcripts, the trust answer not saved) and
doesn't see your tmux session (`no sessions`). devbox's own commands pass `-u`.

**Claude login**

*Claude asks for `/login` on every start.* The `devbox login` token (`~/.config/devbox/claude.env`)
is passed to every container as `CLAUDE_CODE_OAUTH_TOKEN`, which wins over a `/login`. Remove the
file, `devbox restart`, and `/login` once; `/status` should no longer show `CLAUDE_CODE_OAUTH_TOKEN`.
`devbox doctor` fails on the token when Telegram is set up.

*Why does the token break Telegram?* Claude Code checks your organization's policy before it allows
channels, and that request is rejected (401) for a `claude setup-token` token: `/status` shows
`Organization policy: Couldn't load` and `Channels: Configured but not active`. A `/login` in the
container loads the policy. Still refused after that: your claude.ai organization's Owner enables
*Organization settings → Claude Code → Channels*.

*My personal account on the host, the company's in containers: do they clash?* Not by default.
`CLAUDE_HOME=devbox` (one login for all containers) and `container` (one per container) keep the
containers' login apart from the host's `~/.claude`. Only `CLAUDE_HOME=host` shares it, and then a
`/login` on either side replaces the other's.

*Why isn't there a "trust this folder?" question?* The container marks its own project folder
trusted at start: the container is the sandbox, and nobody is at the prompt when it starts.

**Telegram**

*No topic for my project.* A topic opens when the project's Claude connects to the daemon;
`devbox tg logs` then shows `session pid … in <project>`. No such line: the plugin is off for the
project (`devbox tg check` says where: a settings file's `enabledPlugins`, or switched off in `/mcp`,
which the container undoes at start), channels are refused (login, above), or Claude still runs
code from before a `devbox tg setup` (`devbox restart`).

*`getUpdates 409: another poller holds the token`.* Telegram lets one program read a bot's messages.
For a minute after the daemon restarts, it's the previous daemon's request still open at Telegram,
and it clears by itself. Lasting 409s mean a second reader: a Claude with `--channels` outside
devbox, another machine with the same bot, a `devbox-tg-*` for another `TG_BOT`. To be sure, stop
the daemon (`docker stop devbox-tg`), wait 40 s, and call `getUpdates` yourself: a 409 then is
someone else (the token shows up in `ps` for that second; don't do it on a shared machine).

*`another daemon is running`, over and over.* A daemon killed in its container left `daemon.pid`,
and the next one, in a fresh container with pids from 1, got the same pid and took itself for a
live daemon. Fixed in the daemon; an old copy in `~/.claude/scripts` is replaced by `devbox tg setup`.

*`devbox tg setup` waits and nothing happens.* It's waiting for a message from a new account to
pair (you chose to pair another). Message the bot from that account, or `Ctrl-C`: that stops only
the wait, and setup finishes and starts the daemon again. An account that is paired already ends
the wait when it writes.

*`devbox tg setup`: `3 conflict(s); resolve …/merged.ts`.* An older devbox merged its new patch with
its own earlier patch of the same plugin version. A current devbox replaces the earlier patch: run
`devbox tg setup` again.

*The bot token was pasted somewhere.* @BotFather: `/mybots` → the bot → *API Token* → *Revoke*, then
`devbox tg setup` and answer n to "Keep bot …?". Pairing and topics stay.

**Docker on the workstation**

*`client version 1.52 is too new. Maximum supported API version is 1.41`.* The laptop's Docker is
newer than the workstation's can handle; upgrade the workstation's
([Docker versions](#docker-versions-workstation-and-laptop)). A common cause: after an Ubuntu
upgrade, Docker's apt repository still names the old release (`focal` on 24.04), so apt never
offered a newer Docker. `devbox doctor` warns about both.

*What happens to my containers when Docker is upgraded or restarted?* They stop; images, volumes,
`~/.claude` and devbox's settings stay. `devbox up` in the project starts it again (Claude continues),
and with it the Telegram daemon and the proxy.

*`nvidia-smi` in the container: "Failed to initialize NVML: Unknown Error", though `/dev/nvidia*` is
there.* The container can't open its GPU. First check whether any container gets one:
`docker run --rm --gpus device=0 ubuntu:24.04 nvidia-smi -L`.
- That fails too: look at `/etc/nvidia-container-runtime/config.toml`. `no-cgroups = true` is meant
  for rootless Docker; with Docker running as root, NVIDIA's hook then leaves every container's GPU
  devices closed. `sudo sed -i 's/^no-cgroups = true/no-cgroups = false/' /etc/nvidia-container-runtime/config.toml`
  (no Docker restart needed), then `devbox restart`. `devbox doctor` fails on it.
- It works, and the project's container worked before: it lost its GPU. GPUs given with `--gpus`
  are set up by NVIDIA's hook behind Docker's back, and with Docker's systemd cgroup driver a
  `systemctl daemon-reload` on the host (apt upgrades run one) takes them away from running
  containers ([NVIDIA's troubleshooting](https://github.com/NVIDIA/cloud-native-docs/blob/main/container-toolkit/troubleshooting.md)).
  `devbox restart` makes the container again with its GPU (Claude continues). To keep it from
  happening, switch Docker to the cgroupfs driver: `"exec-opts": ["native.cgroupdriver=cgroupfs"]`
  at the **top level** of `/etc/docker/daemon.json`, next to `"runtimes"` (inside the `nvidia`
  runtime it's ignored), then `sudo systemctl restart docker` (the containers stop; `devbox up` in
  each project). `docker info -f '{{.CgroupDriver}}'` then says `cgroupfs`; `doctor` notes it while
  it says `systemd`.

*Do I need BuildKit or buildx?* No. The image builds with plain `docker build` on any Docker; where
buildx is installed (Docker 23+), Docker uses BuildKit by itself.

*`Unexpected error when forwarding signal: 'Operation not permitted'` in a container's log.* An
older devbox dropped `CAP_KILL`, so tini (root) couldn't pass `docker stop`'s signal to your
processes, which were then killed outright. A current devbox keeps it for the start-up only;
`devbox restart` (and `docker rm -f devbox-tg; devbox up` for the daemon) applies it.

**Shell**

*`no such file or directory: ~/powerlevel10k/…` in the container's shell.* Only `DOTFILES` and what
their rc files `source` from `~` are mounted. A current devbox mounts the sourced folders and files
itself, read-only, except credentials and files that seem to set a secret; `devbox doctor` lists them.
A path built from a variable (`source $ZSH_CUSTOM/x`) still needs a `DOTFILES` entry.

## Development
```bash
make check   # shellcheck + unit tests, no Docker (~5 s)
make smoke   # build the image and run real containers, with and without the firewall
```
CI runs both on every push. The design, the trade-offs and the rollout plan are in
[docs/design.md](docs/design.md).
