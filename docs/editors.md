# Editors (VS Code and Cursor)
Attach with *Dev Containers: Attach to Running Container…* in VS Code or Cursor
(Cursor needs its own `anysphere.remote-containers`). Both IDEs install a server in the container;
devbox keeps it on a per-user volume (`devbox-vscode-<user>`, `devbox-cursor-<user>`), so servers and
extensions survive restarts and are shared by every container on the machine.

**From another machine** (your laptop, with the containers on a workstation): there is no SSH into a
container and no port to open. You SSH to the host, on its usual port, and reach the container from there.

The whole first-time setup is in [From a laptop, step by step](laptop.md); in short:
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
   - Instead of a local window, a *Remote-SSH* window to `ws` works too: run *Attach* there.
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
  older than the laptop's client ([Docker versions](docker-versions.md)).
- **VS Code, the other way:** *Remote-SSH: Connect to Host…* → `you@workstation`, then in that
  window *Dev Containers: Attach to Running Container…*.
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
  ([design doc 3.6](design.md#36-vs-code)). With a Docker context it copies your *laptop's*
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

## Chat in VS Code (`IDE_AGENT`)
`IDE_AGENT=on` (the default, any `AGENT`) gives VS Code's chat in an attached container what the agent
in tmux has. Each container start writes, inside the container:
- **Rules:** `~/.copilot/instructions/devbox.instructions.md` (`applyTo: "**"`), devbox's rules and the
  role's, plus a note when the conda install failed. The project's `CLAUDE.md`/`AGENTS.md` and your
  `~/.claude/CLAUDE.md` reach the chat by VS Code's own settings (`chat.useClaudeMdFile`).
- **MCP tools** (devbox-gh, devbox-jobs, devbox-projects, as they are on for the project):
  `~/.copilot/mcp-config.json` for the Copilot runtime, and the remote user `mcp.json`
  (`~/.vscode-server/data/User/mcp.json`) for VS Code's chat; servers you added there stay. That file is
  on the volume all your containers share, so its entries name no socket: each container's bridge reads
  its own from the environment and offers no tools where the feature is off. VS Code may ask once to
  trust them after they change. The project's `.vscode/` is never written.
- **Approvals:** with `APPROVALS` allowing (`allow`, or `auto` with the default never-ask), the
  container's label sets `chat.tools.global.autoApprove: true`, so the chat runs tools without asking;
  otherwise false. VS Code has no setting that refuses, so `deny` asks there like `ask`. The label goes
  into the shared `data/Machine/settings.json` on attach, so the last attached container decides.

Copilot signs in with the editor's GitHub account: no token goes into the container. Its hosts are in
the base allowlist. `IDE_AGENT=off` in `.devbox.conf`, then `devbox restart`, writes none of this
(files written before stay until you delete them).
