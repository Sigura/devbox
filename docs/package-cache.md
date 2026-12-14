# Package cache and working offline (`PACKAGE_CACHE`, `OFFLINE`)
One folder on the host keeps what image builds and package installs download. Every project's
containers use it, so a package is downloaded once per machine (or once per team, on a shared
disk), and a build or an install that was done once can be done again without a network.

```bash
mkdir -p /mnt/ml2datasets/package_cache
echo 'PACKAGE_CACHE=/mnt/ml2datasets/package_cache' >> ~/.config/devbox/default.conf   # all projects; or a project's .devbox.conf
devbox cache seed     # once: copy in what your containers downloaded so far, and save the image
devbox restart        # each project: its container gets the folder
```

Without `PACKAGE_CACHE` nothing changes: downloads stay on your `devbox-cache-<user>` volume
(`~/.cache` in the containers; one per project with `CACHE_SCOPE=project`), and there is no offline mode.

Every project's Claude container writes this folder and every project installs from it, so a
hijacked agent in one project can leave packages that others install, offline without any check
(design.md, 4.8). It is off by default.

The Telegram container writes it too when it runs the engine of `/po` or voice (`TG_POLISH_MODELS`,
`TG_VOICE=on`): that engine's conda env installs from it and keeps its downloads there, as does
`devbox deps install`'s. Its `PACKAGE_CACHE` is that of the project whose `devbox up` or `devbox tg
up` made the container; `devbox tg restart` applies a changed one.

## What is kept, and where
| Folder | What | How it gets there |
|---|---|---|
| `docker/` | the devbox image and each project's `APT_PACKAGES` image, as `docker save` tars | `devbox build` and the first `devbox up` with new `APT_PACKAGES` save them; the tar of an earlier build is removed |
| `conda/pkgs` | conda's packages and its channel index | `CONDA_PKGS_DIRS` |
| `conda/installers` | the Miniforge installer and its sha256 | `devbox-conda` (ROLE=ml's first start) |
| `pip/cache`, `pip/wheels` | pip's cache; wheels of what `devbox-conda` installed with pip, and of the project's build requirements | `PIP_CACHE_DIR`; `devbox-conda install` and `update` |
| `uv/` | uv's cache | `UV_CACHE_DIR` |
| `pnpm/`, `npm/`, `corepack/` | pnpm's store, npm's cache, the pnpm and yarn that corepack fetched | `pnpm_config_store_dir` (`npm_config_store_dir` for pnpm 9 and older), `npm_config_cache`, `COREPACK_HOME` |
| `bun/` | bun's cache | `BUN_INSTALL_CACHE_DIR` |
| `installs.log` | what was added, when, by whom, for which project | devbox and `devbox-conda` |

`devbox cache` shows the folder's size by tool and what was added in the last 7 days.
`devbox cache prune [--older-than DAYS] [--dry-run] [-y]` removes what no install read or wrote in
DAYS (default 90) days, judged by the files' access and change times. A package (conda's, a wheel,
an entry of uv or bun, a tool of corepack) goes only as a whole, when none of its files was used, since a
half-removed one looks installed; pip's, pnpm's and npm's content-addressed files go one by one (the
tools check them and fetch what is missing). `docker/` stays: each build replaces its tar. On a
filesystem mounted `noatime` only writes count, so a package read every day but downloaded long ago
goes too. Offline, what was removed can't be installed again.

The folder is mounted at its own path. **Claude's container writes it** (that is where installs
happen), except `docker/`, which is read-only in every container: only the host's docker loads those
tars. **Jobs and services get it read-only** and keep the tools' usual places, so they run what
Claude's container installed and add nothing. A folder you can't write is read-only for Claude's
container too.

## Offline
`OFFLINE=auto` (the default) asks whether `OFFLINE_PROBE` (`pypi.org:443`) answers within 3 seconds,
each time an image is needed or a container is made (`devbox up`, `attach`, `restart`, `job`, `serve`),
with a package cache or without one. When it doesn't, or with `OFFLINE=on`, a yellow warning says so and:

- **No image is built.** An image that is only older than the checkout keeps running, with a warning;
  the first `devbox up` with the network builds the new one. With a cache, a missing image is loaded from
  `docker/`: the one of this checkout, else the newest one there (with a warning). A project's
  `APT_PACKAGES` image is loaded when the cache has it, else the project's last one stands in, else the
  base image runs without those packages (with a warning either way). With no image at all, `devbox up` stops and says so: the first build needs the network once.
- **The containers install offline**: `CONDA_OFFLINE=1`, `UV_OFFLINE=1`, `PIP_NO_INDEX=1`,
  `pnpm_config_offline=true`, `npm_config_offline=true`, `COREPACK_ENABLE_NETWORK=0`. With a cache they
  take what it has (`PIP_FIND_LINKS=<cache>/pip/wheels`; `devbox-conda` takes the Miniforge installer
  from it, checked against its saved sha256); without one, what the tools' own caches in `~/.cache` have.
  Either way a missing package fails at once instead of waiting on the network.
- **The firewall** (`FIREWALL=1`) finds no DNS answer and starts with an empty allowlist instead of
  waiting on each domain.
- **The container is marked** (label `devbox.offline`). The first `devbox up` or `restart` with the
  network makes it again (Claude continues): allowlist resolved, installs from the network again; for a
  running one, `devbox up` says to restart it.
- **Updating everything** once the network is back: `devbox upgrade` (new image, the running containers
  made again on it; it stops offline), and `devbox restart --no-cache` for a project's package indexes.

Online without `PACKAGE_CACHE` (or with one you can't write), what is missing comes from the network
and isn't kept for offline runs, with a warning each time: a built image, Miniforge's installer, pip's wheels.

## The cache first, `--no-cache`
With a network too, the cache comes first:

- **The image.** `devbox up`, `restart`, `job` and `serve` build nothing while an image is at hand:
  the cache's image of this checkout, else the one already loaded, else the newest in `docker/`. One
  built from older devbox files keeps running, with a warning; a devbox update reaches the containers
  with `devbox upgrade`, `devbox build`, or `devbox up --no-cache`. Only with no image anywhere is one built.
- **Installs.** conda takes its channel index as kept (`CONDA_USE_INDEX_CACHE`), npm and pnpm skip
  checking what they have cached (`prefer-offline`), and `devbox-conda` takes the Miniforge installer
  from the cache without looking up the latest release. What the cache lacks comes from the network
  and is kept. A package newer than the kept conda index isn't seen until `--no-cache`. Without
  `PACKAGE_CACHE` the same goes for the tools' own caches in `~/.cache`.

`devbox up --no-cache` / `devbox restart --no-cache` skip the cache once and renew it: the image is
built with Docker's `--no-cache` (the project's `APT_PACKAGES` image too) and saved over its tar, and
the container fetches indexes and metadata again (`CONDA_LOCAL_REPODATA_TTL=0`, `UV_REFRESH=1`,
npm's `prefer-online`, `devbox-conda` the latest Miniforge), keeping what it downloads. The container
keeps that mode until the next `up`/`restart` without the flag. Offline, `--no-cache` is skipped with a warning:
it needs the network. Without `PACKAGE_CACHE` the same modes apply to the tools' own caches in `~/.cache`.

`OFFLINE=off` never does any of this (a proxy that the probe can't see through, say).

**What it can't do.** Offline gives you what was downloaded before, in the same versions: a new
package, or a new version in a changed `requirements.txt` or lockfile, needs the network once. pnpm
needs its lockfile. Changed devbox files (`Dockerfile`) or new `APT_PACKAGES` can't be built: apt,
npm and GitHub aren't mirrored. pip installs done by hand (not by `devbox-conda`) add no wheels: run
`pip wheel -w "$DEVBOX_PACKAGE_CACHE/pip/wheels" PACKAGE` for those. And Claude itself needs its API,
or a model server on your network ([llm.md](llm.md)).

## Sharing the folder
- **Several users.** Each writes only when adding to the cache. Make the folder group-writable for
  them, with files inheriting the group: `chgrp -R GROUP DIR && chmod -R g+rwX DIR && find DIR -type d
  -exec chmod g+s {} +`, and default ACLs so new folders stay writable whatever each user's umask:
  `setfacl -R -d -m g:GROUP:rwX DIR`.
- **Trust.** Every project's Claude can write the folder, so one container can put a changed package
  where another project (or a job) installs it from. pnpm checks its store against the lockfile's
  hashes; conda and pip don't. The images in `docker/` can't be changed from a container. Keep
  projects you trust less on a `PACKAGE_CACHE` of their own, or none.
- **Disk.** Hard links don't cross filesystems: with the cache on another disk than the project,
  pnpm and uv copy packages into `node_modules` and venvs instead of linking them.
- An image tar is a few GB; `devbox cache` shows the sizes. Nothing is removed on its own except the
  tar of an earlier build: `devbox cache prune`, or delete what you don't need (any folder but the one of a running install).
