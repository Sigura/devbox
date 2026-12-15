# devbox FAQ

Answers from setting devbox up on a remote GPU workstation used from a laptop. The fixes they led to
make most of these rare now, but each answer says *why*, so the next odd case is easier to place.
The short version is the table in the README's
[From a laptop, step by step](laptop.md).

- [Finding out what's wrong](#finding-out-whats-wrong)
- [Access and VS Code](#access-and-vs-code)
- [Claude login](#claude-login)
- [Telegram](#telegram)
- [Model servers](#model-servers)
- [GPUs](#gpus)
- [Docker on the workstation](#docker-on-the-workstation)
- [Shell](#shell)

## Finding out what's wrong

Run these in the project folder on the workstation; each says more than the symptom does.

| Command | What it tells you |
|---|---|
| `devbox doctor` | Every check, one line each; each `FAIL` names its fix. Also the Claude account on each side, Docker's API version, which GPU the container has and what it sees |
| `devbox doctor --fix` (`-y`: no questions) | The same, then the fix of each known issue it can fix itself, asked y/N one by one (a restart, a `rm`, a `mkdir`, a `sed` on a settings file); the rest stay as doctor said them. `devbox up` and `attach` end with `N known issues: devbox doctor --fix` when the project's files show some it can fix (conda env, settings, mounts, package cache, `ENV_FILE`, Telegram's engine env): that count reads files only, no Docker, no network |
| `devbox tg check` | Telegram only: token, topics, pairing, patch, whether it's switched off for the project, channels blocked for the account, lasting 409s |
| `devbox tg logs` | The daemon: `session pid … in <project> → {…}` when a project's Claude connects, `disconnected` when it goes |
| `devbox sh -c 'tmux capture-pane -p -t claude -S -3000' \| grep -inE 'channel\|policy\|401'` | Claude's own startup and error lines, without attaching |
| `/status` in Claude (`devbox attach`, `C-b d` to leave) | The account and organization Claude uses, how it's logged in, and `Channels: …` |
| `jq '.projects["'"$PWD"'"].disabledMcpServers' ~/.claude-devbox/<project>/.claude.json` | Whether Telegram is switched off for the project in `/mcp` (with `CLAUDE_HOME=devbox`: `~/.claude-devbox/shared/.claude.json`) |
| `devbox sh -c nvidia-smi` | Whether the container can use its GPU |
| `docker run --rm --gpus device=0 ubuntu:24.04 nvidia-smi -L` | Whether *any* container gets a GPU on this machine (devbox not involved) |

Claude restarts with `--continue`, so its screen starts with the previous conversation. An old
error there (say `401 Invalid bearer token`) may be history; `/status` shows what holds now.

*I ran `git pull`. What now?* `devbox upgrade`: it copies the new Telegram scripts, applies the
patch to the plugin, builds the image if its files changed, and restarts the daemon, proxy,
devbox-gh and running containers (Claude continues). `devbox up` and `devbox attach` print
`behind this checkout (…)` until then; `devbox doctor` shows `plugin not patched` and how many
commits ago the container was made. A container that `devbox up` or `restart` makes gets this
checkout's Telegram patch in its own copy of the plugin anyway (same plugin version only); the
host's plugin waits for `devbox upgrade`.

## Access and VS Code

*Can I SSH into the container?* No, and you don't need to: a container has no sshd and opens no
port. SSH goes to the workstation, and from there to the container: VS Code's *Attach* through a
Docker context (one step) or a Remote-SSH window, a terminal with `ssh -t ws 'cd ~/project &&
~/.local/bin/devbox attach'`. sshd in each container would add a daemon, a port and host keys per
container for the same result ([design doc 3.6](design.md#36-vs-code)).

*`ssh ws 'devbox …'` says `command not found`.* A command given to `ssh` runs in a non-interactive
shell, which skips `~/.zshrc`, where `~/.local/bin` usually joins `PATH`. Give the full path
(`~/.local/bin/devbox`) or put `export PATH="$HOME/.local/bin:$PATH"` in `~/.zshenv`.

*Why does devbox refuse to run in `~`?* devbox takes the current folder as the project. In `~`,
`devbox attach` would start a container named after you with your whole home mounted
read-write. New terminals (VS Code, ssh) open in `~`, so this was easy to do by accident.

*What are `devbox-tg` and `devbox-proxy` in VS Code's container list?* devbox's own services:
the Telegram daemon (one per machine and bot) and the egress proxy (`FIREWALL=proxy`). They run
on purpose, restart with Docker, and are never attached to; your project's container is named after
its folder.

*The attached window shows "Running the postAttachCommand … devbox-ide-sync … Done. Press any key".*
That's fine: devbox installs your editor extensions into the container on attach (`IDE_EXTENSIONS`,
`devbox ide`). The terminal it used can be closed.

*Why `docker exec -u "$(id -u):$(id -g)"` and never a bare `docker exec`?* The image has no user;
devbox creates yours at start. A bare `docker exec` is root, which (with the capabilities dropped)
can't write your `~/.claude` (Claude: `EACCES` for transcripts, the trust answer not saved) and
doesn't see your tmux session (`no sessions`). devbox's own commands pass `-u`.

## Claude login

*`devbox up` in a new project, and Claude asks for `/login` again. Why not the host's session?* By
design: containers keep history, sessions and login apart from the host (`CLAUDE_HOME`). With
`devbox` (`--claude-home shared`) one `/login` serves every container; with `container` each container
needs its own; with `host` they share `~/.claude`, your login and your history. When the host is
logged in, `devbox up` copies its login into a Claude home that has none, so Claude asks only when
neither has one; `devbox up` says so before Claude asks. Change it with `devbox up --claude-home shared`.

*Claude asks for `/login` on every start.* The `devbox login` token (`~/.config/devbox/claude.env`)
is passed to every container as `CLAUDE_CODE_OAUTH_TOKEN`, which wins over a `/login`. Remove the
file, `devbox restart`, and `/login` once; `/status` should no longer show `CLAUDE_CODE_OAUTH_TOKEN`.
`devbox doctor` fails on the token when Telegram is set up.

*Why does the token break Telegram?* Claude Code checks your organization's policy before it allows
channels, and that request is rejected (401) for a `claude setup-token` token: `/status` shows
`Organization policy: Couldn't load` and `Channels: Configured but not active`. A `/login` in the
container loads the policy. Still refused after that: see
[channels blocked by org policy](#channels-blocked-by-org-policy).

*Which account does each side use?* `devbox doctor` prints both: `Claude account on the host: …`
(`~/.claude.json`) and `Claude account in containers: …` (the containers' own `.claude.json`). On the
first workstation that was a personal account on the host and the company's in the containers,
which matters for what the organization allows (channels, below).

*My personal account on the host, the company's in containers: do they clash?* Not by default.
`CLAUDE_HOME=devbox` (one login for all containers) and `container` (one per container) keep the
containers' login apart from the host's `~/.claude`. The first `devbox up` starts them from a copy
of the host's login; a `/login` in a container then replaces only that copy, and `devbox login
--from-host` copies the host's again. Only `CLAUDE_HOME=host` shares it, and then a `/login` on
either side replaces the other's.

*`/plugin marketplace add` or `/plugin install` fails with `EROFS: read-only file system` under
`~/.claude/plugins`.* By design (`PROTECT_PLUGINS`): your host Claude runs plugin hooks and MCP
servers unsandboxed, so Claude's container mustn't write the code it runs. On the host,
`devbox plugin marketplace add SOURCE` and `devbox plugin install NAME@MARKETPLACE` run
`claude plugin …` in a one-off container and restart the project's container so Claude loads it.
They install for this project only, into `.devbox/claude-plugins`, which its container loads
(`--plugin-dir`) and your own Claude never sees: a company marketplace stays out of a personal
login. `devbox plugin --global …` installs into `~/.claude/plugins` instead, for every container
(other running ones: `devbox restart`) and the host, as the Telegram plugin is. Containers have no
`~/.ssh`: a `git@github.com:` source clones over https with the host's `gh` login (`gh auth login`). `PROTECT_PLUGINS=0` in a project's `.devbox.conf` makes the
folder writable from that project's container, giving up that protection.

*Why isn't there a "trust this folder?" question?* The container marks its own project folder
trusted at start: the container is the sandbox, and nobody is at the prompt when it starts.

## Telegram

### Channels blocked by org policy

Messages show up in Claude as typed prompts, and permission prompts stay in the terminal. Before this
fallback the topic opened (*Session started in …*) but Claude never answered. Claude's first lines
and `/status` say why:
```
▎ --channels blocked by org policy (plugin:telegram@claude-plugins-official)
▎ Have an administrator set channelsEnabled: true in managed settings to enable
Channels:          Configured but not active (blocked by org policy): plugin:telegram@claude-plugins-official
```
Since Claude Code 2.1.316 the first two lines are folded into `1 more notice hidden`; its log of the
plugin's MCP server (`~/.cache/claude-cli-nodejs/<project>/mcp-logs-plugin-telegram-telegram/`, newest
file) still says `Channel notifications skipped: channels not enabled by org policy`, and the plugin
and `devbox tg check` read it there. The plugin's patch comes with `devbox tg setup`; then `devbox restart`.
The organization of the account logged in *inside the container* has Channels off. The Telegram
plugin still starts and connects to the daemon (hence the topic), but Claude Code drops what it
sends. So the plugin types each message into Claude's terminal as a prompt instead
([telegram/README.md](../telegram/README.md#channels-blocked-typed-prompts)): answers come back to
the topic as usual, but permission prompts are answered in the terminal (`devbox attach`).
`devbox tg check` notes it. For channels proper, an Owner enables *Organization settings → Claude
Code → Channels* (`channelsEnabled`); then `devbox restart`. devbox doesn't set `channelsEnabled` in
the container's managed settings itself.

*"No session is running for /home/you/project. Start one there with …" in the topic.* The daemon
has no session for that topic. Either the project's Claude isn't running (`devbox up`), or
Telegram is switched off for the project in `/mcp`: then the project's `disabledMcpServers` (in the
containers' `.claude.json`) holds `plugin:telegram:telegram`, and `devbox tg check` says
`switched off for this project in /mcp`. The container removes that entry when it starts, so
`devbox restart` switches it back on. `devbox tg setup` doesn't: it only restarts the daemon.

*Messages sent during a restart get no answer.* While `devbox restart` or `devbox tg setup` runs,
the old session or daemon is going away, and a message can be handed to a session that is just
ending. Wait for *Session started* or *Reconnected to the bot daemon* in the topic, then write again.

*No topic for my project.* A topic opens when the project's Claude connects to the daemon;
`devbox tg logs` then shows `session pid … in <project>`. No such line: the plugin is off for the
project (`devbox tg check` says where: a settings file's `enabledPlugins`, or switched off in `/mcp`,
which the container undoes at start), channels are refused (login, above), or Claude still runs
code from before a `devbox tg setup` (`devbox restart`).

*`getUpdates 409: another poller holds the token`.* Telegram lets one program read a bot's messages.
For a minute after the daemon restarts, it's the previous daemon's request still open at Telegram,
and it clears by itself. Lasting 409s mean a second reader (`devbox tg check` and `doctor` warn about
409s in the last 5 minutes once the daemon has been up for 2): a Claude with `--channels` outside
devbox, another machine with the same bot, a `devbox-tg-*` for another `TG_BOT`. To be sure, stop
the daemon (`docker stop devbox-tg`), wait 40 s, and call `getUpdates` yourself: a 409 then is
someone else (the token shows up in `ps` for that second; don't do it on a shared machine).
The daemon says so in the bot's chat too: at 4 409s within 5 minutes, one up less than 10 minutes
(e.g. devbox just started on a second laptop with the same bot) stops reading for good and says its
sessions get no messages until `devbox tg restart` there; one up longer warns once, and says when
the 409s stopped.

*`another daemon is running`, over and over.* A daemon killed in its container left `daemon.pid`,
and the next one, in a fresh container with pids from 1, got the same pid and took itself for a
live daemon. Fixed in the daemon; an old copy in `~/.claude/scripts` is replaced by `devbox tg setup`.

*`devbox tg setup` waits and nothing happens.* It's waiting for a message from a new account to
pair (you chose to pair another). Message the bot from that account, or `Ctrl-C`: that stops only
the wait, and setup finishes and starts the daemon again. An account that is paired already ends
the wait when it writes.

*`devbox tg setup`: `3 conflict(s); resolve …/merged.ts`.* An older devbox merged its new patch with
its own earlier patch of the same plugin version. A current devbox replaces the earlier patch: run
`devbox tg setup` again.

*Who can talk to the bot?* Only paired accounts, with the default `allowlist` policy: `/telegram:access`
in Claude lists them (and pending pairings, groups). Strangers' messages are dropped, not answered.

*The bot token was pasted somewhere.* @BotFather: `/mybots` → the bot → *API Token* → *Revoke*, then
`devbox tg setup` and answer n to "Keep bot …?". Pairing and topics stay.

*`/po has no model`, or `devbox doctor`: `/po: the engine isn't running in devbox-tg`.* With
`TG_POLISH_MODELS`, the Telegram daemon's container runs `/po`'s model itself
([telegram/README.md](../telegram/README.md)). `devbox tg logs` shows its `tg-polish` lines:
- *`/po has no model` and doctor says nothing of `/po`*: it is off by default. `devbox up --polish on`
  (or `TG_POLISH=on` in `.devbox.conf`), then `devbox tg restart`.
- *`the engine's env isn't in ~/.devbox/tg-polish yet`*: the container's first start makes it
  (3.4 GB on disk); `/po` works once the log says `serving on …/polish.sock`.
- *`devbox-tg was made with other /po settings`*: the container is shared and made once:
  `devbox tg restart`.
- *`Model … is not in …`* as `/po`'s answer: the weights of the chosen tier aren't in the folder
  under the name `default_config.toml` expects; a `polish.toml` in the bot's state folder names yours.
- *`made from an older environment.yml`*: `rm -rf ~/.devbox/tg-polish`, then `devbox tg restart`
  (`devbox doctor --fix` offers it).
- *`the engine's env in ~/.devbox/tg-polish didn't install (environment.yml failed …)`*: a step of its
  install failed (a download cut off, the disk full), and the install, which runs on every start, stops
  trying once its stamp (`.devbox/conda-env.sha256`) is written: the failed file's hash is zeros there.
  `devbox tg logs` shows the step's error; `rm ~/.devbox/tg-polish/.devbox/conda-env.sha256`, then
  `devbox tg restart` makes the env again (`devbox doctor --fix` does both). With `PACKAGE_CACHE`, the
  Telegram container keeps conda's downloads there too, so a second try doesn't fetch them again.

*A voice message reaches Claude as an attachment, or `🎙 voice, not transcribed`.* Voice as text is
`TG_VOICE=on` ([telegram/README.md](../telegram/README.md)); `devbox doctor` has a `voice:` line:
- *no `voice:` line, and no `🎙` answer in the chat*: it is off by default. `devbox up --voice on`,
  then `devbox tg restart`, and `devbox restart` for a session that was already running.
- *`voice: devbox-tg was made without it`*: `devbox tg restart` downloads the weights and starts the
  engine.
- *`devbox tg up` stops at `didn't download`*: run it again, it continues the file. *`its SHA-256
  isn't the one in …/weights.tsv`*: the file is deleted and the next `devbox tg up` downloads it again.
- *`voice: the engine's env isn't in ~/.devbox/tg-polish yet`*, *`the engine isn't running`*,
  *`made from an older environment.yml`* (an env from before voice has no Whisper: `No module named
  'faster_whisper'`): as for `/po` above.
- *`⚠️ whisper-… ran on the CPU`*: no GPU of the Telegram container had room for Whisper; the text is
  right but came slower.

*`/projects` or `/devbox NAME` answers with an error.* Both work in the bot's own chat, outside
topics, for the admin only ([telegram/README.md](../telegram/README.md#projects-from-telegram-projects-devbox-name));
`devbox doctor` has `devbox-projects:` lines:
- *`/projects is for the bot's admin only (TG_ADMIN)`*: the admin is `TG_ADMIN` (a user id, in
  `~/.config/devbox/default.conf`), or the first paired account when it is empty; then `devbox tg restart`.
- *`devbox-projects isn't running on the host`*, doctor's *`devbox-projects: not running for devbox-tg`*:
  `devbox tg up` starts it (it needs `python3` on the host); its log is `~/.devbox/projects/devbox-tg.log`.
- *`this daemon was started without devbox-projects`*, or `devbox tg up` says *`was made before /projects
  or with another TG_ADMIN`*: `devbox tg restart`.
- *`no project NAME under …`*: a project is a folder with a `.devbox.conf` at most two levels under
  `PROJECTS_ROOT` (default `~`); hidden folders aren't looked into.
- *`devbox up is still going after 90 s`*: it goes on (often an image build); its log is
  `<project>/.devbox/logs/projects-up.log`. Until it ends, another start or restart of that project,
  from Telegram or a Claude with `PROJECTS_MCP=on`, answers *`a devbox up or restart is still going there`*.
- Claude has no devbox-projects tools: doctor says *`not running for NAME (PROJECTS_MCP=on)`* (`devbox up`
  starts it) or *`off here: … PROJECTS_MCP_PROJECTS doesn't list`* (add the folder there, then `devbox restart`).

## Model servers

*`devbox doctor`: `model big (local): no answer from its /health (http://llm-local:8080/v1)`.* doctor
asks each server of the project's provider (`LLM_PROVIDER`) for `/health` from the host, at
`127.0.0.1` and the URL's port, and got nothing within 3 s. `devbox llm` shows the same for every
provider of the machine. doctor looks for the `devbox serve` service, of any project, that publishes
the URL's port, and its line ends with the next step:
- *`service S of P runs`*: its log (`cd P && devbox serve logs S`) shows a model still loading, which
  answers once it's up, or what went wrong. *`keeps restarting`*: its command fails; the log says why.
- *`service S of P is exited`* (or `finished`): `cd P && devbox serve restart S`; `devbox doctor --fix`
  runs it.
- *`no devbox service publishes port N`*: nothing serves it, or not with `devbox serve`. Serve it in the
  model's project (`devbox serve NAME --port N --shared -- CMD`), or paste the quoted prompt to Claude
  there. If something else runs it, is its port the one in `~/.config/devbox/llm/NAME.conf`?

*`devbox doctor`: `model deepseek-chat (local): hosted, no answer from https://api.deepseek.com/v1/models`.*
A hosted API (https on 443 at an internet name) has no `/health`, so doctor asks it for its model list
with the server's `key=` file and got an error within 5 s: a wrong or missing key (401), a typo in the URL,
or this machine can't reach the host. `curl -sS -H "Authorization: Bearer $(cat KEYFILE)" URL/models` on
the host shows which.

*`devbox doctor`: `model provider local: LLM_TOOLS_DIR … : no such folder, so devbox up stops`.* The
provider file names a folder (`LLM_CONFIG_DIR`, `LLM_TOOLS_DIR`) that isn't there: make it, or fix or
remove the line in `~/.config/devbox/llm/NAME.conf`.

doctor's answer is the host's, not the container's. When doctor says `answers` and OpenCode in the
container still can't connect:
- The service was started without `--shared`: the port is on `127.0.0.1` only, which containers
  can't reach. Stop it and serve it again with `--shared`.
- A host firewall (ufw) blocks containers from the gateway address: allow the ports from Docker's
  networks. From the container, `devbox sh -c 'curl -sS -m 3 http://llm-local:8080/health'` tells.
- The container was made before the provider changed: `devbox restart`.

*`devbox up`: `LLM_PROVIDER=local has no server 'big' (LLM_MODEL, LLM_SMALL_MODEL, LLM_REVIEWER, LLM_AGENTS); it has: qwen-coder qwen-fast`.*
One of those settings, in the provider file or the project's `.devbox.conf`, names a model that isn't
an ID in the provider's `LLM_SERVERS`. Use one of the IDs listed, or add the server.

*`numactl --interleave=all …`: `set_mempolicy: Operation not permitted`; `ulimit -l` says `8192`, and
`--mlock` can't lock the model.* Docker's defaults: NUMA placement needs `CAP_ADD=( SYS_NICE )`, locking
a large model `MEMLOCK=unlimited`, in `.devbox.conf`. Then `devbox restart`; a service `devbox serve stop
NAME` and serve it again (`serve restart` keeps the old container). In a `devbox sh` shell numactl still
fails: only Claude's session, jobs and services get the capability. `devbox doctor` shows both
([NUMA and locked memory](jobs.md#numa-and-locked-memory-cap_add-memlock)).

*`devbox llm off`: `AGENT=opencode in … keeps OpenCode`.* The provider is gone, but the settings file
itself asks for OpenCode. `devbox agent claude --keep` saves `AGENT=claude` there and restarts with
Claude Code; `devbox agent claude` does it for this container only.

*`devbox up`: `proj runs AGENT=opencode, the settings say claude: devbox restart applies it`.* The
container was started with `devbox agent` (or `llm use`) without `--keep`, which lasts until it is
made again. Nothing to do to keep it; `devbox restart` goes back to the settings.

More: [OpenCode](opencode.md).

## OpenCode's checks (`OPENCODE_GATE`)

*No review after an edit, although `LLM_REVIEWER` is set.* The review runs when a turn ends with files
edited, and only while OpenCode's server is up: the TUI and `opencode serve` keep it, `opencode run`
exits before it. Then: `devbox sh -c 'devbox-opencode-config | jq "{plugin, agent}"'` prints what the
container's OpenCode got; it needs `plugin` (so `OPENCODE_GATE` is not `off`) and the agent
`devbox-review` (so `LLM_REVIEWER` names a server of the provider, and the container was made after it
was set: `devbox restart`). A reviewer that answers `OK` shows nothing; after two rounds of findings for
the same message of yours it stays quiet until the next.

*`devbox gate: scripts/check.sh still fails after 2 fix rounds; left to you.`* The model got the check's
failure twice and didn't fix it. Run `scripts/check.sh` yourself (`devbox sh`), fix it or tell the model
what to do; the next message of yours starts two new rounds.

*The model answers a check failure in words, without editing.* Then there is no new check and no
note: the loop ends there. Ask it to fix the failure, or fix it yourself.

## GPUs

*"warning: GPUs: NVIDIA driver/library version mismatch … starts without GPUs"; `nvidia-smi` on the
host: "Failed to initialize NVML: Driver/library version mismatch".* The NVIDIA driver was updated
(apt, unattended-upgrades) and the machine not rebooted since: the new libraries meet the old kernel
module still loaded, and NVIDIA's container hook refuses every `--gpus` container. Rather than not
start at all, `devbox up`, `job` and `serve` start their containers without GPUs and warn (`doctor`
too). Reboot the machine; then `devbox restart` gives Claude's container its GPUs (Claude continues;
`devbox up` reminds you), and jobs or services get them when started again. GPUS=none in
`.devbox.conf` turns GPUs off for the project and silences the warning.

*Driver/library version mismatch only in one project's container, after adding CUDA packages; the
host's `nvidia-smi` is fine.* Ubuntu's `nvidia-cuda-toolkit` (or anything else pulling
`libnvidia-compute-*`) put driver libraries into the image, and they shadow the host's, which NVIDIA's
runtime mounts. Take it out of `APT_PACKAGES` and use NVIDIA's repo for the compiler instead:
`cuda-keyring` in `.devbox/Dockerfile.extra` and `cuda-nvcc-12-8 cuda-cudart-dev-12-8
libcublas-dev-12-8` in `APT_PACKAGES` (devbox.conf.example has the lines), then `devbox restart`.

*A package I installed is gone after `devbox restart` or `upgrade`.* `devbox install` installs into
the running container only. `devbox install --keep PKG` (or `APT_PACKAGES` in `.devbox.conf`) builds
it into the project's own image, FROM the current base, on the next `up`/`restart`/`upgrade`
([design 3.5](design.md#35-one-image-many-containers-the-management-commands)).

*`nvidia-smi` in the container: "Failed to initialize NVML: Unknown Error", though `/dev/nvidia*` is
there.* The container can't open its GPU. First check whether any container gets one:
`docker run --rm --gpus device=0 ubuntu:24.04 nvidia-smi -L`.
- That fails too (the first workstation): look at `/etc/nvidia-container-runtime/config.toml`.
  `no-cgroups = true` is meant for rootless Docker; with Docker running as root, NVIDIA's hook then
  leaves every container's GPU devices closed. Turn it off (no Docker restart needed), then
  `devbox restart`; `devbox doctor` fails on it:
  ```bash
  sudo sed -i -E 's/^([[:space:]]*no-cgroups[[:space:]]*=[[:space:]]*)true/\1false/' /etc/nvidia-container-runtime/config.toml
  ```
- It works, and the project's container worked before: it lost its GPU. GPUs given with `--gpus`
  are set up by NVIDIA's hook behind Docker's back, and with Docker's systemd cgroup driver a
  `systemctl daemon-reload` on the host (apt upgrades run one) takes them away from running
  containers ([NVIDIA's troubleshooting](https://github.com/NVIDIA/cloud-native-docs/blob/main/container-toolkit/troubleshooting.md)).
  `devbox restart` makes the container again with its GPU (Claude continues). To keep it from
  happening, switch Docker to the cgroupfs driver (`doctor` notes it while it's `systemd`).

*How do I switch Docker to the cgroupfs driver?* `exec-opts` goes at the **top level** of
`/etc/docker/daemon.json`, next to `runtimes`; inside the `nvidia` runtime (where it was put on the
first workstation) Docker ignores it:
```json
{
    "exec-opts": ["native.cgroupdriver=cgroupfs"],
    "runtimes": {
        "nvidia": { "args": [], "path": "nvidia-container-runtime" }
    }
}
```
Then `sudo systemctl restart docker` (the containers stop; `devbox up` in each project).
`docker info -f '{{.CgroupDriver}}'` then says `cgroupfs`.

*`--gpus 1` gave me the busy GPU.* A bare number is a *count*: `--gpus 1` is "one GPU", and Docker
takes the first, GPU 0. To pick one, name it: `--gpus device=3` (or `device=0,1`). `devbox doctor`
shows the result: `GPUS=…: host GPU 3 = cuda:0 in the containers`, and with the container running
`in <project>: cuda:0 = host GPU 3`. Inside, the GPUs are numbered from 0 again.

*Why did `devbox up --gpus …` change my other projects too?* `GPUS` is a machine setting: the flag
saves it in `~/.config/devbox/default.conf`, which every project reads. For one project only, put
`GPUS='device=3'` in that project's `.devbox.conf`; a project's value wins (and later `--gpus` in
that project changes it there).

*`doctor` says `GPU 1: … 100% busy; devbox: myproject`, but my project runs nothing.* The `devbox:`
part is which containers were *given* that GPU; the load and memory are everyone's, other users'
jobs included. `nvidia-smi` on the host shows whose processes they are.

*Which GPU should a long job use?* `devbox job --gpus device=N -- python train.py` runs it in its own
container with that GPU, apart from Claude's. Pick one `doctor` shows with free memory.

## Docker on the workstation

*`devbox mount` sits there, then asks for a password.* It needs root on the host: a bind mount into
`~/.devbox/mounts/<container>/` is a root operation, and the container has no capabilities to do it
itself. devbox says so before the one `sudo` call. sudo shows nothing while you type the password
(`Defaults pwfeedback` in `sudo visudo` shows asterisks); "sudo: a password is required" means it
read none. Check with `sudo true` alone: if that fails too, it's the machine's sudo, not devbox.
Without sudo, add the folder to `RO_MOUNTS`/`RW_MOUNTS` in `.devbox.conf` and `devbox restart` instead.

*`devbox: warning: no DIR (PACKAGE_CACHE): no package cache`* (doctor: `package cache DIR missing`).
The folder of `PACKAGE_CACHE` isn't there (its disk is away, or it was never made). Containers start
without it and downloads go to the usual places. `mkdir` it or bring the disk back, then `devbox restart`.

*`devbox: warning: no answer from pypi.org:443 in 3 s: working offline`* (doctor: `package cache: DIR; offline now`).
devbox builds nothing while the network is away: the image at hand stays, and containers install
offline (from the package cache when there is one, else from the tools' own caches in `~/.cache`). The probe is a plain TCP connect to `OFFLINE_PROBE` from the host, 3 seconds, no
proxy: `timeout 3 bash -c ': </dev/tcp/pypi.org/443' && echo answers` shows what it sees. When the
network is there after all (only through `https_proxy`, or pypi.org blocked, or slow), put
`OFFLINE=off`, or `OFFLINE_PROBE=HOST:PORT` that answers, in `~/.config/devbox/default.conf` (all
projects) or the project's `.devbox.conf`: `OFFLINE=off devbox ...` on the command line changes
nothing, the settings files are read over it. A container keeps the mode it was made with: `devbox
restart` once the network is back. *`offline, and no image in DIR/docker`*, *`offline, and no image
devbox-claude:latest`* and *`offline, and no Miniforge installer`*: that build or install was never
done (with the cache on); it needs the network once ([package-cache.md](package-cache.md)).

*`devbox: warning: offline: NAME starts without the network`* and *`NAME was made offline … devbox
restart now that the network is back`*. A container made offline has an empty firewall allowlist
(`devbox firewall: no DNS answer (offline?)` in `devbox logs`) and installs offline only. The first
`devbox up` or `restart` with the network makes it again (Claude continues); a running one isn't
interrupted, so `devbox up` only tells you. *`offline: IMAGE … stands in`*: a project's changed
`APT_PACKAGES` image can't be built offline, so its last one runs until the network is back
(*`… runs without PACKAGES`*: there was none, so the base image runs without them). `devbox
upgrade` then brings everything up to date at once.

*`devbox: warning: no PACKAGE_CACHE: IMAGE isn't kept for offline runs`* and *`devbox-conda: warning: no
writable package cache`*. The build or download worked, but there is no folder to keep it in, so an
offline run can't have it again. `PACKAGE_CACHE=DIR` in `~/.config/devbox/default.conf` keeps them
([package-cache.md](package-cache.md)); `devbox cache seed` copies what your containers already downloaded.

*`devbox: warning: devbox-claude:latest was built from older files than DIR has, and stays`* (doctor:
`… and the package cache keeps it`). With `PACKAGE_CACHE` the image comes from the cache first, so a
devbox update isn't built on `up`/`restart`: `devbox up --no-cache` (or `devbox upgrade`) builds it
and saves it to the cache. The same flag renews what installs take from the cache, such as a conda
channel index too old to have a new package ([package-cache.md](package-cache.md#the-cache-first---no-cache)).

*`devbox: warning: no DIR (RO_MOUNTS/RW_MOUNTS in .devbox.conf): not mounted`.* A folder of the
project's mounts isn't on this machine now (a disk that's away, a folder that moved). `devbox up`
and `attach` start Claude's container without it; `devbox doctor` shows `mount DIR missing`. Bring the
folder back and `devbox restart`, or take it out of `.devbox.conf`. A job or a service still stops on
it (`missing DIR`): a full run without its data is wasted. A folder typed as `--data DIR` or
`--rw DIR` must exist.

*`client version 1.52 is too new. Maximum supported API version is 1.41`.* The laptop's Docker is
newer than the workstation's can handle; upgrade the workstation's
([Docker versions](docker-versions.md)). A common cause: after an
Ubuntu upgrade, Docker's apt repository still names the old release (`focal` on 24.04), so apt never
offered a newer Docker. `devbox doctor` warns about both.

*Which Docker versions talk to each other?* Docker 29.0–29.2 clients don't go below API 1.44
(Docker 25); 29.3 and later go down to API 1.40 (Docker 19.03). So an old workstation can also be
reached by updating the laptop's Docker to 29.3+. `devbox doctor` shows the workstation's API version.

*`devbox: docker context … is ssh://…, another machine; devbox uses this machine's daemon`.* The
Docker CLI here talks to another machine's daemon (a `docker context use` for VS Code, or
`DOCKER_HOST`), which would look the bind mounts' paths up on its own disk (`bind source path does
not exist: ~/.devbox/mounts/…`). devbox runs its own docker commands with `DOCKER_CONTEXT=default`
instead; your shell's context stays. Run devbox on the machine whose daemon it should use.

*What happens to my containers when Docker is upgraded or restarted?* They stop; images, volumes,
`~/.claude` and devbox's settings stay. `devbox up` in the project starts it again (Claude continues),
and with it the Telegram daemon and the proxy.

*`OCI runtime exec failed: … failed to open /proc/PID/ns/ipc: No such file or directory`* (doctor:
`docker calls it running, but its processes are gone`). Docker still lists the container as running,
but its first process is gone, so no `docker exec` can enter it (`cannot exec in a stopped container`
is the same thing). Mostly the container is on its way out: it was stopped or killed, or its tmux
session ended, and a process in it is slow to die (a GPU or a network disk it holds), so Docker hasn't
recorded the exit yet. Rarely Docker missed the exit for good (docker or containerd restarted under
it). `devbox up`, `attach`, `sh` and `run` see this: they wait up to 20 s for Docker to record the
exit and start the container again, saying its exit code (137: killed, `out of memory` when it was
that; 143: stopped; 0: the tmux session ended); one Docker still calls running after that is made
again (Claude continues). When Docker can't remove it either, `sudo systemctl restart docker`, then
`devbox up`. Why it stopped: `devbox logs`, `docker events --since 24h --until 0s --filter
container=NAME --filter event=die --filter event=oom`, `journalctl -u docker --since -1h`.

*Do I need BuildKit or buildx?* No. The image builds with plain `docker build` on any Docker; where
buildx is installed (Docker 23+), Docker uses BuildKit by itself.

*`Unexpected error when forwarding signal: 'Operation not permitted'` in a container's log.* An
older devbox dropped `CAP_KILL`, so tini (root) couldn't pass `docker stop`'s signal to your
processes, which were then killed outright. A current devbox keeps it for the start-up only;
`devbox restart` (and `docker rm -f devbox-tg; devbox up` for the daemon) applies it.

*`devbox restart` says it builds the image first.* devbox's own files changed since the image was
built (after a `git pull` of devbox, say). It rebuilds; mostly cached, so it takes seconds.

## Approvals

*`rm` (or another ask-rule command) still asks in a container with `APPROVALS=allow`, and
`.devbox/logs/approvals.log` gets no new lines.* devbox's `PermissionRequest` hook isn't loaded.
Containers made before this fix put it into `/etc/claude-code/managed-settings.json`, and once your
organization pushes remote managed settings (`~/.claude/remote-settings.json` exists) Claude Code
ignores that file. `devbox restart` rebuilds the image; Claude then gets the hook with
`--settings /etc/devbox/approvals.json`. Still asking: a `disableAllHooks` in the settings turns it off
(`devbox approvals` names the file).

## Shell

*`devbox attach` waits 30 s, then `no tmux session`; `devbox sh` fails too.* The container stops
on its own a few seconds after it starts. `devbox doctor` shows `stopped on its own with exit code N`
and its last lines (`devbox logs` for all). `ln: failed to create symbolic link '~/.local/share/fish':
Permission denied` came from a mount nested in your home (`RO_MOUNTS=(~/.local/share/x)`): Docker made
`~/.local/share` as root. A current image owns those folders before your shell starts: `devbox upgrade`.
With your shell's Docker context on another machine, a plain `docker logs <project>` says `No such
container`: devbox uses this machine's daemon, so use `docker --context default …`.

*The container is up, but Claude isn't running and Telegram is silent* (`devbox up`:
`runs without claude (started for sh, run or install)`). `devbox sh`, `run`, `install` and `ide sync`
start a stopped container without Claude / OpenCode, so a shell or a job doesn't start an agent
nobody asked for; window 0 of its tmux waits. `devbox attach` or `devbox up` starts the agent.
`devbox restart` keeps the container as it was: with the agent only if it ran before.

*`no such file or directory: ~/powerlevel10k/…` in the container's shell.* Only `DOTFILES` and what
their rc files `source` from `~` are mounted. A current devbox mounts the sourced folders and files
itself, read-only, except credentials and files that seem to set a secret; `devbox doctor` lists them.
A path built from a variable (`source $ZSH_CUSTOM/x`) still needs a `DOTFILES` entry.

*My conda env is active on the host; is it used in the container?* No. Your own conda is never
mounted or run. Role `ml` projects get their own conda, installed by the container into a Docker
volume ([Project env](env.md)); other roles use the image's Python.

## Android (role `android`)

*Gradle fails with `Failed to find target with hash string 'android-37'`, `Failed to install the
following SDK components`, or that the SDK folder is not writable.* The container mounts the host's
SDK (`ANDROID_SDK`, default `/usr/lib/android-sdk`) read-only, so AGP can't download what's missing.
Install the package the error names on the host, e.g. `sdkmanager "platforms;android-37"` or
`sdkmanager "build-tools;36.0.0"`; the container sees it at once. `devbox up` warns
`no Android SDK at …` when the folder is missing: install the SDK there or set `ANDROID_SDK` in
`.devbox.conf`, then `devbox restart`.

*The Gradle build stops with `Gradle build daemon disappeared unexpectedly`, `Killed` or exit code
137.* The kernel killed the Gradle daemon for memory. The daemon's heap (`org.gradle.jvmargs=-Xmx…` in
`gradle.properties`) plus the Kotlin daemon has to fit in the container's limit: with `-Xmx8192m`,
about 10 GB. devbox sets no limit unless `MEMORY` does (`devbox config | grep MEMORY`): raise it or
remove it in `.devbox.conf` and `devbox restart`, or lower `-Xmx`. `dmesg | grep -i oom` on the host
confirms it.

*Claude can't install the APK or check the UI on a phone.* The container has no USB device, no adb
connection and no emulator (no KVM, no display). Claude builds the APK and gives you
`adb install -r <path>` to run on the host; what only a device shows is marked "verify on a device".
JVM screenshot tests (Roborazzi, Paparazzi) do run in the container.
