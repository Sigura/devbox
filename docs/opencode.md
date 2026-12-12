# OpenCode instead of Claude Code (`AGENT=opencode`)
[OpenCode](https://github.com/sst/opencode) (MIT) is an open-source terminal coding agent that
talks to any provider itself: Anthropic with an API key, OpenAI, DeepSeek, Ollama, vLLM, any
OpenAI-compatible server. A project's container can run it instead of Claude Code.

Status: **step 1 is built** (the agent in the terminal and VS Code); **Telegram works through its server**
(messages, replies, the commands, the status message and approval buttons through OpenCode's
server, [below](#telegram-today)). Config
keys and the server API below were checked against OpenCode's docs for 1.19.5, the version the image
pins. A real session with a model hasn't been tried by the tests.

## Use it
In `.devbox.conf` (or the machine's `default.conf`), then `devbox restart`:
```bash
AGENT=opencode
```
Or one command: `devbox agent opencode` restarts the container with OpenCode until it is made again,
`devbox agent claude` goes back, and `--keep` saves `AGENT` in `.devbox.conf` (`agent claude --keep` also
removes `LLM_PROVIDER` there). With `-s NAME` only that session changes, so Claude Code and OpenCode
can work on one project side by side: `devbox -s oc agent opencode`.
Then `devbox attach`: OpenCode in tmux as usual. `devbox sh` and VS Code work the same. Pick the model:
- **A provider:** `opencode auth login` in `devbox sh`, or its key in `ENV_FILE`, and
  `LLM_MODEL=anthropic/<model>` (`provider/model`). Other providers' API hosts go in
  `ALLOW_DOMAINS`.
- **Your own server:** `LLM_URL=http://host.docker.internal:8000/v1` and `LLM_MODEL=<its name>`. With
  OpenCode, `LLM_URL` is an **OpenAI-compatible** endpoint (vLLM directly, no LiteLLM; see
  [llm.md](llm.md) for Claude Code, which needs the Anthropic format). A key, if any: `LLM_API_KEY`
  in `ENV_FILE`. The firewall opens that one address and port, as for Claude.

What devbox sets up: `opencode-config.sh` generates the config at start, passed as
`OPENCODE_CONFIG_CONTENT`, which wins over a project's `opencode.json`:
- `APPROVALS` allow → everything allowed, including `external_directory` and `doom_loop`, which ask by
  default and would hang with nobody there; deny → those two refused (outside the project, but for
  skills in `~/.claude/skills`, `/tmp/opencode` and OpenCode's tool output); ask (`APPROVALS=ask`, or
  `auto` without bypass, e.g. `FIREWALL=0`) → OpenCode's defaults, and commands (`bash`) and
  `webfetch` ask, as Claude's acceptEdits does.
- A project's own permission rules (its `opencode.json`, `LLM_CONFIG_DIR`) still apply: OpenCode's last
  matching rule wins, so devbox's `"*"` goes first, in a base config (`OPENCODE_CONFIG`, which loads
  before the project's) as well as in the main one. A project's `"bash": {"rm *": "deny"}` refuses
  `rm` under allow too.
- `devbox-rules.md` as `instructions`, devbox-gh as an MCP server.
- Update notices off: the image sets `OPENCODE_DISABLE_AUTOUPDATE=1`. `autoupdate: false` in the generated
  config is not enough: the update check reads only the global config (`~/.config/opencode`).
- Logins and sessions in `~/.devbox/opencode/<container>` (`XDG_DATA_HOME`), kept across restarts.
  A restart opens the folder's latest session by its id (`--session`), read from OpenCode's database
  beforehand: OpenCode 1.19.5's own `--continue` opens the oldest one on its first start after the
  folder's first commit, when it moves the sessions to the new project, all with the same update time.
  `devbox reset` leaves them.

## This machine's models for any project (`LLM_PROVIDER`)
Model servers that one project runs (llama.cpp, vLLM: OpenAI-compatible) can serve OpenCode in every
other project's container. They are declared once per machine, in a provider file.

**1. Run the servers as services** of the project that owns them, so its `devbox restart` doesn't
stop them:
```bash
devbox serve coder --port 8086 --shared --gpus all -- scripts/llm-serve.sh qwen-coder
devbox serve big --port 8080 --shared --gpus all -- bash -c 'scripts/warm-cache.sh big && exec scripts/llm-serve.sh big'
```
- `--shared` publishes the port on `127.0.0.1` and on the gateway addresses of Docker's bridge and
  of `devbox-net`, where other containers reach this machine. Never on `0.0.0.0`: nothing outside
  the machine gets in.
- The server must listen on `0.0.0.0` inside its container.
- Anything to do before the server starts (warming the page cache) goes in front of `exec` in the
  command. Docker runs it again on each restart, also after a reboot.
- A service in front of the others (a router) gets `--llm NAME`: it then reaches the provider's
  servers at `llm-local` too, and only those ports. Without it a service has no `llm-local`, and
  `127.0.0.1` in it is the service itself.
- A service gets the project's `MEMORY` and `CPUS` limits. Leave them unset for a model that lives
  in the page cache.

**2. The provider file**, `~/.config/devbox/llm/NAME.conf`. It holds paths to the keys, not the keys:
```bash
LLM_SERVERS=(   # ID URL [key=FILE] [ctx=TOKENS out=TOKENS]; ID is the model name the server answers to
  "qwen-coder http://llm-local:8086/v1 key=~/llm/secrets/qwen-coder.key ctx=65536  out=16384"
  "qwen-fast  http://llm-local:8085/v1 key=~/llm/secrets/qwen-fast.key  ctx=65536  out=16384"
  "big        http://llm-local:8080/v1 key=~/llm/secrets/big.key        ctx=131072 out=32768"
)
LLM_MODEL=qwen-coder            # OpenCode's default model
LLM_SMALL_MODEL=qwen-fast       # titles, summaries; default LLM_MODEL
LLM_AGENTS=(deep=big)           # a primary agent "deep" on that model (Tab switches agents)
LLM_CONFIG_DIR=~/llm/opencode   # optional: OpenCode agents, commands and opencode.json for these containers
LLM_TOOLS_DIR=~/llm/tools       # optional: commands on PATH in these containers
```
- `llm-local` is this machine as a container sees it: the gateway of the container's network. Another
  machine's server goes by its host name (`http://gpu-box:8000/v1`).
- `ctx` and `out` (the context window and the longest reply, in tokens) go together.
- `LLM_CONFIG_DIR` is mounted read-only at its own path and is OpenCode's config folder there
  (`OPENCODE_CONFIG_DIR`): `agent/NAME.md`, `command/NAME.md`, `opencode.json`, and an `AGENTS.md`
  there is loaded as instructions in every project. An agent runs on a
  server of the provider with `model: ID/ID` in its front matter, the ID twice:
  ```markdown
  ---
  description: Reviews a diff
  mode: subagent
  model: big/big
  ---
  You review code changes…
  ```
  devbox's own config is merged over the folder's `opencode.json` key by key: its `permission`
  entries, `mcp.devbox-gh`, `model` and the servers win; keys devbox doesn't set (another MCP server, a
  permission for one tool, which then also takes effect over devbox's `"*"`) stay, and the folder's `instructions` list is merged with devbox's, not
  replaced (the folder's `AGENTS.md` and both checked with OpenCode 1.19.5 against a fake model). A
  project whose `ENV_FILE` sets `OPENCODE_CONFIG_DIR` itself is refused: OpenCode reads one such folder.
- `LLM_TOOLS_DIR` is mounted read-only at its own path and is last on `PATH`, for the agent and every
  shell (`devbox sh`, tmux, VS Code).
- Tools find the servers in the environment: `LLM_SERVER_<ID>_URL` and, with a key,
  `LLM_SERVER_<ID>_KEY`, the **path** of the key file (`curl -H "Authorization: Bearer $(cat "$LLM_SERVER_BIG_KEY")"`).
  `<ID>` is the server's ID in capitals with `_` for every other character (`qwen-coder` →
  `LLM_SERVER_QWEN_CODER_URL`); two IDs that give the same name are refused. A `devbox serve --llm NAME`
  service gets these variables too (not the two folders).
- A **hosted API** (`https://` on port 443 at an internet name) is let through by name, like
  `ALLOW_DOMAINS`, not pinned to the address it had at start; `devbox llm` and `doctor` ask it for
  `/models` with the key instead of `/health`. Local and hosted models in one file switch in OpenCode
  without a restart (`/models`, or Tab between the agents):
  ```bash
  LLM_SERVERS=(
    "deepseek-local http://llm-local:8080/v1 key=~/llm/secrets/local.key ctx=131072 out=16384"
    "deepseek-chat  https://api.deepseek.com/v1 key=~/llm/secrets/deepseek.key ctx=65536 out=8192"
  )
  LLM_MODEL=deepseek-local
  LLM_AGENTS=(remote=deepseek-chat)
  ```
  The ID is the name the server answers to, so the local server gets its own (vLLM's
  `--served-model-name deepseek-local`).

**3. Attach it to a project**, in the project's folder:

| Command | What |
|---|---|
| `devbox llm use NAME` | restarts the container with OpenCode on the provider's models, until the container is made again |
| `devbox llm use --keep NAME` | also saves `LLM_PROVIDER=NAME` in the project's `.devbox.conf` |
| `devbox llm off` | removes it and restarts: back to the project's other settings (Claude Code by default; it names an `AGENT=opencode` that keeps OpenCode) |
| `devbox llm` | the providers of this machine, each server with whether its `/health` answers (a hosted API's `/models`), their folders, and the running containers using them |

`LLM_PROVIDER` means `AGENT=opencode`. A project can set its own `LLM_MODEL`, `LLM_SMALL_MODEL` and
`LLM_AGENTS` in `.devbox.conf`; they win over the provider file's. It can't be combined with `LLM_URL`.

What devbox does at start:
- **Config:** one OpenCode provider per server, named as its model (`qwen-coder/qwen-coder`), with
  the limits, `model`, `small_model` and the agents.
- **Keys:** each key file is mounted read-only at its own path, and the config reads it from there
  (`{file:…}`). The keys are never in the environment, the project's files or `docker inspect`. The
  agent in the container can read them, as it can any secret it uses.
- **Network:** `llm-local` is pinned to the gateway (`--add-host`), and the firewall lets through only
  the declared addresses and ports, in both `FIREWALL` modes.

`devbox llm` and `devbox doctor` also show both folders: the agents and commands of the config folder,
the commands of the tools folder. A folder that is missing fails the check for the provider this
project uses (`devbox up` stops on it).

`devbox doctor` shows each model of every provider. One that doesn't answer fails the check only for
the provider this project uses. Then:
- is its service running? `devbox serve ls` in the project that owns it (a model may still be warming);
- was it started with `--shared`? Without it the port is on `127.0.0.1` only, which containers can't reach;
- a host firewall (ufw) may block containers from the gateway address: allow the ports from Docker's networks.

Checked on a real machine (2026-11-16, OpenCode 1.19.5): the route from a container to a `--shared`
port, with a project's OpenCode reaching another project's llama-server services through `LLM_PROVIDER`.
Not checked yet: that OpenCode drops the key file's last newline.

### Checks by the harness (`OPENCODE_GATE`, `LLM_REVIEWER`)

devbox's OpenCode plugin (`opencode-gate.js`, on by default) does what Claude's hooks do for Claude:
- after each `edit` or `write`, or `apply_patch` (OpenCode's edit tool for `gpt-` models): a syntax check of
  each file (`bash -n` and `shellcheck -S error`, Python's compiler, JSON except the files whose tools allow
  comments: `tsconfig*.json`, `jsconfig*.json`, `devcontainer.json`, `.vscode/*.json`, `.eslintrc.json`,
  `.babelrc.json`). A failure is appended to the tool's result, so the model sees it in its next step;
- when a turn ends with files edited: the project's `scripts/check.sh`, if it has one (5 min at most). A
  failure goes back to the model as a message, at most twice per message of yours;
- then, with `LLM_REVIEWER=ID` (a server of the provider, or of the project's `.devbox.conf`): that model gets
  your messages and the diff (`git diff HEAD` and new files), nothing else, in a session of its own, and
  answers `OK` or `path:line: problem -> fix` lines. Findings go back to the coder, which fixes those it agrees
  with; at most twice per message of yours.

Why the harness and not instructions: in llm_coder's measurements on local models, the compile gate added the
most for the least time, a second look by another model was the one practice clearly ahead of a model alone,
and a model told to run a review after each change stopped doing it in a long session. `OPENCODE_GATE=off`
turns the plugin off (and with it the review). The idle checks need OpenCode's server running on: the TUI and
`opencode serve` keep it; `opencode run` exits when the turn ends, before them.

What a session shows: a syntax error is in the edit tool's result; a `check.sh` failure arrives as a message in
your session, its output included, and the model answers it like one of yours; the reviewer's findings arrive
as a message that starts `An independent reviewer (another model, given only the task and the diff) reports:`,
and the reviewer's own session, `devbox review`, is a child of yours (`/sessions` lists it). A reviewer that
answers `OK` shows nothing. After the second failed fix round the session gets the note `devbox gate:
scripts/check.sh still fails after 2 fix rounds; left to you.` and the gate waits for your next message.
Nothing of this runs for a turn that edited no file. Settings, in the provider file or the project's
`.devbox.conf` (the project's `LLM_REVIEWER` wins):
```bash
LLM_REVIEWER=qwen-coder   # a server ID of the provider; empty: no review (default)
OPENCODE_GATE=off         # no plugin at all; default on
```

Not there yet: job notices to a topic, the 📋/💬 status, `devbox approvals` (it reads Claude's
settings). OpenCode also reads `~/.claude` (skills); Claude's hooks don't run. Your `~/.claude/CLAUDE.md`
and the project's `CLAUDE.md` are named in the config's `instructions` beside devbox's rules, so they
load also where an `AGENTS.md` exists (OpenCode 1.x by itself reads a `CLAUDE.md` only without one).

### Telegram today
With Telegram set up (`devbox tg check`), an OpenCode container gets its topic like a Claude one:
- `devbox up` starts the daemon and names the plugin's folder (`DEVBOX_TG_PLUGIN`); the generated
  config starts the plugin's server as the MCP server `telegram`, so OpenCode has `reply`, `react`
  and `edit_message`.
- OpenCode has no channels. `session.sh` runs its TUI as `opencode --port 4096`, which serves its
  HTTP API on `127.0.0.1` of the container, and names the address in `DEVBOX_OPENCODE_URL`. The
  plugin's server finds `opencode` as its parent and posts each message to the session
  (`/session/:id/prompt_async`), after moving the TUI to it (`/tui/select-session`), so the terminal
  shows the same conversation. A line in the rules tells the model to answer such a prompt with
  the reply tool.
- Which session: the API doesn't say which one the TUI shows. The plugin keeps its own: the one
  given by `devbox up --resume`/`--continue`, else a new one at the first message (messages are
  delivered one at a time, so two quick ones share it). A prompt typed in a session at the terminal,
  or a session created there, takes over. The status message follows that session only: another one
  still working after `/new` or `/resume` doesn't end or count in the turn. Permission requests and
  questions come from any session.
- The event stream: a heartbeat comes every 10 s, so after 30 s of silence it is opened again. On
  each (re)connect the requests still pending (`/permission`, `/question`) are fetched, and a turn
  whose session went idle meanwhile ends. OpenCode's own text in the user's place (the "continue"
  after compacting) isn't taken for someone typing at the terminal.
- The commands are calls of the API:

  | Command | With OpenCode |
  |---|---|
  | `/restart`, `/new`, `/clear` | a new session, shown in the TUI (`/restart continue` has nothing to restart) |
  | `/resume` | the project's recent sessions as buttons; one tap switches to it |
  | `/compact` | the session's summary (`/session/:id/summarize`); it takes no instructions |
  | `/model NAME` | the model for messages sent from Telegram (`provider/model`, or the model's name when one provider has it); the TUI keeps its own choice. Without a match it lists the names |
  | `/cost`, `/context` | the session's cost and tokens, and the context % from the model's limit |
  | `/mcp` | each MCP server's state, after one try to connect those that failed |
- The status message, the turn's summary and the change list come from the server's event stream
  (`/event`), read as Claude's hook events: a tool part running or ended, a prompt, the session idle
  again as the turn's end, a session error as a notice. Subagents' tools count; the chat's own
  tools don't.
- Approval buttons, for `APPROVALS=ask` (with `allow`, the default in bypass mode, OpenCode asks
  nothing): a permission request of OpenCode's (`permission.asked`) comes to the chat with what it
  is for and Allow / Deny, plus Always when OpenCode offers a pattern. The answer goes to
  `/permission/:id/reply`; one given in the terminal marks the message too.
- Questions: OpenCode's question tool (`question.asked`) comes to the chat like Claude's
  AskUserQuestion, with a button per option, Other for typed text and Submit for multiple choice. The
  answers go to `/question/:id/reply`; one given in the terminal marks the message too. Unlike
  Claude's (25 minutes, the hook's limit), the buttons stay until the question is answered: OpenCode
  waits for it as long as it takes. One handed to the terminal keeps its options in the message.
- Missing: the context % in the summary and the context warning (`/context` has it).
- When the TUI exits, Enter in its window starts it again on the port (`--continue`). Only that one
  gets `DEVBOX_OPENCODE_URL`.
- Without the server (an `opencode` started by hand, in another tmux window or `devbox sh`, without `DEVBOX_OPENCODE_URL`),
  messages are typed into its tmux pane as for Claude when channels are refused
  ([typed prompts](../telegram/README.md#channels-blocked-typed-prompts)); `/new` and `/compact`
  are typed too, and the other commands answer that they aren't supported.

Checked with OpenCode 1.19.5 in a container: MCP servers inherit its environment, its process is
named `opencode`, `opencode --port` serves the API beside the TUI, and a message posted to a session
shows in the TUI once it is moved there; a turn with a tool call gave the status message and the
summary, and with `"bash": "ask"` the request came with buttons and Allow let the tool run. Not checked yet: a whole exchange with a real bot.

## Why
- **Open source, any model:** a local model needs no gateway (compare [llm.md](llm.md), where
  Claude Code needs LiteLLM in front of an OpenAI-compatible server).
- **A server API:** `opencode serve` takes prompts and streams events over HTTP. Telegram (or
  Slack) can drive a session directly instead of Claude Code's *channels*, which only Claude Code
  has.
- **No vendor terms** on the client itself (the model provider's terms still apply).

## What devbox calls today, and the OpenCode side
| devbox today (Claude Code) | OpenCode equivalent |
|---|---|
| `claude --dangerously-skip-permissions` | `opencode.json`: `"permission": {"*": "allow", "external_directory": "allow", "doom_loop": "allow"}` |
| `--append-system-prompt "$(cat devbox-rules.md)"` | `"instructions": ["/etc/devbox/CLAUDE.md"]` |
| `--mcp-config` (devbox-gh) | `"mcp": {"devbox-gh": {"type": "local", "command": ["devbox-gh-mcp", "bridge", SOCK]}}` |
| `--continue` / `--resume ID` | `--continue`, `--session ID` |
| `CLAUDE.md` | `AGENTS.md` (and `CLAUDE.md` as a fallback, *to verify*) |
| `~/.claude`, `CLAUDE_HOME`, `/login`, `devbox login` | `~/.config/opencode` (config) and `~/.local/share/opencode` (auth, sessions): a per-container volume like `CLAUDE_HOME`; `opencode auth login` per provider, or keys in `ENV_FILE`; none for a local server |
| managed `PermissionRequest` hook (`devbox-approve`) | not needed with allow-all; "ask" rules could reach Telegram through permission events |
| hooks → `telegram_bridge.py` → status message | an OpenCode plugin (JS/TS, events: tool before/after, session idle, permission), or the server's event stream |
| transcript JSONL (context %, the last line) | the server API / OpenCode's storage |
| `npm install -g @anthropic-ai/claude-code` in the image | `opencode-ai` in the same image, pinned (`OPENCODE_VERSION`) |

## The adapter layer
**1. Launch** (built): `opencode-config.sh` and a branch in `session.sh`, which runs the TUI with
its server (`opencode --port 4096`, on `127.0.0.1` inside the container: only the container reaches it).

**2. Telegram: the "proxy".** Claude Code pushes chat messages into a session with
`notifications/claude/channel`. With OpenCode, our plugin delivers through the server API
instead:

| Telegram plugin today | With OpenCode |
|---|---|
| a message in → `notifications/claude/channel` (or typed into tmux when channels are refused) | POST the message to the session (`/session/:id/prompt_async`) |
| `reply` / `react` / `edit_message` tools | unchanged: OpenCode starts the plugin as an ordinary MCP server |
| status message from Claude hooks | from the server's event stream: tool started/finished, session idle |
| permission relay (`claude/channel/permission`) | permission events → the same Allow / Deny buttons → the API's permission answer |
| `/new`, `/resume`, `/compact`, `/model` | API calls: new session, switch session, summarise, set model |
| context %, last line | session info from the API |

The plugin code splits along one seam, **delivery**: `channel` (Claude Code), `typed` (any TUI
through tmux) or `opencode` (the server API). That one is in its own file, `opencode.ts`, which
`chat-core.ts` calls: `ours.ts`, the patch of the official plugin, has nothing of it (an invariant).
Built: delivery, the commands, and the status message and the permission relay from the event stream.

**3. devbox commands:**
- `devbox inspect` reads `opencode.json`: instructions, MCP servers, model, permissions.
- `devbox doctor` checks the OpenCode version, the server and the provider login.
- `devbox approvals` reports "allow-all by config".

## Hardest parts, rated
Rating: 🔴 high (risky, decides success), 🟠 medium (real work, known path), 🟡 low.

| Part | Rating | Why | Mitigation |
|---|---|---|---|
| Telegram delivery seam | 🔴 | the plugin is written around Claude's channels; a third delivery path can bloat the patch of the official plugin | a separate adapter file with a small interface (`deliver`, `onEvent`); `ours.ts` only picks it |
| OpenCode API and plugin drift | 🔴 | its server API and plugin events change between releases; Telegram breaks silently | pin the version; a smoke test that drives a real session (a prompt in, a reply out, a status event) |
| Model quality with local models | 🔴 | OpenCode inherits every tool-call weakness of the model behind it | pick 30B+ coding models with good tool parsers ([llm.md](llm.md)); keep Anthropic as an option per project |
| Session state | 🟠 | context %, the last line and `/resume` read Claude's transcripts today | take them from OpenCode's API (session info, messages) |
| Permissions and approvals | 🟠 | no managed hook like Claude's; "ask" would have to come through events | allow-all by config (the container is the sandbox); later, permission events → Telegram buttons |
| Login and homes | 🟠 | provider logins and sessions live under `~/.local/share/opencode`; they must not mix between containers | a per-container volume, like `CLAUDE_HOME=container`; keys through `ENV_FILE` |
| Two agents in devbox | 🟠 | every feature gets a Claude path and an OpenCode path | an agent seam (`lib/agents/*.sh`) and tests per agent |
| Launch and config | 🟡 | generating `opencode.json` and starting it in tmux is straightforward | generated at start from devbox settings |
| Install | 🟡 | an npm package with a platform binary | in the image, pinned |

## What was investigated
- **devbox's coupling to Claude Code**, from the code:
  - `Dockerfile` (the npm install);
  - `session.sh` and `tg-claude.sh` (launch flags, rules, `--mcp-config`);
  - `lib/box.sh` (Claude home, login, managed settings, approvals);
  - `telegram/scripts/telegram-patch/ours.ts` (channels, permission relay, hooks, transcripts);
  - `allowlist.txt` (Anthropic domains).
- **OpenCode**, from its documentation as known in 2026: provider support including OpenAI-compatible
  and Ollama, `opencode.json` (permissions, instructions, MCP servers), `opencode serve` with a
  session API and an event stream, JS/TS plugins with tool and session events, `AGENTS.md`, and the
  MIT licence. Not checked against a pinned release yet: the first PR starts with that.
- **Checked for 1.19.5:** config sources and precedence, permissions, MCP, CLI flags, server endpoints;
  `opencode attach URL` connects a TUI to a running backend (the path for Telegram).
- **Not investigated yet:** whether `--continue` is fine with no session yet; its telemetry (for
  local setups).

## Plan
1. Done: `AGENT=opencode`, config, launch, login, `inspect`, `doctor`.
2. Telegram through the server API:
   - a. Done: messages go to the session through the API of `opencode --port`, and `/restart`,
     `/new`, `/resume`, `/compact`, `/model`, `/cost`, `/context` and `/mcp` are calls of it.
   - b. Feature request, for Claude Code and OpenCode alike: a restart with a handoff. The agent writes
     a handoff prompt (state, decisions, next steps), the session restarts fresh and gets that prompt
     as its first message. Asked for with a command or a button on the context warning. Its place is
     `chat-core.ts`, beside `restart` and the context warning: it needs the restart file and typed
     prompts, nothing of Telegram's.
   - c. Done: the status message from the server's event stream (tool started and finished,
     session idle), and permission events as the Allow / Deny buttons.
3. `--agent` flag and a menu question, `devbox approvals`, a smoke test with a real session (one PR).
4. OpenCode 2.0: what changed against the pinned 1.19.5 (config, TUI commands, server API, plugin
   events), and the steps to support it.
