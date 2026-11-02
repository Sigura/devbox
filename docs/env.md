# Project env (conda or uv)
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
- **Writable for Claude by default** (`CONDA_MODE=rw`): `pip install` goes into the env's volume,
  still not on the host. A rebuild drops what was added by hand, so lasting deps go in the project's
  files. With `CONDA_MODE=ro`, Claude can't break the env: `pip install` goes to the container's own
  `~/.local`, gone after a restart. conda itself and jobs always get them read-only.
- Package caches (conda, pip, uv) are on the `devbox-cache-<you>` volume, so rebuilds don't
  download everything again.
- Small state files on the host: `~/.devbox/state/` (which volume was built from which deps).
- Volumes stay when containers go (`down`, `restart`, `upgrade`). To free the space:
  `docker volume ls --filter label=devbox.volume=1`, then `docker volume rm …`. devbox installs or
  builds again when one is missing.

**A build that fails** doesn't stop `devbox up`: the container starts, and Claude is told about the
failure and the log, so it can fix the env itself. The next start doesn't build again (that would
wipe the fix); `devbox up --rebuild` or changed deps do. `devbox setup` and `devbox job` still stop on
a failed build.

**Which projects get an env.** Role `ml` (the default) gives every project one without asking,
built on the first `devbox up` from `environment.yaml` (and `requirements*.txt`), or from
`python` + `pip` when there is none. Other roles (`--role backend`, `none`) get no env and no
question: the image's Python (a `.venv` you make in the project works too, but lives in the project
folder on the host). `--conda-env new|none|PATH` decides it for any role; `--advanced` shows the
menu: a new env (the default when the project lists its deps) or none. `PATH` is an env folder of yours that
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
