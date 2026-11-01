# OpenCode instead of Claude Code (design, not built yet)
[OpenCode](https://github.com/sst/opencode) (MIT) is an open-source terminal coding agent that
talks to any provider itself: Anthropic with an API key, OpenAI, DeepSeek, Ollama, vLLM, any
OpenAI-compatible server. It could take Claude Code's place in a devbox container, behind a thin
**adapter layer** for the calls devbox makes.

Status: design only. OpenCode's config keys, server API and plugin events below are from its docs
as known in 2026. Each is *to verify* against the pinned version: they change between releases.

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
| `claude --dangerously-skip-permissions` | `opencode.json`: `"permission": {"edit": "allow", "bash": "allow", "webfetch": "allow"}` |
| `--append-system-prompt "$(cat devbox-rules.md)"` | `"instructions": ["/etc/devbox/CLAUDE.md"]` |
| `--mcp-config` (devbox-gh) | `"mcp": {"devbox-gh": {"type": "local", "command": ["devbox-gh-mcp", "bridge", SOCK]}}` |
| `--continue` / `--resume ID` | continue the last session (`--continue` / `-c`), or a session id |
| `CLAUDE.md` | `AGENTS.md` (and `CLAUDE.md` as a fallback, *to verify*) |
| `~/.claude`, `CLAUDE_HOME`, `/login`, `devbox login` | `~/.config/opencode` (config) and `~/.local/share/opencode` (auth, sessions): a per-container volume like `CLAUDE_HOME`; `opencode auth login` per provider, or keys in `ENV_FILE`; none for a local server |
| managed `PermissionRequest` hook (`devbox-approve`) | not needed with allow-all; "ask" rules could reach Telegram through permission events |
| hooks → `telegram_bridge.py` → status message | an OpenCode plugin (JS/TS, events: tool before/after, session idle, permission), or the server's event stream |
| transcript JSONL (context %, the last line) | the server API / OpenCode's storage |
| `npm install -g @anthropic-ai/claude-code` in the image | installed on first use into a volume, pinned and checksum-checked (one image for all stays) |

## The adapter layer
**1. Launch** (`AGENT=opencode`, see [agents.md](agents.md)): `lib/agents/opencode.sh` (host side)
and the container's `session.sh`:
- generate `opencode.json` in the container from devbox's settings: permissions, instructions,
  MCP servers, and the model (`LLM_MODEL` / provider);
- start `opencode` in tmux window 0, as `tg-claude.sh` does for Claude, with a restart loop for
  `/restart` and `/new`;
- also start `opencode serve` on `127.0.0.1` inside the container, for Telegram (only the
  container reaches it).

**2. Telegram: the "proxy".** Claude Code pushes chat messages into a session with
`notifications/claude/channel`. With OpenCode, our plugin delivers through the server API
instead:

| Telegram plugin today | With OpenCode |
|---|---|
| a message in → `notifications/claude/channel` (or typed into tmux when channels are refused) | POST the message to the session (`/session/:id/message`, *to verify*) |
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

## Hardest parts
1. **The delivery seam** in the Telegram plugin without growing the patch: a separate adapter
   file with a small interface (`deliver`, `onEvent`).
2. **API drift:** OpenCode's server API and plugin events change between versions. Pin the
   version, and add a smoke test that drives a real session (a prompt in, a reply out, a status
   event).
3. **State Claude Code gave us for free:** transcripts for context % and the last line, session
   ids for `/resume`. Everything comes from the API instead.
4. **Model quality:** with a local model, OpenCode inherits every weakness of that model's tool
   calls ([llm.md](llm.md)).
5. **Two agents to support:** every devbox feature then has a Claude path and an OpenCode path.
   Tests need both.

## Plan
1. `AGENT=opencode`: install into a volume, a generated `opencode.json`, launch in tmux, login;
   it works in the terminal and VS Code (one small PR).
2. Telegram through the server API and events (one PR).
3. `inspect`, `doctor`, `approvals`, docs and a smoke test (one PR).
