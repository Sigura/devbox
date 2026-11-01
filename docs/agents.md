# Other coding agents instead of Claude Code (research, not built yet)
Could a project's container run another agent CLI, with the same sandbox, Telegram, approvals and
devbox-gh? Short answer: the sandbox carries over to any agent as it is. Most of the rest is
tied to Claude Code and needs an adapter per agent.

Status: research and design only. The agents' flags, files and features below are from their docs
and repos as known in 2026. Each is marked *to verify* where the design depends on it; agent CLIs
change monthly.

## Where devbox depends on Claude Code today
| Area | Today | Agent-neutral? |
|---|---|---|
| Sandbox | container, uid, mounts, firewall/proxy, no `~/.ssh`/push credentials, read-only `.git/hooks` | **yes**: any CLI runs inside it |
| Install | `npm install -g @anthropic-ai/claude-code` in the Dockerfile (`CLAUDE_VERSION`) | no |
| Launch | `session.sh` → `tg-claude.sh` → `claude --channels … --dangerously-skip-permissions --continue --append-system-prompt … --mcp-config …` in tmux | no: flags differ |
| Home and login | `~/.claude` mounts, `CLAUDE_HOME`, `.claude.json` trust/onboarding, `devbox login` (`claude setup-token`) | no |
| Rules | `devbox-rules.md` appended to the system prompt; the project's `CLAUDE.md` | partly: most others read `AGENTS.md` |
| Approvals | managed settings with a `PermissionRequest` hook (`devbox-approve`); `devbox approvals`/`inspect` read Claude's settings | no |
| Telegram in | Claude Code *channels* (`notifications/claude/channel`) | no: no other agent has it. The **typed prompts** fallback (bracketed paste into the tmux pane) works for any TUI |
| Telegram status | hooks → `telegram_bridge.py` → plugin; transcript for context % and the last line | no: needs each agent's events |
| devbox-gh | an MCP stdio server | **yes** for agents that are MCP clients |
| Network | `api.anthropic.com`, `claude.ai`, … in `allowlist.txt` | per agent |

## The candidates
| | OpenAI Codex CLI | Gemini CLI | OpenCode | Aider | Goose |
|---|---|---|---|---|---|
| Source | `openai/codex`, open source (Rust) | `google-gemini/gemini-cli`, open source (Node) | `sst/opencode`, open source | `Aider-AI/aider`, open source (Python) | `block/goose`, open source (Rust) |
| Models | OpenAI (ChatGPT login or API key); other providers via config | Gemini (Google login or API key) | any: Anthropic, OpenAI, Gemini, local… | any (litellm) | any |
| Rules file | `AGENTS.md` | `GEMINI.md`; `contextFileName` can list `AGENTS.md` | `AGENTS.md` | `CONVENTIONS.md` via `--read` | `.goosehints` / `AGENTS.md` |
| No-prompt mode | `--dangerously-bypass-approvals-and-sandbox`, or `approval_policy = "never"` + `sandbox_mode` | `--yolo` | permissions in config (`allow`) | `--yes-always` | auto mode |
| Own sandbox | Landlock/seccomp on Linux (off in our container: the container is the sandbox) | Docker/Podman/Seatbelt (off: no docker socket here) | none | none | none |
| MCP client | yes (`[mcp_servers]` in `config.toml`) | yes (`mcpServers` in `settings.json`) | yes | limited | yes (extensions are MCP) |
| Resume | `codex resume` / `--last` | `--resume`, `/chat` | sessions | chat history file | sessions |
| Events for a status | `notify` program (turn complete) | hooks (*to verify*) | plugins/events, and an **HTTP server** (`opencode serve`) with an event stream | none | — |
| Headless | `codex exec` | `gemini -p` | `opencode run`, server API | `--message` | `goose run` |

Also seen: Cursor's CLI (`cursor-agent`), Amp, Qwen Code (a Gemini CLI fork), Crush, Cline CLI.
They're less suited: closed source, a younger CLI, or the same shape as one above.

*To verify* for all of them: exact flags, the config keys for extra instructions, and the domains
their login and API use.

## How devbox could run them
**One setting:** `AGENT=claude|codex|gemini|opencode` (machine or project), default `claude`.
Everything Claude-specific goes behind a small **adapter** per agent, a bash file
(`lib/agents/<name>.sh`) with fixed functions:

| Function | Claude | Codex (example) |
|---|---|---|
| `agent_install` | npm package in the image | release binary (`gh-release.sh`, sha-checked) |
| `agent_home` | `~/.claude` + `CLAUDE_HOME` | `~/.codex` (`CODEX_HOME`), a per-container copy like `CLAUDE_HOME=devbox` |
| `agent_login` | `/login`, `devbox login` | `codex login` in the container; or `OPENAI_API_KEY` via `ENV_FILE` |
| `agent_cmd` | `claude --dangerously-skip-permissions --continue --append-system-prompt RULES --mcp-config …` | `codex --dangerously-bypass-approvals-and-sandbox resume --last` with `-c` overrides |
| `agent_rules` | `--append-system-prompt` | an extra instructions file, or a generated `AGENTS.md` layer (*to verify* the config key) |
| `agent_mcp` | `--mcp-config` file | `-c mcp_servers.devbox-gh.command=…` |
| `agent_domains` | anthropic list | `api.openai.com`, `auth.openai.com`, `chatgpt.com` (*to verify*) |
| `agent_events` | hooks → bridge | `notify` → a small script posting to the plugin's bridge |

**Install without breaking "one image for all":** installing every agent makes the image heavy.
Better, the way devbox's conda works: agents other than Claude are installed on first use into a
volume (`devbox-agents-<you>`, mounted read-only like conda), pinned and checksum-checked, and
updated by `devbox upgrade`.

**Approvals:** the container is the sandbox, so every agent runs in its "never ask" mode, as
Claude does with bypass today. What remains is each agent's own guard. `devbox-approve` stays
Claude-only; for the others, `APPROVALS` maps to their policy (`never` ≈ allow; `on-request` ≈
ask). `devbox approvals`/`inspect` report per agent.

**Telegram without channels:**
- **In:** typed prompts. This already exists for accounts whose org blocks channels: the plugin
  pastes the message into the agent's tmux pane. It works for any TUI; only the
  `<channel …>` wrapper text and the reply instruction need wording the agent understands.
- **Out:** the agent needs a way to send. Give it the **Telegram plugin as a plain MCP server**:
  its `reply`/`react`/`edit_message` tools work without channels. Then the agent replies through
  tools, as Claude does.
  - The daemon and topic routing stay as they are.
  - The plugin process needs to start as the agent's MCP server instead of Claude's.
- **Status:** from the agent's events (Codex `notify`, OpenCode's event stream, Gemini hooks if
  present) into the same bridge port, or none at first ("typing…" only).
- **OpenCode** is the cleanest case: its server API takes prompts and streams events, so a small
  daemon adapter could drive it without tmux paste at all.

**Model choice inside OpenCode:** OpenCode can use Anthropic models too, with an API key. That
gives a second, open-source client for the same models, a useful fallback when Claude Code itself
changes or breaks.

## Recommended order
1. **Agent seam:** move the launch command, home and login of Claude behind `lib/agents/claude.sh`,
   with no behavior change (one PR).
2. **Codex** as the first second agent: closest feature set (MCP, `AGENTS.md`, resume, `notify`,
   a bypass flag). Install into a volume, its domains, and `devbox inspect` showing the agent
   (one or two PRs).
3. **Telegram for non-Claude agents:** typed prompts in, the plugin as an MCP server for replies,
   status from `notify` (one PR).
4. **OpenCode** through its server API, if a tmux-free path is wanted; Gemini CLI similar to Codex.

## Open questions
- Which agent matters first: Codex, Gemini, or OpenCode with Anthropic models?
- Install agents into a volume (proposed), or a second image tag per agent?
- Is Telegram needed for the other agents from the start, or only the terminal and VS Code first?
- Do company policies allow the other providers' logins and domains on the workstation?
