# Scratch: our own terminal coding agent
Notes on what it would take to build a Claude-Code-style terminal agent ourselves, for any model:
a local DeepSeek, Ollama, vLLM, hosted APIs. These are rough notes for a decision, not a plan to
build now.

**First, build or fork?** Most of this exists as open source: OpenCode (MIT, any provider), Codex
CLI (Apache-2.0), Goose (Apache-2.0); see [agents.md](agents.md). Forking one and adding the devbox
and Telegram layer ([opencode.md](opencode.md)) takes weeks. Building to the same quality takes
months. Whichever way: don't copy Claude Code's code or system prompt. It's proprietary.

## Phases
1. **Model layer:**
   - one interface over Anthropic Messages, OpenAI chat/responses and Ollama;
   - streaming, retries and rate limits;
   - per-model token counting;
   - tool calls normalised across providers, with a JSON fallback for models without native tool
     calling.
2. **Agent loop and tools:**
   - read, write, **edit** (exact-string replace);
   - glob, grep;
   - bash (timeouts, background jobs, output caps);
   - web fetch, a todo list.
3. **Permissions:** allow / ask / deny rules per tool and command pattern, a plan mode (read
   only), an audit log. In devbox the container already is the sandbox.
4. **TUI:**
   - streaming markdown, diffs;
   - Esc to interrupt, typing while it works, slash commands, a status line;
   - pasting images and files.
   
   Candidates: Ink (React), Bubble Tea (Go), ratatui (Rust), Textual (Python).
5. **Context:**
   - project memory (`AGENTS.md`), `@file` mentions;
   - compaction that keeps the plan and current state;
   - prefix caching, tool-output caps.
6. **Sessions:** JSONL transcripts, resume / continue, a headless mode (`-p`, a JSON event
   stream).
7. **Extensibility:** an MCP client (stdio and HTTP), hooks, subagents, custom commands and skills,
   layered settings (user, project, local).
8. **Providers and "login":**
   - a provider registry and model picker;
   - keys in the OS keychain or the environment;
   - OAuth or device flow where a provider offers it;
   - none for local servers.
9. **Integrations:** an HTTP / event API from day one, so Telegram, Slack and VS Code drive
   sessions directly (no tmux typing, no channels), plus a devbox adapter.
10. **Evals:** a task suite from our own repos (a SWE-bench-style "fix this, tests must pass"), run
    for each model and each prompt or tool change.

## The hardest parts, rated
Rating: 🔴 high (risky, decides success), 🟠 medium (real work, known path), 🟡 low.

| Part | Rating | Why | How others solve it |
|---|---|---|---|
| Tool calls on open models | 🔴 | malformed JSON, wrong arguments, loops; this decides whether a local DeepSeek or Qwen feels usable | per-family parsers (vLLM's are a reference), repair-and-retry, prompts tuned per family |
| The edit tool | 🔴 | exact-match failures (whitespace, duplicate snippets, big files), stale reads, unsafe diff application | exact-string replace with uniqueness checks, read-before-edit tracking, a diff preview |
| Prompts and evals | 🔴 | the system prompt and tool descriptions are the real know-how; without evals quality drifts with every change | a task suite from our repos, run per model and per prompt change |
| Context management | 🟠 | summaries must keep the plan and current state; token counts differ per tokenizer; local windows are smaller | compaction with instructions, tool-output caps, subagents ([llm.md](llm.md)) |
| TUI polish | 🟠 | clean interrupts mid-stream, input while busy, resize and paste quirks, long outputs | a mature TUI library; the TUI as one client of an event API |
| Bash and long processes | 🟠 | background shells, timeouts, killing process trees, huge logs | process groups, output caps, background shell ids |
| MCP client and extensibility | 🟡 | well specified; the SDKs exist | the official MCP SDKs |
| Providers and login | 🟡 | API keys and local servers are easy | a provider registry; subscription logins (claude.ai, ChatGPT plans) generally can't be reused by third-party apps |

## What was investigated
- What Claude Code does as a terminal agent, from using it and from devbox's integration (flags,
  settings, hooks, MCP, channels, transcripts). Not from its source, which is closed:
  `@anthropic-ai/claude-code`'s LICENSE.md is Anthropic's legal agreements.
- The open-source agents that already cover most of the list: OpenCode, Codex CLI, Goose, Aider
  and Qwen Code ([agents.md](agents.md)).
- How open models behave behind an agent ([llm.md](llm.md)): tool-call reliability, context size,
  hardware.
- Not investigated: measured quality of open models on our own repos. That is the eval suite's
  first job.

## Effort, roughly
| Scope | One developer |
|---|---|
| MVP: the loop, about six tools, a simple TUI, OpenAI-compatible and Anthropic providers, sessions | 3–5 weeks |
| Good with local models: per-model tool-call handling, MCP, compaction, evals | several months |
| Fork of OpenCode with the devbox and Telegram adapter instead ([opencode.md](opencode.md)) | 2–4 weeks |

## If we build it anyway
- Language: Go or Rust for a single static binary (easy to put in a devbox volume), or TypeScript
  on Bun if we want to share code with the Telegram plugin.
- Start from the event API, not the TUI: the TUI is one client of it, Telegram another.
- Make the evals the first real feature after the loop works.
