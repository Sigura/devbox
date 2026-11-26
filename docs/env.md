# Project env (conda or uv)
**Conda is for role `ml` only** (the default role). Other roles (`--role backend`, `none`) get no
conda: the image's `python3` and [uv](https://docs.astral.sh/uv/).

**Nothing is installed on the host.** An `ml` project's container installs conda itself:
- **Where:** [Miniforge](https://github.com/conda-forge/miniforge) and the project env go into a
  Docker volume of the project's own (`devbox-conda-<project>-<hash>`, labelled with the project).
  The volume is mounted at `~/.devbox/conda` in the project's containers, and the env lives at
  `~/.devbox/conda/envs/<project>`. Your own conda (`~/miniconda3`, `~/anaconda3`, `/opt/conda`, …)
  is never mounted, run or written to.
- **When:** on the container's first start, `devbox-conda install` runs in tmux window 0 before
  Claude starts, so `devbox attach` shows it. It takes a few minutes and ~700 MB, once per project.
  The log goes to `.devbox/logs/conda-*.log`. The installer comes from the latest Miniforge release
  and is checked against the sha256 that GitHub publishes for it.
- **What the env is made from:** `environment.yml` / `environment.yaml` if there is one, otherwise
  `python` + `pip`. Then `requirements.txt` and `requirements-dev.txt`, each that is there, are installed with pip, and
  the project itself (`pip install -e .`) when it has a `pyproject.toml` or `setup.py`.
- **Writable for Claude:** conda and the env are Claude's to change (`conda install`,
  `pip install`, new envs), still inside Docker. Jobs and services (`devbox job`, `devbox serve`)
  mount the volume read-only and run what Claude's container installed. They refuse to start until
  the first install has finished.
- **If the install fails:** a step that fails (the env from `environment.yml`, the requirements,
  `pip install -e .`) is a warning and the rest goes on; without an env from `environment.yml`, the
  requirements go into a plain `python` + `pip` env. At the end `devbox-conda` names what failed
  and exits non-zero, and `devbox doctor` lists those files as changed. Claude starts anyway and is
  told about the failure and the log, so it can fix it. `devbox-conda update` tries again.
- Package caches (conda, pip, uv) are on the `devbox-cache-<you>` volume, or in one folder for all
  projects that also works offline: `PACKAGE_CACHE` ([package-cache.md](package-cache.md)).
- The volume stays when containers go (`down`, `restart`, `upgrade`). `devbox reset` removes it, and
  the next start installs again.

**Keeping the env up to date.** devbox never rebuilds the env. `devbox-conda` writes the hashes of
the files it made the env from to `.devbox/conda-env.sha256`. When one of them changes,
`devbox doctor` says which and how to update the env:
```bash
devbox sh -c 'devbox-conda update'   # conda env update --prune, the pip installs again, new hashes
```
Claude can run `devbox-conda update` itself. Put lasting changes in the project's files.

**Moving from an earlier devbox.** devbox used to have one conda per machine (`devbox-conda-<you>`,
read-only) and a separate env volume per project, built by `ENV_SETUP`. A container made that way is
remade on the next `devbox up` (Claude continues), and the new container installs the project's own
conda. `devbox doctor` lists the settings that are no longer used (`CONDA_ENV`, `CONDA_MODE`,
`ENV_SETUP`, `ENV_SETUP_FILES`, `CONDA_ROOT`) and the old volumes, with the `docker volume rm` that
frees their space.

**venv projects (uv).** The image has uv (pinned, `UV_VERSION` in the Dockerfile), so a repo whose
`make setup` runs `uv venv -p 3.10 .venv && uv pip install -e '.[dev]'` (ml2modules) works in any
role: `devbox sh`, then `make setup`. The `.venv` lives in the project folder (on the host) and
survives restarts. uv downloads a Python the image doesn't have (3.10 on an Ubuntu 24.04 image) from
`releases.astral.sh`, falling back to GitHub releases; both are on the allowlist. Downloaded Pythons
and uv's package cache live on the cache volume (`~/.cache/uv`), so venvs keep working after
`devbox restart`.
