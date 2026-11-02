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

## Open source: agents and models
Claude Code is closed source and talks only to Anthropic. The question has two halves: an
open-source **agent** (the CLI loop that reads files, runs commands and calls tools), and
open-weight **models** behind it. Any open agent above can also use a hosted model; only the second
half keeps everything on the workstation.

**Open-source agents** (licenses *to verify*):

| Agent | License | Shape | Fit for devbox |
|---|---|---|---|
| Codex CLI | Apache-2.0 | terminal TUI + `exec` | good: MCP, `AGENTS.md`, bypass flag; best with OpenAI models, others through config |
| Gemini CLI | Apache-2.0 | terminal TUI + `-p` | good: MCP, `--yolo`; Gemini-first, other models through forks (Qwen Code) |
| Qwen Code | Apache-2.0 | a Gemini CLI fork for Qwen models / OpenAI-compatible APIs | good for local models, same shape as Gemini CLI |
| OpenCode | MIT | TUI + HTTP server API + `run` | very good: any provider (Anthropic, OpenAI, local OpenAI-compatible), MCP, `AGENTS.md`; the server API suits Telegram |
| Aider | Apache-2.0 | terminal chat, git-first | fair: any model through litellm, auto-commits; weak MCP and tool use, no events |
| Goose | Apache-2.0 | CLI sessions + recipes | good: MCP-native, any provider |
| OpenHands | MIT | agent server + web UI + headless CLI; runs its own sandbox containers | poor here: it wants a docker socket (an invariant forbids it), or its own runtime outside devbox |
| Cline / Roo Code / Kilo Code | Apache-2.0 | VS Code extensions (Cline also has a CLI) | already possible: they run in the attached VS Code window, inside the container, with devbox's sandbox and network; no Telegram |
| Continue | Apache-2.0 | VS Code/JetBrains extension + CLI | same as Cline |
| Crush (Charm) | source-available (FSL, *to verify*) | terminal TUI | fair: any provider, MCP; licensing to check |

**Local models on the workstation's GPUs.** devbox already runs GPU jobs, so a model server can
be one more devbox service, next to `devbox-proxy` and `devbox-tg`:
- **Server:** vLLM, SGLang, llama.cpp `server` or Ollama, giving an OpenAI-compatible
  `/v1/chat/completions` with tool calling. It runs in a `devbox-llm` container on `devbox-net`
  with `--gpus` and the weights in a volume.
- **Agents** point at `http://devbox-llm:8000/v1` (OpenCode, Codex, Qwen Code, Goose, Aider,
  Cline, Continue all take a base URL). With `FIREWALL=proxy`, that's the only host a project's
  container needs: no code, data or prompts leave the machine. This lifts the README's rule that
  patient data must be anonymised before Claude reads it, as far as the model is concerned (still
  check the agent's telemetry and turn it off).
- **Models** suited to agentic coding with tool calls (sizes and VRAM *to verify* at the time):
  - Qwen3-Coder (the 30B-A3B MoE fits one 48 GB GPU quantised; larger ones need several);
  - gpt-oss-20b/120b;
  - DeepSeek-V3.x / GLM-4.x and Kimi-K2 (large, many GPUs);
  - Devstral (small, Mistral).
  
  A workstation with several 24 GB GPUs (four RTX 4090-class: 96 GB, split with vLLM's
  `--tensor-parallel-size`) runs the 20–35B class. The largest ones belong
  on a server.
- **Trade-off:** today's open models are behind Claude on long agentic tasks (multi-file refactors,
  long tool chains), and a GPU serving the model isn't free for training. Good uses: work on
  sensitive data, offline work, and cheap bulk jobs (docstrings, test scaffolds, data-cleaning
  scripts).

**What devbox would add for it:**
- `LLM=local` with `LLM_MODEL=…`: `devbox llm up|down|status|logs` manages the server container
  (weights pulled once into a `devbox-llm-<you>` volume; Hugging Face on the allowlist only for that
  pull).
- The agent adapters get `agent_model local`: the base URL, the model name and no API key.
- `devbox doctor` checks GPU memory and that the server answers. `devbox inspect` shows which
  model the agent talks to.
- `devbox job` stays as it is: a full run can use the same local server (`--gpus` permitting).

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

**OpenCode in detail:** [opencode.md](opencode.md), the adapter layer (launch, Telegram through its
server API). **Building our own:** [own-agent.md](own-agent.md).

**Claude Code itself with another model:** see [llm.md](llm.md) (`LLM_URL`): Claude Code
talks to any Anthropic-compatible endpoint, such as LiteLLM in front of a local vLLM.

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
5. **Local models:** `devbox-llm` (vLLM or llama.cpp) on `devbox-net`, and `LLM=local` for the
   adapters: an open agent with an open model, with nothing leaving the workstation.

## Open questions
- Is a fully local setup (open agent + open model on the GPUs) wanted for sensitive data, and on
  which GPUs (shared with training)?
- Which agent matters first: Codex, Gemini, or OpenCode with Anthropic models?
- Install agents into a volume (proposed), or a second image tag per agent?
- Is Telegram needed for the other agents from the start, or only the terminal and VS Code first?
- Do company policies allow the other providers' logins and domains on the workstation?
