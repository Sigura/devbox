# OpenCode instead of Claude Code (`AGENT=opencode`)
[OpenCode](https://github.com/sst/opencode) (MIT) is an open-source terminal coding agent that
talks to any provider itself: Anthropic with an API key, OpenAI, DeepSeek, Ollama, vLLM, any
OpenAI-compatible server. A project's container can run it instead of Claude Code.

Status: **step 1 is built** (the agent in the terminal and VS Code); **Telegram isn't yet**. Config
keys and the server API below were checked against OpenCode's docs for 1.19.5, the version the image
pins. A real session with a model hasn't been tried by the tests.

## Use it
In `.devbox.conf` (or the machine's `default.conf`), then `devbox restart`:
```bash
AGENT=opencode
```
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
  default and would hang with nobody there; deny → those two refused; ask → OpenCode's defaults.
- `devbox-rules.md` as `instructions`, devbox-gh as an MCP server, update notices off.
- Logins and sessions in `~/.devbox/opencode/<container>` (`XDG_DATA_HOME`), kept across restarts.
  `devbox reset` leaves them.

Not there yet: Telegram (off, and `devbox up` says so), job notices to a topic, the 📋/💬 status,
`devbox approvals` (it reads Claude's settings). OpenCode also reads `~/.claude` (your `CLAUDE.md`,
skills); Claude's hooks don't run.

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
**1. Launch** (built): `opencode-config.sh` and a branch in `session.sh`. For Telegram it will also
need `opencode serve` on `127.0.0.1` inside the container (only the container reaches it), and a
restart loop for `/restart` and `/new`.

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
through tmux) or `opencode` (the server API). Keep that in its own file next to `ours.ts`, so the
patch of the official plugin stays minimal (an invariant).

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
2. Telegram through the server API and events (one PR): run `opencode serve` on `127.0.0.1` and
   `opencode attach` in tmux, so the plugin and the TUI share sessions.
3. `--agent` flag and a menu question, `devbox approvals`, a smoke test with a real session (one PR).
