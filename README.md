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
  - `--samples DIR:100` symlinks a reproducible random sample of a dataset, kept out of git.
  - `devbox job -- …` starts the full run in its own container (same env, mounts and GPU, no
    Claude), with logs. `devbox run -- …` runs it in a tmux window of Claude's container.
- **Project env built in a container.** `ENV_SETUP` builds the project's conda env from its own
  files (`environment.yaml`, `requirements.txt`) inside a sandboxed container, and rebuilds it when
  they change. See [Project env](#project-env-conda).
- **GPU-ready.** `--gpus`, EGL/video capabilities for rendering, and a large `/dev/shm` for PyTorch.
- **VS Code and Cursor.** `devbox code` attaches through Dev Containers, with no SSH into the
  container. Your extensions come along: pick them once from your editor's list (`devbox init` or
  `devbox ide import code`), and each one is installed once per machine. See
  [Editors](#editors-vs-code-and-cursor).
- **One image, many containers.** `ls`, `stats`, `upgrade`, `images`, `prune`, and `--all` across
  projects.

## Requirements
- A Linux workstation with Docker (your user in the `docker` group, or rootless Docker).
- [nvidia-container-toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/) for GPUs.
- conda (optional; the host env is mounted, not rebuilt).
- A Claude login in `~/.claude`. Claude Code itself doesn't need to be installed on the host: the
  image has it.

## Quick start
```bash
git clone git@github.com:smile2impress/ml2claude-devbox.git ~/ml2claude-devbox
ln -s ~/ml2claude-devbox/devbox ~/.local/bin/devbox
```
```bash
cd ~/ml2perfect-smile
devbox up            # first time: menus, no flags to remember
devbox attach        # tmux with Claude; detach with C-b d
```
The first `devbox up` asks, with numbered menus where Enter takes the recommended choice:
- **Machine, once** (`~/.config/devbox/default.conf`): which GPUs, whether to limit the network
  to the allowlist, when Claude should ask before acting, building the image, and Telegram.
  Telegram setup installs the plugin, asks for the bot token, checks topics, and pairs your
  account: you message the bot and confirm in the terminal.
- **Project, once per repo** (`.devbox.conf`, kept out of git): conda env (an existing one, or a
  new one built from the project's files), sibling repos and data folders to mount read-only,
  writable output folders, random samples, a port to forward, a secrets file, and extra domains
  for the network allowlist (it suggests S3 buckets, the Gemini API and Hugging Face when the
  project's code uses them).

`devbox init` runs the menus again. Both files are plain bash, and
[`devbox.conf.example`](devbox.conf.example) lists every setting.

## Commands
| Per project (run in the project, or `devbox -n <container> …` from anywhere) | |
|---|---|
| `devbox up [--continue\|--resume ID] [--samples DIR[:N] …]` | create or start the container; Claude runs in tmux |
| `devbox attach` / `sh` / `code` | tmux / login shell with conda / VS Code attached |
| `devbox run -- CMD…` | long job in a new tmux window, log in `.devbox/logs/` |
| `devbox job -- CMD…` | full run in its own container (same env/mounts/GPU, no Claude), log in `.devbox/logs/`; `devbox ls` shows it |
| `devbox setup [--force]` | build the project env with `ENV_SETUP` (`up` and `job` do it when the deps change) |
| `devbox samples DIR[:N]` | only (re)fill `inputs/samples/<DIR>`; `--samples-refresh` re-picks |
| `devbox mount SRC [rw]` / `umount NAME` | live-mount a folder at `/mnt/devbox/<name>` (sudo) |
| `devbox ide list` / `import FILE\|code\|cursor` / `sync` | editor extensions for the container: show / add from a shared list or your editor's / install now |
| `devbox restart` / `stop` / `down` | recreate with `--continue` / stop / remove (history stays in `~/.claude`) |

| Fleet | |
|---|---|
| `devbox ls` / `stats` | all containers and jobs, current or outdated image / CPU, memory, GPU |
| `devbox build` / `upgrade` | new image (`:latest` + `:<date>`) / build, then restart the running containers |
| `devbox images` / `prune [--cache]` | tags and who uses them / clean up stopped containers, old tags, caches |
| `devbox stop\|down\|restart --all` | whole fleet |

| Telegram ([setup](telegram/README.md)) | |
|---|---|
| `devbox login` | long-lived Claude login for containers (`claude setup-token`) |
| `devbox tg setup` | first run (also offered by `devbox init`): plugin, patch, token, topics, pairing, hooks |
| `devbox tg check` | token, topics on, paired chats, patch, daemon |
| `devbox tg up\|down\|restart\|status\|logs` | the daemon container (`devbox up` starts it when needed) |

| Network ([details](#network-allowlist)) | |
|---|---|
| `devbox net allow HOST…` | add hosts to this project's `ALLOW_DOMAINS`; with the proxy, in effect at once |
| `devbox net denied` | hosts the proxy refused for this project, with counts |
| `devbox net log [-f]` | every proxied request: time, ALLOW/DENY, container, host |
| `devbox net up\|down\|status` | the proxy container (`devbox up` starts it when needed) |

The container name is the project folder name (plus `-<session>` with `-s`). Every setting is in
[`devbox.conf.example`](devbox.conf.example).

## Security in one paragraph
The container sees only its mounts. It has no `~/.ssh`, no `~/.aws`, no docker socket, and no
push credentials. Network egress is allowlisted, and there are no capabilities after start-up. What
remains is shown in the [design doc](docs/design.md#4-security-model-and-what-you-may-have-missed):
project files that you later run on the host, shared `~/.claude`, and VS Code Dev Containers
forwarding your git credentials by default (turn that off, see
[VS Code](docs/design.md#36-vs-code)). **Patient data:** anything Claude reads goes to the API, so
sample from anonymised datasets.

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
there and noted in `~/.cache/devbox-ide-sync.log`. A changed list applies on `devbox restart`;
`devbox ide sync` installs at once.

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

## Project env (conda)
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
  changed since the last build. So when Claude edits `requirements.txt`, `devbox restart` brings the
  env in line. The log goes to `.devbox/logs/setup-*.log`. The package cache lives on the
  `devbox-cache-<user>` volume, so rebuilds don't download everything again. The env is rebuilt
  from scratch, never patched: what Claude installed by hand (with `CONDA_MODE=rw`) is gone after
  a rebuild. Put lasting changes in the project's files.

## Samples and patient data
Claude builds and tests the scripts on samples; you run them on the full data with
`devbox job -- …` (or `devbox run -- …`). Anything Claude reads goes to the API, so samples from patient data must be
anonymised:
- **`SAMPLES_ANONYMIZE`**: a command run on the host for each picked sample, with IN and OUT as
  `$1 $2`, e.g. `python scripts/anonymize.py "$1" "$2"`. Claude sees only the output, and the
  dataset isn't mounted into the container at all.
- Or keep an **anonymised folder inside the project** and sample from it; nothing extra gets
  mounted.

## Who decides what Claude does
1. The **project's CLAUDE.md**, for its conventions and guardrails.
2. **Your `~/.claude/CLAUDE.md`**, for personal preferences.
3. **[`devbox-rules.md`](devbox-rules.md)**, the container defaults. These apply only where the two
   above say nothing. Use `CLAUDE_RULES=none` or `CLAUDE_RULES=/path/to/rules.md` in
   `.devbox.conf` to replace them.

## Development
```bash
make check   # shellcheck + unit tests, no Docker (~5 s)
make smoke   # build the image and run real containers, with and without the firewall
```
CI runs both on every push. The design, the trade-offs and the rollout plan are in
[docs/design.md](docs/design.md).
