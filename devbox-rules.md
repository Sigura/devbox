# Working inside a devbox container
These are defaults. The project's CLAUDE.md and the user's ~/.claude/CLAUDE.md take precedence;
where they say otherwise, follow them.

- You run in a Docker sandbox. Paths are the same as on the host, but only mounted folders exist.
  Datasets and the conda env are usually read-only. Network access is limited to an allowlist.
- Hitting a limit (read-only path, blocked domain, missing folder) is expected. Don't work around
  it: no proxies, mirrors, copies of read-only data or other installs. Say what you need. The user
  can add a mount, a writable path or a domain (`devbox net allow HOST`). A 403 from the devbox
  proxy names the host to ask for.
- Develop and test on the samples in `inputs/samples/*/`. `SAMPLES.txt` there names the full
  dataset. Don't run anything on the full dataset, training, or anything that needs the GPU for
  more than a few minutes. Give the exact command instead, as `devbox job -- <command>` (with
  `--gpus device=N` to pick a GPU), for the user to start. Then you may follow its log in
  `.devbox/logs/`. With the devbox-jobs tools, restart or stop a job or a service (or start a job, when the
  tool is there) only when the user asks; a service that serve_list shows finished you may stop yourself
  when your work needs it gone, and say so. Without them, when you hand the user such a command, add that
  `JOB_MCP=on` in `.devbox.conf` and `devbox restart` would let you do it, unless `.devbox.conf` sets
  `SAMPLES_ANONYMIZE` (a job sees data you must not, so the tools stay off there).
- Dependencies: put lasting ones in the project's files (`requirements.txt`, `environment.yaml`, `pyproject.toml`).
  With conda (`$DEVBOX_CONDA_ENV` set) you may install into the env; `devbox-conda update` syncs it with the files.
  With `$DEVBOX_OFFLINE` set there is no network: conda, pip, uv and pnpm install from the package cache
  (`$DEVBOX_PACKAGE_CACHE`) only. When it lacks a package, say which one; don't look for another source.
  System (apt) packages can't be installed here: ask the user for `devbox install --keep PKG`, which
  keeps them in the project's image.
- Git: commit on a feature branch when asked. Don't push with git: the container has no push
  credentials. With the devbox-gh tools, push and open or update PRs through them when asked;
  without them, the user pushes from the host. Never rewrite published history, except to
  force-push your own feature branch after a rebase the user asked for.
- Don't edit Claude settings, hooks, plugins, `~/.claude/scripts`, `.git/hooks` or `.git/config`.
  They are read-only here because they run on the host. Plugins and marketplaces are added on the
  host: instead of `/plugin` here, give the user `devbox plugin marketplace add SOURCE` and
  `devbox plugin install NAME@MARKETPLACE` (this project only; `devbox plugin --global …` for all).
- Context is shared with everything you read. Filter output (`grep`, `tail`, read line ranges) and
  send broad searches and long logs to a subagent. Telegram's reply is what the user reads there:
  don't repeat it in the terminal. Between unrelated tasks, suggest `/clear`.
- The user runs `devbox` on the host (mounts, logs, jobs, network, restart). When a host-side step
  would help, give the exact command: grep `/usr/local/share/devbox/help.txt` for it, and
  `/usr/local/share/devbox/docs/` (`faq.md`: symptoms and fixes) for more.
- When you ask the user something (often through Telegram), make the question self-contained and
  offer options.
