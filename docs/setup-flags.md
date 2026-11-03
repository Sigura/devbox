# Setup flags and changing answers later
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
| Kind of project: `ml` builds an env without asking; a role in `ROLE_TEMPLATES` also gets its agent template in an empty folder | `--role ml\|none\|…` | only with `ROLE_TEMPLATES` set, in an empty folder (default `ml`); other roles skip the env and samples questions | `ROLE`, project |
| Python env | `--conda-env new\|none\|PATH` (new: built in a container from the project's files with devbox's own conda; none: the image's Python; PATH: an env or venv folder, not one of your own conda's), `--env-setup CMD` (the build command; implies new) | no: role `ml` `new`, other roles `none` | `CONDA_ENV`, `ENV_SETUP`, project |
| Can Claude install into it | `--conda-mode rw\|ro` | yes (default `rw`) | `CONDA_MODE`, project |
| Folders next to the project, hidden ones too, not credentials or history (read-only) | `--siblings all\|none\|ml2cv,weights` (`all`: only the git repos) | yes | `RO_MOUNTS`, project |
| Data folders (read-only) | `--data DIR` (repeatable) | no menu: flag only | `RO_MOUNTS`, project |
| Another read-only folder | `--data DIR` | no | `RO_MOUNTS`, project |
| Writable folder for outputs | `--rw DIR` (repeatable) | yes | `RW_MOUNTS`, project |
| Dataset samples | `--samples DIR[:N]`, `--samples-glob`, `--samples-seed`, `--samples-anonymize CMD` | only with `--data` | `SAMPLES…`, project |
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
  only if you say so, give a machine flag, or add `--advanced`. When an answer changed and the
  project's container exists, it is restarted with the new settings (Claude continues); other
  projects get machine changes at their next restart (`devbox restart --all` for all at once).
- `devbox restart --all` restarts every running container, for a machine setting that should apply
  everywhere now.
