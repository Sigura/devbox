# From a laptop, step by step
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
   too old: see [Docker versions](docker-versions.md).
3. VS Code with the **Dev Containers** extension, and in your user settings (so your git
   credentials stay out of the containers):
   ```jsonc
   "dev.containers.copyGitConfig": false,
   "dev.containers.gitCredentialHelperConfigLocation": "none"
   ```

**Once per workstation** (`ssh ws`)
1. devbox itself ([Quick start](../README.md#quick-start)): the clone and the `~/.local/bin/devbox` link.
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
A new, empty project starts with a role's agent template ([Roles](roles.md)):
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

**What went wrong on the first real setup, and the fix** (why each happens: [FAQ](faq.md))

| You see | Why, and what to do |
|---|---|
| `client version 1.52 is too new. Maximum supported API version is 1.41` | Docker on the workstation is older than the laptop's client: upgrade it there ([Docker versions](docker-versions.md)) |
| Claude asks for `/login` on every start; `/status` shows `CLAUDE_CODE_OAUTH_TOKEN` | The `devbox login` token wins over `/login`: `rm ~/.config/devbox/claude.env`, `devbox restart`, `/login` once more |
| `Channels are not currently available`, or `Organization policy: Couldn't load … (401)` | The same token. If it remains after `/login`: your claude.ai organization's Owner enables *Claude Code → Channels* |
| Claude's first lines say `--channels blocked by org policy`; permission prompts don't reach Telegram | The organization of the account logged in inside the container has Channels off. Messages still reach Claude: the plugin types them into its terminal ([telegram/README.md](../telegram/README.md#channels-blocked-typed-prompts)), but permission prompts are answered there (`devbox attach`). For channels proper, its Owner enables *Organization settings → Claude Code → Channels* (`channelsEnabled`); `/status` in `devbox attach` says `Channels: Configured but not active (blocked by org policy)` and shows the account |
| `devbox: /home/you is not a project folder` | A new terminal starts in `~`: `cd ~/project` first |
| `no such file or directory: ~/powerlevel10k/…` in the container's shell | Run `devbox restart` with a current devbox: what your rc file sources from `~` is mounted read-only ([dotfiles](shell.md)) |
| `devbox code` does nothing | Run it in the Remote-SSH window's own terminal, or use *Attach* on the laptop |
| `devbox code` from Remote-SSH: *Could not resolve host*, or *cannot attach to the container … it no longer exists* | The new window needs the laptop's name for the workstation: `devbox up --ssh-name <Host in the laptop's ~/.ssh/config>` ([FAQ](faq.md#access-and-vs-code)) |
| `no sessions` from `devbox attach`, or `EACCES` for transcripts | An old devbox ran `docker exec` as root: update devbox |
| `devbox tg logs`: `getUpdates 409` for a minute after a restart | The old daemon's request was still open at Telegram; it clears by itself. Lasting 409s (`devbox tg check` warns once the daemon is up 2 minutes): another program reads the same bot ([FAQ](faq.md#telegram)) |
| `devbox tg setup`: `3 conflict(s); resolve …/merged.ts` | Fixed in a current devbox: update it and run `devbox tg setup` again |
| No topic for the project; `devbox tg logs` has no `session pid … in <project>` line | Telegram is off for the project: `devbox tg check` says where (a settings file's `enabledPlugins`, or switched off in `/mcp`, which the container undoes at start); then `devbox restart` |
| Topic says *No session is running for …* | Claude isn't running (`devbox up`), or Telegram is switched off for the project in `/mcp` (`devbox tg check` says so): `devbox restart` switches it back on; `devbox tg setup` doesn't |
| `nvidia-smi` in the container: `Failed to initialize NVML: Unknown Error` | `no-cgroups = true` in `/etc/nvidia-container-runtime/config.toml` (`devbox doctor` fails on it and gives the fix), or the container lost its GPU after a `systemctl daemon-reload`: `devbox restart` ([FAQ](faq.md#gpus)) |
| `--gpus 1` gave a busy GPU | A number is a count (Docker takes GPU 0); name the GPU: `--gpus device=3` |
| `devbox tg setup` stops at "waiting up to 5 min" | You chose to pair another account (n to "Keep them as they are"): message the bot from it, or `Ctrl-C` to stop waiting (setup goes on) |
