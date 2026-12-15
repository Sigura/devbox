# ml2claude-devbox: Claude Code in a sandbox

`devbox` runs Claude Code for a project inside its own Docker container. Claude can only see what
you mount and can only reach allowlisted hosts, but it still works with your real tools: the
project's own conda env or venv, NVIDIA GPUs, read-only datasets and sibling repos. You drive it from Telegram, or attach
from VS Code.

- **Same paths inside and out.** The project, `~/.claude` and datasets are mounted at their
  host paths, and the container runs as your user. Conda envs, symlinks, file ownership and
  Claude's session history (`--continue` / `--resume`) work unchanged.
- **Safe by default.**
  - Datasets are mounted read-only. An `ml` project's conda is writable inside its own Docker volume
    only (read-only in jobs). Your own conda is never mounted.
  - Nothing is installed on the host: the projects' conda lives in Docker volumes.
  - All capabilities are dropped, with `no-new-privileges`.
  - Outbound traffic is limited to a domain allowlist ([`allowlist.txt`](allowlist.txt) plus
    the project's `ALLOW_DOMAINS`). With `FIREWALL=proxy`, every request goes through a devbox
    proxy that checks the hostname and logs it. See [Network](docs/network.md).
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
    `devbox run -- …` runs it in a tmux window of Claude's container. See [Jobs](docs/jobs.md).
- **Conda for ML projects, installed in the container.** Role `ml` (the default): the first start
  installs Miniforge and the project env from its own files (`environment.yaml`, `requirements.txt`,
  `pyproject.toml`) into a Docker volume of the project's, writable for Claude; `devbox doctor` says
  when the files change. Other roles get no conda. `uv` is in the image. See [Project env](docs/env.md).
- **GPU-ready.** `--gpus`, EGL/video capabilities for rendering, and a large `/dev/shm` for PyTorch.
- **Pull requests from the container, no credentials in it.** Claude pushes
  feature branches and opens, updates and watches PRs (CI status and failed logs, review comments)
  through **devbox-gh**, an MCP server on the host that uses your own `gh` login, for the
  project's repo only. See [Pull requests](docs/gh.md).
- **VS Code and Cursor.** *Dev Containers: Attach to Running Container…* attaches, with no SSH into
  the container. Your extensions come along: pick them once from your editor's list (`devbox init` or
  `devbox ide import code`), and each one is installed once per machine. See
  [Editors](docs/editors.md).
- **One image, many containers.** `ls`, `stats`, `upgrade`, `images`, `prune`, `clean`, and `--all` across
  projects.

## Requirements
- A Linux workstation with Docker (your user in the `docker` group, or rootless Docker), or
  Windows with WSL2: see [Windows and WSL2](docs/wsl.md).
- [nvidia-container-toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/) for GPUs.
- To reach the containers from a laptop's Docker client, Docker 25 or newer on the workstation
  ([Docker versions](docs/docker-versions.md)).
- No conda needed: devbox installs its own when a project needs one ([Project env](docs/env.md)).
  Your conda, if you have one, isn't used or changed.
- A Claude login in `~/.claude`. Claude Code itself doesn't need to be installed on the host: the
  image has it.
- `curl`, `git`, `python3` and `jq` on the host, and `gh` (logged in) for `GH_PR=on`. Telegram's voice
  messages and `/po` download their models (0.5–14 GB, by GPU) and a 3.4 GB engine env on first use.
  `devbox deps` lists what your settings need; `devbox deps install` gets it.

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
[Setup flags](docs/setup-flags.md).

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
opens, and the plugin types each message into Claude's terminal as a prompt instead
([how](telegram/README.md#channels-blocked-typed-prompts)); permission prompts are answered in the terminal.

**Telegram off, everywhere.** In `~/.config/devbox/default.conf` (and no `TG_DAEMON` line in a
project's `.devbox.conf`, which would win):

```bash
TG_DAEMON=off    # no Telegram container; Claude and OpenCode start without the channel
JOB_NOTIFY=off   # jobs message the bot themselves, without the container: this stops that too
```

Then `devbox tg down` stops the Telegram container, and with it `/po` and voice (`TG_POLISH`,
`TG_VOICE`), whose engine runs inside it. `devbox restart --all` starts the running sessions again
without Telegram, and Claude continues. `TG_POLISH` and `TG_VOICE` then do nothing, and `devbox deps`
no longer fetches their weights; `devbox doctor` and `devbox deps` say `Telegram: off` instead of
checking the bot. The bot's token and pairing stay in `~/.claude/channels/telegram`: to turn it back on,
remove the two lines and run `devbox restart --all`.

Something not working, or a new machine? `devbox doctor` checks what a first run needs and says how to fix
each problem. A wrong answer: `devbox restart --FLAG VALUE` changes it
([how](docs/setup-flags.md)), and `devbox init` runs the menus again and applies what changed. Both files
are plain bash, and [`devbox.conf.example`](devbox.conf.example) lists every setting.

## How to start
### As it is: Claude Code
Needs only the Claude login in `~/.claude` (or `devbox login`).
```bash
cd ~/my-project
devbox up --polish on   # first time: the menus; Enter takes the recommended answers. --polish on: Telegram's /po
devbox attach           # Claude in tmux; detach with C-b d
```

### OpenCode with a DeepSeek API key
[OpenCode](https://github.com/sst/opencode) runs in the container instead of Claude Code and talks to
DeepSeek's API itself; no Claude login is used. Your code goes to DeepSeek: not for sensitive data.
1. Put the key in the project's secrets file (mode 600), e.g. `~/.config/devbox/secrets.env`:
   ```bash
   DEEPSEEK_API_KEY=sk-...
   ```
2. In the project's `.devbox.conf`:
   ```bash
   AGENT=opencode
   ENV_FILE="$HOME/.config/devbox/secrets.env"
   ALLOW_DOMAINS="api.deepseek.com"
   LLM_MODEL=deepseek/deepseek-chat     # provider/model; `opencode models` in `devbox sh` lists them
   TG_POLISH=on                         # Telegram's /po
   TG_VOICE=on                          # Telegram voice messages reach Claude as text
   ```
3. `devbox up` (or `devbox restart` when the container exists), then `devbox attach`.

Switching without editing the file: `devbox agent claude` / `devbox agent opencode` (`--keep` saves it),
or both at once: `devbox -s oc agent opencode` runs OpenCode in a second container beside Claude.
DeepSeek's API next to models on this machine, switched inside OpenCode: one provider file with both
([docs/opencode.md](docs/opencode.md#this-machines-models-for-any-project-llm_provider)).

Telegram with OpenCode: messages, replies and the commands (`/new`, `/resume`, `/model`, `/cost`, …), the status message and approval buttons work. Details: [OpenCode](docs/opencode.md#telegram-today).

### OpenCode with llm_coder (models on this machine's GPUs)
[llm_coder](https://github.com/Sigura/llm_coder) serves open coding models (llama.cpp,
OpenAI-compatible) from this machine's GPUs. devbox only consumes its API: nothing leaves the machine.
1. Start the model servers as services of the llm_coder project, each on its model's port
   (`stack/config/models/<id>.env`):
   ```bash
   cd ~/llm_coder
   devbox serve coder --port 8086 --shared --gpus all -- stack/scripts/llm-serve.sh qwen3.8-27b
   ```
2. Declare them once per machine in `~/.config/devbox/llm/local.conf`:
   ```bash
   LLM_SERVERS=(   # ID URL [key=FILE] [ctx=TOKENS out=TOKENS]; ID is the model name the server answers to
     "qwen3.8-27b http://llm-local:8086/v1 key=~/llm_coder/llm/secrets/qwen3.8-27b.key ctx=65536 out=16384"
   )
   LLM_MODEL=qwen3.8-27b
   ```
3. Attach it to any project:
   ```bash
   cd ~/my-project
   devbox llm use --keep local    # OpenCode on these models; saved as LLM_PROVIDER=local
   devbox restart --polish on     # Telegram's /po; saved as TG_POLISH=on
   devbox attach
   ```
`devbox llm` shows the providers and whether each server answers; `devbox llm off` goes back to
Claude Code (`devbox agent claude --keep` too, when `.devbox.conf` says `AGENT=opencode`). Details: [this machine's models for any project](docs/opencode.md#this-machines-models-for-any-project-llm_provider).

In every OpenCode container devbox's plugin checks the agent's work, since a local model told to do so
stops after a while: a syntax check after each edit, the project's `scripts/check.sh` when a turn ends
(the failure goes back to the model, up to 2 fix rounds), and with `LLM_REVIEWER=ID` in the provider
file (a second server, `qwen3.8-27b` above) a review of the diff by that model, whose findings go back
to the coder. `OPENCODE_GATE=off` turns it off. Details: [checks by the harness](docs/opencode.md#checks-by-the-harness-opencode_gate-llm_reviewer).

### A web project (Node, TypeScript): role `web`
A folder with a `package.json` and none of Python's env files gets the role `web` on its own; `--role web`
says it anyway. No conda is installed: Node 22, `npm` and (through `corepack`) pnpm or yarn come with
the image, and Claude gets rules for such a project (the lockfile's package manager, servers on
`0.0.0.0` in the background, UI checks as Playwright screenshots sent to you).
```bash
cd ~/my-site
devbox up --role web    # or devbox attach --role web: up with these options, then tmux
```
`PORTS=(127.0.0.1:3000:3000)` in `.devbox.conf` brings the dev server to the host's browser.
Details: [Roles](docs/roles.md#a-web-project-role-web).

## Voice messages in Telegram
Speak to Claude instead of typing: with `TG_VOICE=on` a voice message, an audio file or a video note in
the project's topic is transcribed on this machine (Whisper, English) and reaches Claude as text. You
get the text back with 📋 Copy; with `/po` on it is polished first and you send it with a button.
```bash
devbox up --voice on    # saved as TG_VOICE=on; off by default
devbox tg restart       # downloads the weights (0.5 to 1.5 GB), starts the engine
```
What it needs and how it looks in the chat: [Voice messages](docs/voice.md).

## Commands
| Per project (run in the project, or `devbox -n <container> …` from anywhere) | |
|---|---|
| `devbox up [--continue\|--resume ID] [--no-cache] [--role ROLE] [--samples DIR[:N] …] [setup flags]` | create or start the container; Claude runs in tmux. [Setup flags](docs/setup-flags.md) answer the first-run questions, or change a saved answer. With `PACKAGE_CACHE` the image and installs come from the cache first; `--no-cache` (`restart` too) builds the image afresh and renews the cache ([package-cache.md](docs/package-cache.md#the-cache-first---no-cache)) |
| `devbox` | in a project: `devbox up`; in devbox's own clone: the first steps, nothing started |
| `devbox init [setup flags]` | the first-run questions again; the current settings are the defaults (`--advanced` asks every one). When an answer changed, the project's container is restarted with it (Claude continues) |
| `devbox approvals` | what still makes Claude ask in the container, how `APPROVALS` answers it, the last answers |
| `devbox template NAME\|DIR\|GIT_URL` | add an agent template to the project's `.claude/`, from a repo or a folder; files already there are kept ([Roles](docs/roles.md)) |
| `devbox features` | the settings overview: each feature on, off or needing a fix, what it does, and the setup flag or `.devbox.conf` line that switches it. `up` prints it when it makes the container for the first time and after the settings change |
| `devbox inspect` | what Claude loads in the container, with where each comes from: devbox's part (Claude args, `APPROVALS` and its managed hook, Claude home, rules, network, devbox-gh), the settings files, enabled plugins, hooks by event, skills, slash commands, agents, MCP servers and CLAUDE.md files |
| `devbox plugin [--global] ARGS…` | `claude plugin ARGS…` (`marketplace add`, `install`, `update`…) in a one-off container: by default for this project only (`.devbox/claude-plugins`, loaded by its container alone, never by the host's Claude); `--global` into `~/.claude/plugins`, for every container and the host. `git@github.com:` sources clone over https with the host's `gh` login. Then restarts this project's running container (Claude continues) |
| `devbox attach` / `sh` | tmux / login shell (`LOGIN_SHELL`) with conda; a stopped container is started first (`attach` takes `up`'s options for that: `devbox attach --role web`), and so is one Docker calls running whose processes are gone (`OCI runtime exec failed`, [FAQ](docs/faq.md#docker-on-the-workstation)). Run them in the project folder (devbox refuses `~`); from a laptop see [step by step](docs/laptop.md). A container that `sh`, `run` or `install` had to start runs without Claude / OpenCode until `attach` or `up` (window 0 waits; `restart` keeps it that way) |
| `devbox install [--keep] PKG...` | `apt-get install` into the running container as root (plain `docker exec -u root apt-get` fails: the container has no `DAC_OVERRIDE`); gone when the container is made again. `--keep` also adds them to `APT_PACKAGES`, which `up`/`restart`/`upgrade` build into the project's own image `FROM devbox-claude:latest` ([design 3.5](docs/design.md#35-one-image-many-containers-the-management-commands)) |
| `devbox run -- CMD…` | long job in a new tmux window, log in `.devbox/logs/` |
| `devbox job [--gpus G] -- CMD…` | full run in its own container (same env/mounts/GPU, no Claude), log in `.devbox/logs/`; `--gpus` for this job only |
| `devbox jobs [--running]` | this project's jobs: state or exit code, start, run time, GPUs, log, command; `--running` only those still running |
| `devbox jobs prune [--older-than DAYS] [--keep N] [--dry-run] [-y]` | remove finished jobs and their logs: those started more than DAYS ago, all but the newest N finished ones, or with neither every finished one; lists them and asks first (`devbox prune` removes only their containers) |
| `devbox job logs [-f] [-n N] [ID]` / `job attach [ID]` | a job's log (`-f` follows it until the job ends, `-n` the last N lines) / `attach` = `logs -f`, Ctrl+C detaches and the job goes on; ID = name or timestamp suffix, none = the newest |
| `devbox job sh [ID] [-- CMD…]` | a shell, or CMD (`-- nvidia-smi`), inside a running job |
| `devbox job stop ID` / `restart ID` / `rm ID` | stop it / run its exact command again on its GPUs as a new job (stops it first if running) / remove a finished job's log and what devbox kept of it (its container goes when it ends) |
| `devbox serve NAME [--port N]… [--shared] [--gpus G] -- CMD…` | a long-running service (a server) in its own container like a job, its ports on localhost, restarted by Docker until stopped, also after a reboot; log in `.devbox/logs/`. `--shared`: other containers of this machine reach its ports too (a model server); `--llm NAME`: it reaches that provider's servers itself (a router in front of them). More: docs/jobs.md |
| `devbox serve [ls]` / `serve logs [-f] NAME` / `serve stop NAME` / `serve restart NAME` | this project's services: state, restarts, ports, command / a service's log / stop and remove it (the log stays) / the same container again, with the project's files as they are now |
| `devbox llm [ls]` / `llm use [--keep] NAME` / `llm off` | this machine's model providers for OpenCode with each server's health and users / restart this project's container with OpenCode on one (`--keep`: saved as `LLM_PROVIDER`) / back without it. More: docs/opencode.md |
| `devbox [-s NAME] agent claude\|opencode [--keep]` | restart this container with that agent, until it is made again (`--keep`: saved as `AGENT`; `-s`: one session only, so both can run side by side). More: docs/opencode.md |
| `devbox samples DIR[:N]` | only (re)fill `inputs/samples/<DIR>`: all entries, or N random ones; `--samples-refresh` re-picks |
| `devbox mount SRC [rw]` / `umount NAME` | live-mount a folder into the running container at its own path (sudo); also at `/mnt/devbox/<name>`, and only there when that path holds something else inside or the container isn't running (the same folder there, e.g. from `RO_MOUNTS`, gets the new bind on top: `rw` over `ro` until `umount`). Remembered until `umount`: `devbox restart` (and `up` of a stopped container) makes the container with it at its own path |
| `devbox ide list` / `import FILE\|code\|cursor` / `sync` | editor extensions for the container: show / add from a shared list or your editor's / install now |
| `devbox restart [setup flags]` / `stop` / `down` | recreate with `--continue`, so changed settings apply / stop / remove (history stays in `~/.claude`) |
| `devbox reset [--machine] [--dry-run] [-y]` | back to before the first `devbox up`, to try the first run again: removes this project's containers and jobs, its conda volume, `.devbox.conf`, `.devbox/` (logs) and `inputs/samples`; `--machine` also `~/.config/devbox/default.conf`. Keeps the Claude login, Telegram, the image and caches; lists what goes and asks first on a terminal |
| `devbox doctor` | what a first run needs, one line each: Docker access, image vs this checkout, Claude login (fails on the `devbox login` token with Telegram, notes it when it overrides a `/login`), Telegram (`tg check`), firewall/proxy, conda env, mounts, GPUs (fails on `no-cgroups = true` in NVIDIA's runtime config and when the running container can't open its GPU, "Failed to initialize NVML"; notes Docker's systemd cgroup driver). Each FAIL names its fix; exit 1 if any. `info` lines: the Claude account (email) the host and the containers are logged in with, the sshd port for VS Code Remote-SSH, the `docker context create` line for VS Code on a laptop, Docker's API version (and a warning when it's too old for current clients, or when `docker-ce` comes from another Ubuntu release's repository), the `ssh -t … devbox attach` line for a terminal on another machine, what to check when Telegram channels are refused, CPUs/load/memory, free disk where Docker keeps images and volumes, each GPU's memory and load and which devbox containers have it, which host GPU is `cuda:N` in the containers (and, while running, what the container sees), the container's and jobs' CPU and memory, forwarded ports (or one taken on the host), the project's Telegram topic and job notices, every devbox container running or stopped (this project's in bold) |
| `devbox doctor --fix [-y]` | `doctor`, then the fix of each known issue it can fix itself (a restart, a `rm`, a `mkdir`, a `sed` on a settings file), asked y/N one by one (`-y`: all); the others are only reported. `devbox up` and `attach` end with `N known issues: devbox doctor --fix` when the project's files show some it can fix ([faq](docs/faq.md#finding-out-whats-wrong)) |
| `devbox deps [install] [-y]` | what the settings need outside the image, ok/FAIL each: Docker, host tools (`curl`, `git`, `python3`, `jq`; `gh` with `GH_PR=on`, and its login), NVIDIA driver and container toolkit unless `GPUS=none`, the image, the Whisper and `/po` weights `TG_VOICE`/`TG_POLISH` pick for this GPU (size left to download), their engine's env (3.4 GB), the Telegram patch. `install` gets them: the missing apt packages (shows the `sudo apt-get` line and asks first; `-y` doesn't ask), the image, the weights (SHA-256 checked), the engine's env, the patch; exit 1 while something is missing. The Claude login and the bot (`devbox login`, `devbox tg setup`) stay their own commands |
| `devbox help` / `help CMD` / `CMD --help` | every command, with its options / just the lines about CMD |
| `devbox --version` | this checkout's commit, and whether the image was built from it |

| Fleet | |
|---|---|
| `devbox ls` / `stats` | all containers and jobs, current or outdated image / CPU, memory, GPU |
| `devbox build` / `upgrade [-y]` | new image (`:latest` + `:<date>`) / after a `git pull`, everything: Telegram scripts and patch, the image, then the daemon, proxy, devbox-gh and running containers, with Claude continuing (asks first on a terminal), then old devbox image tags beyond `KEEP_IMAGES` go. `up` and `attach` say when something is behind |
| `devbox images` / `prune [--all [--cache]] [--dry-run] [-y]` | tags and who uses them / clean up this project's stopped containers and finished jobs; `--all` every project's, plus old tags and (`--cache`) caches; lists what goes and asks first on a terminal, `--dry-run` only lists |
| `devbox cache` / `cache seed` / `cache prune [--older-than DAYS] [--dry-run] [-y]` | the package cache (`PACKAGE_CACHE`): its size by tool and what was added in the last 7 days / copy in what your containers downloaded so far and save the image / remove what no install used in DAYS (90) days ([package-cache.md](docs/package-cache.md)) |
| `devbox stop\|down\|restart --all [-y]` | whole fleet (asks first on a terminal) |
| `devbox clean [--all] [--dry-run] [-y]` | stop and remove this project's containers (sessions, jobs, services); `--all` every devbox container (projects, jobs, Telegram daemon, proxy) and every `devbox-claude` image; volumes (conda, envs, caches) and `~/.claude` stay; lists them and asks first on a terminal |

| Telegram ([setup](telegram/README.md)) | |
|---|---|
| `devbox login` | long-lived Claude login for containers (`claude setup-token`). Not with Telegram: it keeps channels off and overrides `/login`; there, `/login` in `devbox attach` once per machine (`doctor` fails on the mix) |
| `devbox login --account` | signs the containers' Claude home in with the account you choose (`claude auth login` in a one-off container, as `/login`), apart from the host's; works with Telegram. The first-run menus offer it as the default |
| `devbox login --from-host` | copies the host's Claude login over the containers' one (`CLAUDE_HOME` devbox/container). The first `up` does it on its own when they have none; a `/login` in a container is kept after that |
| `devbox tg setup` | first run (also offered by `devbox init`): plugin, patch, token, topics, pairing, hooks; safe to re-run |
| `devbox tg check` | token, topics, paired chats, patch, daemon (and lasting `getUpdates 409`s: another program reads the bot); what to do when one fails ([troubleshooting](telegram/README.md#troubleshooting)) |
| `devbox tg install` | only copy this checkout's scripts, hooks and patch into `~/.claude` and re-apply the patch to the plugin (`devbox upgrade` does it too) |
| settings | `TG_BOT=NAME` (`.devbox.conf`): a bot of its own for this project, then `devbox tg setup` in it; `TG_DAEMON=off`: no daemon container; `JOB_NOTIFY=off`: no message when a job ends; `TG_POLISH=on` (`devbox up --polish on`): `/po`, off by default ([telegram/README.md](telegram/README.md)); `TG_ADMIN`, `PROJECTS_ROOT`: who may use `/projects` and `/devbox NAME` (list the projects, start, restart or stop one's session) and where they look ([telegram/README.md](telegram/README.md#projects-from-telegram-projects-devbox-name)); `PROJECTS_MCP=on`: the same for Claude ([docs/jobs.md](docs/jobs.md)) |
| `devbox tg up\|down\|restart\|status\|logs` | the daemon container (`devbox up` starts it when needed); `up` and `restart` take `--polish on\|off` and `--voice on\|off`, saved as `TG_POLISH` and `TG_VOICE` (voice messages as text) |

| Network ([details](docs/network.md)) | |
|---|---|
| `devbox net allow HOST…` | add hosts to this project's `ALLOW_DOMAINS`; with the proxy, in effect at once; with the IP allowlist, a running container is restarted with them (Claude continues) |
| `devbox net denied` | hosts the proxy refused for this project, with counts |
| `devbox net log [-f]` | every proxied request: time, ALLOW/DENY, container, host |
| `devbox net up\|down\|status` | the proxy container (`devbox up` starts it when needed) |

The container name is the project folder name (plus `-<session>` with `-s`). Every setting is in
[`devbox.conf.example`](devbox.conf.example).

## Security in one paragraph
The container sees only its mounts. It has no `~/.ssh`, no `~/.aws`, no docker socket, and no
push credentials (with `GH_PR=on`, pushes and PRs run on the host, [devbox-gh](docs/gh.md)); your `DOTFILES` come in read-only, and credential folders are refused. Network egress is allowlisted, and there are no capabilities after start-up. What
remains is shown in the [design doc](docs/design.md#4-security-model-and-what-you-may-have-missed):
project files that you later run on the host, shared `~/.claude`, and VS Code Dev Containers
forwarding your git credentials by default (turn that off, see
[VS Code](docs/design.md#36-vs-code)). **Patient data:** anything Claude reads goes to the API, so
sample from anonymised datasets.

**Signed commits.** Your git config comes in read-only, so the container uses it as is. Signing
keys don't: with `commit.gpgsign=true`, commits made in the container fail, and `devbox up` tells
you. Commit on the host, or set `GIT_SIGNING=off` in `.devbox.conf` (unsigned commits in containers
only; your config files stay unchanged) and `devbox restart`.

## Who decides what Claude does
1. The **project's CLAUDE.md**, for its conventions and guardrails.
2. **Your `~/.claude/CLAUDE.md`**, for personal preferences.
3. **[`devbox-rules.md`](devbox-rules.md)**, the container defaults. These apply only where the two
   above say nothing. Use `CLAUDE_RULES=none` or `CLAUDE_RULES=/path/to/rules.md` in
   `.devbox.conf` to replace them.

## Documentation
- [From a laptop, step by step](docs/laptop.md): containers on a GPU workstation, VS Code on your laptop, and what went wrong on the first real setup
- [Setup flags and changing answers later](docs/setup-flags.md): a flag for every first-run question
- [Approvals](docs/approvals.md): nothing waits for you (`APPROVALS`)
- [Your shell and dotfiles](docs/shell.md) (`LOGIN_SHELL`, `DOTFILES`)
- [Editors](docs/editors.md): VS Code and Cursor, from this machine or another
- [Network allowlist](docs/network.md) (`FIREWALL`)
- [Pull requests from the container](docs/gh.md) (`GH_PR`): devbox-gh
- [Voice messages in Telegram](docs/voice.md) (`TG_VOICE`): speak to Claude, it gets text
- [OpenCode instead of Claude Code](docs/opencode.md) (`AGENT=opencode`): the open-source agent in your container, with Telegram, this machine's model servers (`LLM_PROVIDER`) and checks by the harness (`OPENCODE_GATE`, `LLM_REVIEWER`); [other agents](docs/agents.md); [notes on building our own](docs/own-agent.md)
- [Another model behind Claude Code](docs/llm.md) (`LLM_URL`): an open model on your GPUs or another provider, with step-by-step instructions; keeping context small
- [Claude's home in containers](docs/claude-home.md) (`CLAUDE_HOME`)
- [Project env](docs/env.md): conda or uv, built in a container
- [Package cache and working offline](docs/package-cache.md) (`PACKAGE_CACHE`, `OFFLINE`): one folder for the image, conda, pip, uv and pnpm downloads of every project; builds and installs without a network
- [Jobs, samples and patient data](docs/jobs.md)
- [Roles](docs/roles.md): agent templates for new projects; `ml` (conda), `web` (Node) and `android` (Kotlin/Gradle)
- [Docker versions](docs/docker-versions.md): workstation and laptop
- [Windows and WSL2](docs/wsl.md)
- [FAQ](docs/faq.md): symptoms from real setups, why they happen and the fix
- [Design](docs/design.md): how devbox is built and why
- [Telegram](telegram/README.md): setup, the patch, troubleshooting

## Development
```bash
make check   # shellcheck + unit tests, no Docker (~5 s)
make smoke   # build the image and run real containers, with and without the firewall
```
CI runs both on every push. The design, the trade-offs and the rollout plan are in
[docs/design.md](docs/design.md).
