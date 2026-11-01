# ml2claude-devbox: design and decisions

Goal: Claude Code (driven from Telegram) works on a project inside a Docker container. It sees
only what we mount, network egress is allowlisted, GPUs and datasets work the same as on the host,
and the project's env is built and kept inside Docker (nothing is installed on the host).

## 1. Core design decision: same paths inside and outside

Everything is mounted at the **same absolute path** as on the host, and the container runs as the
**same uid/gid with the same $HOME**. That one rule answers most of the open questions:

| Problem | Why same-path solves it |
|---|---|
| Conda envs | Conda envs are not relocatable (prefixes are hard-coded in shebangs, `.pth`, activate scripts). devbox's conda and envs live in Docker volumes mounted at one fixed path each (`~/.devbox/conda`, `~/.devbox/envs/<project>`) in every container of a project, so an env built in one works in all of them. |
| Claude session history | `~/.claude/projects/<escaped-cwd>/` is keyed by the project path, so `--continue`/`--resume` find the same sessions as on the host. |
| Symlinks into datasets and sibling repos | Absolute symlinks resolve because the targets are at the same paths. `../ml2cv` relative loads work if the sibling is mounted. |
| File ownership | Outputs are owned by you, not root. No `chown` afterwards. |

## 2. Components
`devbox` itself is the help text (its header), the settings and the dispatch; the commands' code is in
`lib/*.sh` by topic (`box`: the project's container and `up`; `fleet`; `samples`; `setup`: setup
flags and roles; `tg`; `proxy`; `env`; `jobs`; `gh`; `doctor`). It sources them after the settings
are read, so their constants (`TG_STATE`, `CONDA_VOL`, …) see the configuration. `wizard.sh` and
`ide.sh` are sourced the same way.

```
host                                         container  <project folder>[-<session>]
────                                         ─────────────────────────────────────────
devbox CLI ── docker run ──────────────────► entrypoint.sh (root: create user, [iptables] → drop to user)
.devbox.conf (per project, gitignored)        └ session.sh: conda activate, tmux "claude", devbox-ide-sync
~/.claude-devbox/shared  rw (CLAUDE_HOME) ─►     ├ window 0: tg-claude.sh → claude --channels telegram
<project>            rw ───────────────────►     ├ window job-*: devbox run -- … (long jobs, logged)
volume devbox-conda-<you>  ro ─────────────►     └ devbox sh / VS Code / Cursor: extra shells
                     (at ~/.devbox/conda)
volume devbox-env-<project>-<hash>  ro ────► (at ~/.devbox/envs/<project>; rw with CONDA_MODE=rw)
datasets, siblings   ro ───────────────────►
scratch/output dirs  rw ───────────────────►
~/.devbox/mounts/<name> ── rslave ─────────► /mnt/devbox   (live mounts added while running)
nvidia-container-toolkit ── --gpus ────────► /dev/nvidia*, libcuda from host driver

Same image, other containers:
  <name>-conda         one-off: installs devbox's conda into its volume (first build that needs it)
  <name>-setup         one-off: builds the env (ENV_SETUP), env volume rw, no Claude, no GPU
  <name>-job-<time>    devbox job: same env/mounts/GPU (or --gpus), no Claude, label devbox.job=1
                       └ host: setsid devbox _job-notify <job> (docker wait → Bot API, Telegram set up only)
  devbox-tg[-<bot>]    the Telegram poller (one per bot)
  devbox-proxy         FIREWALL=proxy: the only way out for the others (devbox-net, port 3128)
```

Files (in this folder):
- `Dockerfile`: **one image for all projects and users** (`devbox-claude:latest`). Ubuntu matching the host, node + Claude Code pinned, Bun (Telegram plugin), uv (pinned `UV_VERSION`, from its GitHub release with the release's sha256), tmux, git-lfs, ffmpeg, EGL. `entrypoint.sh` creates your user (uid/gid/home) at container start.
- `devbox`: host CLI. Per project: `up / attach / sh / code / run / job / jobs / setup / restart / stop / down / mount / samples / ide`. Fleet: `ls / stats / images / build / upgrade / prune / clean`, `stop|down|restart --all`, `tg …`, `net …`. `devbox help` lists them.
- `wizard.sh` (first-run menus), `ide.sh` (editor extensions), sourced by `devbox`.
- `entrypoint.sh`, `session.sh`, `profile.sh`, `firewall.sh`, `tg-claude.sh` (yours, unchanged), `ide-sync.sh` (`devbox-ide-sync` in the image).
- `allowlist.txt`: hosts every container may reach, for both firewall modes. `proxy/devbox-proxy.mjs`: the egress proxy.
- `devbox.conf.example`: per-project config.

Install: see the [README](../README.md#quick-start).

## 3. Answers to the open questions

### 3.1 Conda inside the container, and package installs
- **devbox's own conda, never the host's.** devbox once mounted the host's conda read-only, so a host env could be reused as is. That tied containers to whatever conda the machine had (or didn't have), ran the host's conda binaries in the sandbox, and made "which conda?" depend on PATH, `$CONDA_EXE` and guessed folders. Now devbox installs Miniforge once per machine into the Docker volume `devbox-conda-<you>` and uses only that, in every container of every project. The host's conda is never mounted, run or written to.
- **Nothing installed on the host.** conda and every env devbox builds live in Docker volumes, mounted at fixed paths (`~/.devbox/conda`, `~/.devbox/envs/<project>`) so envs (not relocatable) work in all of a project's containers. On the host there are only small stamps in `~/.devbox/state/`. The price: such an env doesn't run on the host. That is the point: a project's install scripts and packages stay in the sandbox. Volumes outlive containers (`down`, `restart`, `upgrade`); removing one only means devbox builds it again.
- **One conda per machine, not per project.** A Miniforge base is ~700 MB. One per project would cost that again for every project and isolate nothing: the base is read-only to every container but its installer, and each project's packages are in its own env volume.
- **The install:** the first env build whose `ENV_SETUP` uses conda (or a conda env folder given as `CONDA_ENV`) runs a one-off `<name>-conda` container (`box_args conda`: same image, user and allowlist, no project env, no GPU) with only the conda volume writable. The release is looked up on the host (`$GITHUB_TOKEN`, if set, raises the API's limit and never enters a container); the container downloads the installer and checks it against the sha256 digest GitHub publishes. uv projects never trigger it.
- **Read-only, and pip.** conda and the env are read-only in Claude's container and in jobs, so Claude can't break them. `pip install` there falls back to the container's own `~/.local`, gone after a restart. `CONDA_MODE=rw` makes the env's volume writable for Claude (still inside Docker; a rebuild drops hand installs). Promote changes to `requirements.txt` by PR, as the repo convention says.
- **Roles:** role `ml` gives every project an env without asking; other roles choose in the menu (a new env, or none). Whatever the role, a conda env is built with devbox's conda.
- **Moving old settings** (`conda_migrate`, on up/restart/setup/job/init): a `CONDA_ROOT` line is removed; `CONDA_ENV=<name>` or a path inside the host's conda becomes `~/.devbox/envs/<project>/env` with `ENV_SETUP` guessed from the project's files (`w_setup_guess`), as the first-run menu would; a container whose env says another conda or env (`DEVBOX_CONDA_ROOT`/`DEVBOX_CONDA_VOL`/`DEVBOX_CONDA_ENV`) is remade with `--continue`. Envs and a conda an earlier devbox put on the host are left there, with the `rm -rf` to free them; devbox never deletes on the host.
- **The env: `ENV_SETUP`.** `CONDA_ENV` is a path (`~/.devbox/envs/<project>/env`) and `ENV_SETUP` the command that builds it, e.g. for ml2perfect-smile `conda env create -p "$DEVBOX_ENV" -f environment.yaml && "$DEVBOX_ENV/bin/pip" install -r requirements-dev.txt`.
  - **Where it runs:** a one-off `<name>-setup` container (`box_args setup`): same image, project, read-only mounts, firewall and secrets as Claude's container; no Claude, no GPU. Only the env's volume is writable besides the project; devbox's conda is read-only, packages are cached in `~/.cache/conda/pkgs` on the cache volume. So `setup.py`, build hooks and post-link scripts of the deps never run on the host.
  - **When:** `devbox up` (when creating the container), `devbox job` and `devbox setup` compare a hash of `ENV_SETUP` plus the files in `ENV_SETUP_FILES` with the env volume's stamp in `~/.devbox/state/`. Missing or different means a rebuild. This is the "align on the fly" loop: Claude edits `requirements.txt` → you `devbox restart` → the env matches the repo again. A running `devbox up` on an existing container only warns.
  - **Rebuild, never patch:** the env is deleted and built again, since conda envs can't be moved and patching drifts. Hand installs (`CONDA_MODE=rw`) are lost on purpose. A rebuild is refused while another container of the project (another session, a job) is running on the env. The env is emptied inside its own volume (the build container starts with `rm -rf "${DEVBOX_ENV:?}"`), never on the host; a failed build leaves no stamp, so nothing starts and the next `up` builds again.
  - **Without conda** (venv-based repos such as ml2modules, whose `make setup` is `uv venv -p 3.10 .venv && uv pip install -e '.[dev]'`): the image has `uv`, so `make setup` works by hand in `devbox sh` (the `.venv` is in the project and survives restarts), or as `ENV_SETUP` with `CONDA_ENV` as the venv's path: `uv venv -p 3.10 "$DEVBOX_ENV" && uv pip install -p "$DEVBOX_ENV/bin/python" -e ".[dev]"` (`devbox init` proposes it from the Makefile, or `uv sync` from `uv.lock`). `profile.sh` activates a venv (it has `pyvenv.cfg`) with its `bin/activate` instead of `conda activate`.
  - **uv's Pythons:** a Python the image lacks is downloaded from `releases.astral.sh` (uv's mirror, on the allowlist), falling back to `github.com` → `release-assets.githubusercontent.com` (also on it). Checked with uv 0.12.24: with the mirror blocked it falls back and still succeeds, after a failed request. `profile.sh` sets `UV_PYTHON_INSTALL_DIR=~/.cache/uv/python`, on the cache volume, so a venv made in a container keeps its interpreter across restarts (uv's default, `~/.local/share/uv/python`, is container-local and would vanish). `UV_LINK_MODE=copy`, because hard links can't cross from the volume to the project. Such a venv works in every devbox container, but not on the host; there, `make setup` again. Mounting a shared host dir for these Pythons would make the venv work on both sides, but it would be writable host code shared by every project's container, so we don't.
- `BASE` defaults to the host's `/etc/os-release`, so a `CONDA_ENV` folder of yours (a path, mounted as is) finds the glibc it was built for.
- The GPU needs only the **driver** from the host. PyTorch wheels/conda packages bring their own CUDA runtime, so the image doesn't need `nvidia/cuda`.

### 3.2 Large datasets: develop on samples, run at full size
0. **Samples on start**: `devbox up --samples /mnt/ml2datasets/<set>:100 --samples-glob '*.txp'` (or `SAMPLES=(…)` in `.devbox.conf`, or `devbox samples DIR[:N]` without a container).
   - Links the top-level entries of DIR into `inputs/samples/<DIR name>/`: all of them, or N random ones when N is given (`DIR:N` or `--samples-n N`).
   - These are **symlinks** by default, and DIR is added to the read-only mounts, so samples cost no disk and Claude can't modify the originals. `--samples-copy` makes real copies, for when the script must write next to its inputs.
   - Writes `SAMPLES.txt` with the source, seed and picked names, so Claude knows where the full dataset is and the same pick can be reproduced with `--samples-seed`.
   - The pick is **kept** across `up`/`restart`, so results stay comparable while iterating. `--samples-refresh` re-picks.
   - **Patient data:** `SAMPLES_ANONYMIZE` runs your anonymiser on the host for each pick (IN OUT as `$1 $2`), so Claude only sees anonymised copies and the dataset isn't mounted. Alternatively, sample from an anonymised folder inside the project.
   - `/inputs/samples/` goes into `.git/info/exclude` automatically, so samples can't be committed or pushed to LFS by accident.
   - **Patient data:** anything in the samples goes through Claude to the API. If DIR holds real patient data, use an anonymised set. Also note that ml2perfect-smile's CLAUDE.md forbids touching `/mnt/ml2datasets`, and the symlinks resolve there. So either sample from an anonymised dataset, or update that rule deliberately.
1. Claude writes and polishes the script against these samples (and the anonymised fixtures in `inputs/`).
2. The full run goes to `RW_MOUNTS` (e.g. `/data/scratch/<project>`), never to the ro source.
3. **The human starts the full run**: `devbox job -- python scripts/build_ds.py --out /data/scratch/...`. This runs in its own container `<name>-job-<time>` (label `devbox.job=1`, listed by `devbox ls` with its exit code, removed by `devbox prune` when finished) with the same image, env, mounts, GPU, firewall and secrets as Claude's container, but no Claude, no `~/.claude`, no ports and the env read-only. It logs to `.devbox/logs/<name>-job-*.log`. Restarting or upgrading Claude's container doesn't touch it. `--gpus G` overrides `GPUS` for that job only (labelled `devbox.job.gpus`, with the command in `devbox.job.cmd`). `devbox jobs` lists the project's jobs (containers with its `devbox.project` label, plus logs whose container `prune` removed). `devbox job logs [-f] ID` and `devbox job stop ID` take the name or a suffix of its timestamp. `devbox run -- …` is the lighter option: a tmux window in Claude's container, log in `.devbox/logs/job-*.log`. Claude can `tail` the log and report to Telegram, but the decision to spend hours of GPU is yours. This matches the CLAUDE.md rule "don't run training / build.sh, print the command".
4. For long runs, use `nice`, `CUDA_VISIBLE_DEVICES` and `MEMORY`/`CPUS` so a job can't starve the Claude session; with `devbox job` those limits apply to the job container on its own.
5. Uploads to S3 stay with the human. The container has no AWS credentials by default. If it needs reads, mount a **read-only IAM profile** (`-v ~/.aws-ro:$HOME/.aws:ro`), never your main credentials.

"Permissions" therefore comes in two layers:
- **Filesystem**: the mount list (ro/rw). This is the hard boundary.
- **Claude**: `.claude/settings.json` allow/deny rules (e.g. deny `Bash(aws s3 cp*)`, `Bash(rm -rf*)`). This is the soft boundary inside it.

### 3.3 Changing mounts/links while the container runs
Docker can't add mounts to a running container. Two options:
- **Planned mounts**: edit `.devbox.conf`, then `devbox restart`. The container is recreated and claude starts with `--continue`, so the conversation is kept (it lives in `~/.claude`) and you lose ~5 s. This is the normal path.
- **Ad-hoc mounts**: `devbox mount /mnt/other/dataset`. On the host it `sudo mount --bind`s into `~/.devbox/mounts/<container>/`, which is mounted with `rslave` propagation, so it appears live at `/mnt/devbox/dataset` (ro by default). The catch: it's not at the original path, so absolute symlinks into it won't resolve. Use `devbox umount dataset` to remove it.
- **Symlinks**: point them only at paths that are mounted at the same path. A symlink to an unmounted path is dangling inside, and that's the intended isolation.

### 3.4 Managing sessions and containers
- One container per project, **named after the project folder** (`ml2perfect-smile`, or `ml2perfect-smile-exp` with `-s exp`) and labelled with its full path. `devbox ls` lists them. If the name is taken by another container or another clone with the same folder name, devbox refuses to touch it; set `CONTAINER_NAME=` in `.devbox.conf` or use `-s`.
- tmux is the session layer: `devbox attach` / `C-b d`. Claude survives your SSH disconnect.
- Your `tg-claude.sh` restart loop runs unchanged inside window 0. `/restart` from Telegram works. When claude exits for good, the window drops to a shell and the container stays up.
- `devbox down` removes the container. History stays in `~/.claude`, so `devbox up --continue` (or `--resume <id>`) picks it up.
- **Telegram: one poller per token.** Two processes calling `getUpdates` with the same token get `409 Conflict`. The topic-mode patch in [telegram/](../telegram/README.md) solves this with a single daemon (its own container, `devbox-tg`) and one DM topic per project. Project containers and host sessions connect to it through a socket in `~/.claude/channels/telegram`. Sharing that state dir across pid namespaces needed small fixes, listed in that README. `TG_BOT=<name>` still gives a project a separate bot.
- What devbox can fix, it fixes instead of telling you: `up` (and everything that needs the image) builds the image when it is missing or older than this checkout's files (`IMAGE` of your own is left alone), and a stopped container whose image, env or `FIREWALL` is behind is made again (`--continue`) rather than just started. A running one is not interrupted: `up` and `doctor` only say so. `attach`, `sh`, `code`, `run` start a stopped container first.
- Upgrades: `devbox upgrade` (optionally `CLAUDE_VERSION=x.y.z devbox upgrade`) builds a new image and restarts the running containers on it with `--continue`. Auto-update is disabled in the container, so the version is reproducible.

### 3.5 One image, many containers: the management commands
**Why one image is enough:** project differences live in the *mounted* conda env and `.devbox.conf`, not in the image. The user is created at start, not baked in. So one `devbox-claude:latest` serves every project and every person on the workstation, and it could later be pushed to ECR for the whole team. If a project ever needs extra *system* packages, add a thin `FROM devbox-claude:latest` image for it. Don't fork the base.

| Command | What it does |
|---|---|
| `devbox ls` | All devbox containers: state, and whether each runs the **current** image or an **OUTDATED** one, plus the project path. |
| `devbox stats` | CPU, memory and PIDs per container, plus which container holds which GPU memory (via `nvidia-smi` + cgroups). |
| `devbox -n <container> <cmd>` | Any per-project command from anywhere, e.g. `devbox -n ml2modules attach`. It looks up the project path and session from the container's labels. |
| `devbox stop --all` / `down --all` / `restart --all` | Whole fleet. `restart` only touches running ones and resumes with `--continue`. |
| `devbox build [--no-cache]` | New image, tagged `:latest` and `:YYYYMMDD-HHMM`, so you can roll back with `IMAGE=devbox-claude:<tag>` in `.devbox.conf`. |
| `devbox upgrade` | `build` + `restart` of everything running. |
| `devbox doctor` | What a first run needs, with the fix for each failure. The image carries a `devbox.inputs` label (hash of the Dockerfile and what it COPYs), so doctor knows whether it matches this checkout without comparing clocks; older images without the label are compared with the last commit to those files. |
| `devbox images` | Tags, size, age, and which containers use each. |
| `devbox prune [--cache]` | Removes stopped devbox containers and dated tags beyond the newest `KEEP_IMAGES=2` (tags still in use are kept), plus stale live-mount dirs. `--cache` also drops the pip/torch/VS Code cache volumes. |
| `devbox clean` | Stops and removes every devbox container (labels `devbox`, `devbox.job`, `devbox.setup`, `devbox.tg`, `devbox.proxy`) and every `devbox-claude` tag, plus the proxy network. Volumes and `~/.claude` stay, so a `devbox build` + `up` starts over with the same envs and history. |

`stop` vs `down`: `stop` keeps the container, so `up` restarts it in a second with the same mounts. `down` removes it. Nothing is lost either way, because history lives in `~/.claude` and code in the project.

### 3.6 VS Code
**No SSH into the container is needed.** Use the Dev Containers extension's *Attach to Running Container*. It talks to the Docker socket on the host:
- **On the workstation:** run `devbox code` (opens the project folder inside the container), or *Dev Containers: Attach to Running Container…* → `ml2perfect-smile`.
- **From a laptop, with a Docker context (recommended):** `docker context create ws --docker "host=ssh://you@workstation"`, then `docker context use ws`. The laptop's Docker CLI (no daemon needed) reaches the workstation's Docker socket over your normal SSH login, so local VS Code's *Attach to Running Container* lists the workstation's containers and attaches in one step. `docker context use default` goes back to the laptop's Docker. It gives the laptop no more than your SSH login already has: you are in the workstation's docker group.
- **From a laptop, through Remote-SSH:** Remote-SSH to the workstation first (your normal SSH key, to the host). Then attach from there.

Either way the container itself never listens on a port.

What devbox does to make this work:
- **Runs as you:** the label `devcontainer.metadata = [{"remoteUser": "<you>"}]` makes VS Code attach as your user, not root.
- **Keeps the VS Code and Cursor servers:** `devbox-vscode-<user>` on `~/.vscode-server` and `devbox-cursor-<user>` on `~/.cursor-server` keep the servers and extensions across restarts and share them between containers, so an extension is installed once per machine.
- **Brings your extensions:** `IDE_EXTENSIONS` (picked in `devbox init` from `code`/`cursor --list-extensions`, filtered to the project's languages, or `devbox ide import FILE` from a shared list) plus the project's `.vscode/extensions.json` go into the `devcontainer.metadata` label (`customizations.vscode.extensions`) for VS Code's attach. `devbox-ide-sync` (`ide-sync.sh`, started by `session.sh` and run as `postAttachCommand`) installs what is still missing with each server's own CLI (`code-server`/`cursor-server --install-extension`). It waits 90 s after a server appears so it doesn't race the IDE, and runs once per server version. This covers Cursor, whose handling of the label is unverified. Extensions an IDE's marketplace lacks (Microsoft-only ones on Open VSX) are logged and skipped.
- **Python:** the label sets `python.defaultInterpreterPath` to the container's conda env.
- **Conda in terminals:** VS Code terminals get the conda env (`/etc/bash.bashrc` sources the devbox profile).
- **Same paths:** the folder is opened at the same path, so `launch.json`, debug paths and the interpreter path (`~/.devbox/envs/<project>/env/bin/python`, the env's volume) are the same in every container.
- **Firewall:** the VS Code download and marketplace domains are in the allowlist.

⚠ **Dev Containers forwards your credentials into attached containers by default.** It copies `~/.gitconfig`, installs a git credential helper that asks *your* VS Code for tokens, and forwards the SSH agent. That quietly undoes the "no push credentials in the box" rule from section 4. Turn it off in your *user* settings:
```jsonc
"dev.containers.copyGitConfig": false,
"dev.containers.gitCredentialHelperConfigLocation": "none",
"remote.SSH.enableAgentForwarding": false   // agent reaches the container through the SSH hop
```
With a Docker context, what it copies is the *laptop's* `~/.gitconfig` and credentials.
Keep VS Code *workspace trust* on for the host window. A Claude-edited `.vscode/tasks.json` or `settings.json` opened **locally** (not attached) runs on the host.

**Why not sshd in the container?** It's possible: sshd on `127.0.0.1:<port>`, your `~/.ssh/authorized_keys` mounted ro (it holds *public* keys, so it's safe to share), and VS Code Remote-SSH with `ProxyJump` via the workstation. But it adds a daemon, a port per container, and host keys to persist, while attach (through a Docker context or Remote-SSH) gives the same result. Keep it as a fallback, for example for JetBrains Gateway or users without docker-group access.

### 3.7 NVIDIA GPU
- Host: install `nvidia-container-toolkit`, run `nvidia-ctk runtime configure --runtime=docker`, then restart docker.
- `GPUS=all` or `GPUS='"device=1"'` to keep a GPU for yourself. `NVIDIA_DRIVER_CAPABILITIES=all` is needed because ml2perfect-smile renders (EGL → `graphics`) and writes mp4 (`video`); `compute` alone gives a black render.
- `--shm-size` (default 16g): PyTorch DataLoader workers crash with "bus error" at Docker's default 64 MB.

## 4. Security model, and what you may have missed

What the container **cannot** do: read your home (except the mounts), `~/.ssh`, `~/.aws`, other repos, or the docker socket. It can't write datasets, and it can't reach arbitrary hosts (`FIREWALL=1`). It runs with all capabilities dropped and `no-new-privileges`. Only the root start-up keeps a few (`SETUID`/`SETGID`/`CHOWN` to become you, `KILL` so tini can pass `docker stop`'s SIGTERM to your processes); your processes have none.

Escape vectors that remain, and the mitigation for each:

1. **Code that later runs on the host.** The project is rw, so anything Claude writes there can execute when *you* run it on the host:
   - `.git/hooks/*`, and `.git/config` (`core.hooksPath`, `core.fsmonitor` run commands): these are mounted **ro** (`PROTECT_HOST=1`).
   - `~/.claude/settings.json` hooks, `~/.claude/hooks/`, `~/.claude/scripts/` and `~/.claude/plugins/` (`PROTECT_PLUGINS`): run by your host claude unsandboxed, so they're mounted **ro**. Side effect: `/plugin install`, plugin updates, `tg-patch.sh` and settings changes must be made on the host.
   - Makefile, `scripts/*.sh`, `.envrc`, notebooks: visible in `git diff`. Review the diff before running anything on the host. Prefer to run project code *in the devbox* (`devbox sh`).
2. **Claude home.** By default (`CLAUDE_HOME=devbox`) containers keep history, sessions and login in `~/.claude-devbox/shared`, apart from the host, so a folder's host and container sessions don't mix. Settings, hooks, your CLAUDE.md, plugins and scripts are shared read-only, and the Telegram state is shared writable. `container` gives each container its own home; `host` shares `~/.claude` as before. `devbox login` stores a long-lived `claude setup-token` token in `~/.config/devbox/claude.env`. Docker-group members can read it through `docker inspect`, like any env var.
3. **Git push credentials.** Don't forward `SSH_AUTH_SOCK`: the agent could push to *any* repo you can. Push from the host (commits are already on the shared working tree), or turn on `GH_PR=on` (**devbox-gh**, [gh.md](gh.md)): an MCP server on the host (`gh-mcp.py serve`, one detached process per container, like the job notifier) runs `git push` and `gh` in the project folder with your own login, and the container gets only its socket's folder (`~/.devbox/gh/<container>/`, mode 700) and a relay (`devbox-gh-mcp bridge`) that Claude starts through `--mcp-config`. No key or token enters the container. Each tool is a fixed command with checked arguments: the repo is always the project's `origin` on GitHub, pushes go only to branches matching `GH_PUSH_BRANCHES` (never `master`, `main` or the default branch, never forced), and there is no merge, close or other repo. Hooks don't run on the host's push (`core.hooksPath=/dev/null`, `--no-verify`); `.git/config` is read-only in the container, so its remote and `core.sshCommand` are yours. What remains: whoever steers Claude (a prompt injection too) can push such branches and open, edit and comment on PRs of that one repo; protect the default branch on GitHub as well.
4. **Firewall limits, and the proxy.** With `FIREWALL=1`, IPs are resolved at start, DNS stays open (an exfiltration channel), CDN hosts rotate (long sessions break), and an allowed IP also serves every other site on that CDN (another S3 bucket in the region). `FIREWALL=proxy` fixes these:
   - **The proxy** is `proxy/devbox-proxy.mjs`, about 140 lines of Node with no dependencies, run from the same image in a `devbox-proxy` container on the `devbox-net` bridge network. It is the only container with real egress. HTTPS goes through `CONNECT` and is tunnelled, never decrypted; plain HTTP is forwarded. Ports 443 and 80 only. Names that resolve to loopback or link-local addresses (cloud metadata) are refused.
   - **Identity:** each container gets `HTTPS_PROXY=http://<container>:<token>@devbox-proxy:3128`, with a fresh token for each container start. `~/.devbox/proxy/clients/<container>` holds the token and that project's `ALLOW_DOMAINS`, and only the proxy container mounts it. So one project's allowlist doesn't apply to another, and a container can't claim another's name. The files are re-read on every request, so `devbox net allow` works without a restart.
   - **Inside each container**, `firewall.sh` allows only `devbox-net:3128`, plus loopback for Docker's DNS, which resolves the proxy's name. Direct connections and other containers on the network are rejected. Docker's DNS forwards other names from outside the container's firewall (always when the host uses a local resolver such as systemd-resolved), so proxy-mode containers get `--dns 192.0.2.1`, a TEST-NET address that is never routed. Container names still resolve; nothing else does, so DNS can't carry data out. Name lookups happen only in the proxy. It's in-container iptables, not an `--internal` network, because Docker doesn't publish ports (`PORTS`, TensorBoard) from internal networks. The capability is dropped after start, as with `FIREWALL=1`.
   - **The log** is `~/.devbox/proxy/proxy.log`, rotated at 10 MB. `devbox net denied` sums up what a project was refused.
   - **Not covered:** clients that ignore `HTTPS_PROXY` fail closed. The Telegram daemon keeps the IP allowlist, because its Bun client's proxy support is unverified.
5. **Docker group = root on host.** Consider rootless Docker or Podman. The toolkit supports both with `--gpus` / CDI.
6. **Secrets** only via `ENV_FILE` (mode 600), never in the image, `.devbox.conf`, or CLI args (visible in `ps` and `docker inspect`; note `docker inspect` still shows env-file values to anyone in the docker group).
7. **Resource limits.** `--memory`, `--cpus` and `--pids-limit` keep a runaway script from freezing the workstation.

Other things worth adding:
- **Caches**: the named volume `devbox-cache-<user>` → `~/.cache` (pip, torch hub, huggingface) survives container restarts. Mount big model caches ro from the host if they're already there.
- **git-lfs** is in the image, and `~/.gitconfig` and `~/.config/git/config` are mounted ro for identity.
  Signing keys (gpg, ssh) never come in, so with `commit.gpgsign=true` commits in a container fail; `devbox up`
  says so, and `GIT_SIGNING=off` turns signing off in containers through git's `GIT_CONFIG_COUNT` env,
  leaving your files untouched.
- **Approvals** (`APPROVALS`): bypass mode still prompts for `permissions.ask` rules, PreToolUse hooks answering "ask" and Claude Code's critical-path `rm` check, and no setting turns those off. A `PermissionRequest` hook is the documented way to answer a prompt nobody will see, so entrypoint.sh writes it into managed settings (root-owned: Claude can't remove its own approver, and a project's `disableAllHooks` can't disable managed hooks). `allow` approves everything, flagged removals included: the container reaches only its mounts, datasets are read-only, and the project is in git (uncommitted work and `RW_MOUNTS` outputs are what a bad `rm` can cost); `deny` refuses with a "print it for the human" message. Answers are logged per project. `devbox approvals` audits the settings files the container loads and the hooks of the plugins they enable (`enabledPlugins`, later files overriding earlier ones; `installed_plugins.json` gives each plugin's folder, `${CLAUDE_PLUGIN_ROOT}` resolved). Not covered by CI (it needs a Claude login): that Claude Code routes ask-rule and hook-"ask" prompts through `PermissionRequest`, which the docs imply ("runs when Claude Code is about to ask you") but don't list; check it by hand on the workstation (rollout step 1).
- **Your shell** (`LOGIN_SHELL=bash|zsh|fish`, `DOTFILES`): rc files and their folders (oh-my-zsh, tpm, a stow repo) are mounted ro at the same path, only into Claude's container (not jobs or env setup, which run non-interactive shells). Read-only because rc files run on the host later; a list of credential and history paths (also behind symlinks) is refused, since Claude reads whatever is mounted. `profile.sh` runs before your rc file in every shell (`/etc/bash.bashrc`, `/etc/zsh/zprofile`, `/etc/zsh/zshrc`), sets `CONDA_AUTO_ACTIVATE=false` (only the new name: conda 25.5+ refuses both it and `CONDA_AUTO_ACTIVATE_BASE`) so a `conda init` block keeps the project env, and makes a login bash read `~/.bashrc` when no `~/.profile` is mounted (`$HOME` is otherwise empty). fish reads `profile.fish` from `/etc/fish/conf.d` instead. Claude Code's Bash tool only runs bash or zsh, so with fish `session.sh` starts Claude with `SHELL=/bin/bash`; window 0 and `devbox run` jobs are passed to tmux as separate arguments (`bash -c …`), which tmux execs without the pane shell, so bash quoting (`$'…'`) never reaches fish. The image carries generic tools rc files init (zsh + plugins, fish, starship, fzf, zoxide, direnv, bat, ripgrep, fd, and neovim, eza, atuin from their GitHub releases, checked against GitHub's sha256 digest by `gh-release.sh`, latest unless pinned with a build arg; with `$GITHUB_TOKEN` set, `devbox build` looks them up on the host and passes only the public URL and digest in, so the build has no secret and needs no BuildKit); per-user extras go in a thin image on top.
- **Ports** only on `127.0.0.1` (tensorboard/jupyter).
- **Time zone/locale** are passed through, so log timestamps match the host.
- **Project files**: add `.devbox/` and `.devbox.conf` to `.gitignore` (`inputs/samples/` is excluded automatically).
- **Notifications**: a finished `devbox job` posts to the project's Telegram topic (exit code, run time, command, last 20 log lines). Neither Telegram path for Claude works from outside Claude: the daemon's socket only takes a session's `hello` (which opens a topic), and the hook bridge is a port on each Claude's loopback. But `sendMessage` doesn't compete with the daemon's single `getUpdates` poller, so `devbox` calls the Bot API itself, with the thread id that `topics.json` keeps for the project folder (the key the daemon uses for the folder's first session). No change to the patch (`ours.ts`) or the daemon. It runs on the host as a detached `devbox _job-notify <job>` (`docker wait`, then Python's urllib), so the token never enters the job container; if the topic is gone, it posts to the chat itself. A host reboot loses the watcher, but the job dies with it too. `devbox run` jobs (tmux windows) have no notice: Claude can watch `.devbox/logs/job-*.log` and message you.
- **Team rollout**: keep this folder as a small repo (`smile2impress/ml2devbox`) so everyone uses the same image and rules. In each ML repo, the `CLAUDE.md` can say "full runs: `devbox run -- …`, started by the human".

## 5. Rollout plan
1. Install the toolkit on one workstation, then `devbox build`, then `FIREWALL=0` first to validate conda + GPU + Telegram: `devbox sh -c 'python -c "import torch;print(torch.cuda.is_available())"'`.
2. Turn on `FIREWALL=1` and fill in `ALLOW_DOMAINS` by watching what breaks (S3 endpoint, Gemini, model downloads). `devbox init` suggests the ones it finds in the code.
3. Turn on `PROTECT_HOST` and decide shared vs separate `~/.claude`. Never asking (`--dangerously-skip-permissions`, `APPROVALS=allow`) is the default behind the allowlist; with `FIREWALL=0` devbox falls back to `acceptEdits`.
4. Phase 2: `FIREWALL=proxy` on the workstation (watch `devbox net denied`, then make it the default once proven), rootless Docker, shared repo for the team.

## 6. Testing
- `make check`: shellcheck plus unit tests (`tests/test_*.sh`). No Docker needed. `test_env_job.sh` covers `ENV_SETUP` (build before start, rebuild on a changed dependency file, refusing busy or foreign folders, cleanup after a failure), venv activation in `profile.sh`, and `devbox job` against a stub `docker`. `test_jobs.sh` covers `--gpus`, `jobs`, `job logs`/`stop` and their IDs, and the Telegram notice against a local stub of the Bot API (topic, no topic, deleted topic, log tail trimmed, the watcher not holding up `devbox job`). `samples` is tested on a fake 500-case dataset (all entries without N, seed reproducibility, symlink/copy, N > total, names with spaces, git exclude, refusing foreign dirs). Naming, the ownership guard and the fleet commands are tested against a stub `docker`. `test_doctor.sh` covers each `devbox doctor` check against a stub `docker`, `curl` and `nvidia-smi`.
- `make smoke` (and CI): builds the image, runs `devbox up` on a throwaway project with and without the firewall, and checks the user, paths, ownership, read-only hooks, dropped capabilities, the VS Code label, egress, stop/up, jobs (`jobs`, `job logs`, `job stop`), and that `uv venv -p 3.10` downloads a Python through each firewall mode.
- `tests/test_telegram.sh` runs the real daemon under Bun. It refuses to start next to a live daemon whose pid it can't see (another container) and takes over from a dead one; the original starts a second poller. The smoke test also starts the daemon container and connects to its socket from a project container.
- `tests/test_proxy.sh` runs the proxy under node with curl as the client: tokens, per-container lists, CONNECT and plain HTTP, denials, live changes, the log. `tests/test_proxy_cli.sh` covers the devbox side against a stub `docker`. In CI, the smoke matrix also runs with `FIREWALL=proxy`: only the proxy is reachable, no DNS out, denials logged, `net allow` applies at once.
- Not covered by CI: GPUs, a real conda env, talking to a real bot, and VS Code attach. Check those by hand on the workstation (rollout step 1).
