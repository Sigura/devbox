# Another model behind Claude Code (`LLM_URL`)
Claude Code in a devbox container can use a model other than Anthropic's: an open model on your GPUs
or a server, or another provider's API. devbox passes the endpoint to Claude and opens the firewall
for it. Everything else stays the same: the sandbox, Telegram, approvals, devbox-gh.

For OpenCode instead of Claude Code, model servers of this machine need no gateway: they are declared
once and attached to any project with `devbox llm use` ([opencode.md](opencode.md), `LLM_PROVIDER`).

## How it works
Claude Code speaks only Anthropic's Messages API (`/v1/messages`), but it reads the endpoint and
model names from the environment (*to verify* against its current docs, "LLM gateway"):

| Variable | What |
|---|---|
| `ANTHROPIC_BASE_URL` | the endpoint instead of `https://api.anthropic.com` |
| `ANTHROPIC_AUTH_TOKEN` | the endpoint's key (sent as a bearer token); no claude.ai login needed |
| `ANTHROPIC_MODEL` | the model for the main work, instead of Opus/Sonnet |
| `ANTHROPIC_SMALL_FAST_MODEL` | the model for background work (titles, summaries, Haiku's role) |

Anything that answers Anthropic's API works:
- **A translating gateway**, the usual way. [LiteLLM](https://github.com/BerriAI/litellm)'s proxy
  takes `/v1/messages`, including tool calls, and forwards it to an OpenAI-compatible server: vLLM,
  SGLang, llama.cpp `server` or Ollama, serving an open model. Nothing leaves your machines.
- **A server that speaks it natively.** Some model servers have added an Anthropic-compatible
  endpoint (*to verify* which, at the time). Then no gateway is needed.
- **A hosted provider with an Anthropic-compatible API**: DeepSeek, Moonshot (Kimi), Zhipu (GLM)
  and Alibaba (Qwen) offer one (*to verify*). Easy to try, but your code and data go to that
  provider: never for patient data.

## Which model
Claude Code is tuned for Claude. It sends a large system prompt (about 20k tokens) and many tool
definitions, and relies on reliable tool calls, a long context and prompt caching. Small models get
lost in long tasks. Use a coding model of the 30B class or larger, with tool calling and ≥ 128k
context. Sizes and memory below are rough and *to verify* for the release you pick:

| Model | Where it fits | Notes |
|---|---|---|
| Qwen3-Coder-30B-A3B | one 48 GB GPU (8-bit), two for long context | MoE, fast; good tool calls; vLLM parser `qwen3_coder` |
| gpt-oss-20b / 120b | 20b: one 24–48 GB GPU; 120b: one 80 GB GPU | OpenAI's open-weight models |
| Devstral (Mistral) | one 24–48 GB GPU | made for coding agents |
| DeepSeek-V3.x | a server with 8× H100/H200 | 671B MoE; the strongest open option, not a workstation model. Its R1 distills fit smaller GPUs but call tools poorly |
| GLM-4.x, Kimi-K2 | a multi-GPU server | strong on agentic coding |

Expect the open models to trail Claude on long multi-file work. They do well on contained tasks,
sensitive data, offline work and bulk chores. A GPU serving a model can't train at the same time.

## Step by step: Claude Code + an open model on the workstation
Run these on the host. Pin image versions, and use the GPUs you can spare (`devbox doctor` shows
which are busy).

1. **The model server** (vLLM, OpenAI-compatible, on port 8000). A plain docker container, not a
   devbox one:
   ```bash
   docker run -d --name llm --gpus '"device=0,1"' -p 127.0.0.1:8000:8000 \
     -v llm-cache:/root/.cache/huggingface vllm/vllm-openai:<version> \
     --model Qwen/Qwen3-Coder-30B-A3B-Instruct --tensor-parallel-size 2 \
     --max-model-len 131072 --enable-auto-tool-choice --tool-call-parser qwen3_coder
   ```
2. **The gateway** (LiteLLM, Anthropic API in, on port 4000), with a `litellm.yaml`:
   ```yaml
   model_list:
     - model_name: local-coder
       litellm_params: {model: openai/Qwen/Qwen3-Coder-30B-A3B-Instruct, api_base: http://llm:8000/v1, api_key: none}
   general_settings: {master_key: sk-local-<random>}
   ```
   ```bash
   docker network create llm-net && docker network connect llm-net llm
   docker run -d --name llm-gw --network llm-net -p 4000:4000 -v "$PWD/litellm.yaml:/c.yaml:ro" \
     ghcr.io/berriai/litellm:<version> --config /c.yaml --port 4000
   ```
   Check it from the host:
   ```bash
   curl -s localhost:4000/v1/messages -H 'x-api-key: sk-local-<random>' \
     -H 'content-type: application/json' \
     -d '{"model":"local-coder","max_tokens":20,"messages":[{"role":"user","content":"hi"}]}'
   ```
3. **The project.** Put the key in its secrets file, `ENV_FILE` (mode 600):
   ```bash
   ANTHROPIC_AUTH_TOKEN=sk-local-<random>
   ```
   Then in `.devbox.conf`:
   ```bash
   LLM_URL=http://host.docker.internal:4000     # the gateway on this machine; or http://gpu-box:4000
   LLM_MODEL=local-coder                        # the model_name in litellm.yaml
   ```
   Then `devbox restart`. `devbox inspect` shows `Model: local-coder at http://…`.
4. **Back to Anthropic:** remove the `LLM_*` lines and `ANTHROPIC_AUTH_TOKEN`, then
   `devbox restart`.

For a GPU server or a hosted API, only `LLM_URL` changes, and the key goes into `ENV_FILE` the same
way.

## What devbox does with `LLM_URL`
- It passes `ANTHROPIC_BASE_URL`, `ANTHROPIC_MODEL` and `ANTHROPIC_SMALL_FAST_MODEL`
  (`LLM_SMALL_MODEL`, default `LLM_MODEL`) to Claude's container. The key comes from `ENV_FILE`
  as any secret does.
- **Network:** it resolves the endpoint's host on the host and pins it in the container
  (`--add-host`). `host.docker.internal` is the host itself, at the gateway of the container's network; a server on it must be published where
  containers reach it (`devbox serve --shared`), not on `127.0.0.1` only. The firewall then lets exactly that
  address and port through, in both modes:
  - with `FIREWALL=1`, beside the allowlist;
  - with `FIREWALL=proxy`, directly, since the proxy only does ports 80/443 and the endpoint is
    often plain HTTP. `NO_PROXY` names the host.
  
  Nothing else opens.
- Jobs (`devbox job`) don't get it: they don't run Claude.

## Limits
- **Telegram.** Claude Code's *channels* are tied to a claude.ai login, so with only a gateway key
  they're likely off (*to verify*). devbox's typed-prompts fallback still delivers messages, but
  permission prompts are answered in the terminal (`docs/faq.md`, channels blocked). Keeping a
  claude.ai login alongside may keep channels on; untested.
- **Anthropic-only features** don't work: server-side web search and fetch, extended thinking,
  and partly prompt caching. Expect more tokens per turn, so a local server needs headroom.
- **Terms.** Claude Code isn't open source: its licence is Anthropic's legal agreements. Check them
  for use with non-Anthropic models before relying on this.
- **The Anthropic allowlist stays.** Claude Code may still reach Anthropic for its own updates or
  telemetry. To keep everything local, also set `DISABLE_TELEMETRY=1` and
  `DISABLE_ERROR_REPORTING=1` in `ENV_FILE` (*to verify* the current names) and check the proxy log
  (`devbox net log` with `FIREWALL=proxy`).

## Context on the fly: research
Every turn resends the whole conversation, so context size drives cost, speed and (above all for
open models with smaller windows) quality. What exists, and how much it helps:

| Technique | Where | Effect | Cost and risk | devbox |
|---|---|---|---|---|
| **Auto-compact** | Claude Code: near the window's end it summarises the conversation and continues | large: the window empties to a summary | it loses detail, and the summary is the model's; fires late by default | the Telegram plugin already warns at 85% and posts "compacting"; the threshold is tunable (`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`, *to verify*) |
| **`/compact <instructions>`** | Claude Code, any time | large, and you choose what to keep | needs a human (or a rule) to call it at a good point | `/compact` from Telegram exists now; devbox-rules could say "compact between tasks" |
| **Cap tool output** | Claude Code env: `BASH_MAX_OUTPUT_LENGTH` (default 30000 characters; beyond it, a preview and a file), `MAX_MCP_OUTPUT_TOKENS` (default 25000) | medium to large in practice: logs and test output are the biggest context eaters | the model may miss the line it needed; it can re-run with `grep`/`tail` | cheap win: devbox can set sane defaults in the container |
| **Subagents** | Claude Code `Task`/agents: research runs in a separate context and returns a summary | large for exploration-heavy work | more total tokens; slower | the user's `researcher` agent already does this; worth a line in devbox-rules |
| **Context editing / clearing old tool results** | Anthropic API (context management, a beta): the server drops stale tool results | medium, automatic | Anthropic-only; Claude Code decides whether it uses it | nothing for devbox to do |
| **Prompt caching** | Anthropic API and some servers (vLLM prefix caching) | no fewer tokens, but much cheaper and faster repeats | none; with a gateway, the server's prefix cache plays this role | for vLLM, `--enable-prefix-caching` (default in recent versions, *to verify*) |
| **Gateway-side compression** (LLMLingua-style token pruning, summarising proxies) | between Claude Code and the model | medium | it can corrupt tool calls, code and diffs, and defeats caching; hard to debug | not recommended for coding agents |
| **Session hygiene** | `/clear` (`/new`) between unrelated tasks, handoff prompts | large and free | needs the habit | `/clear` and `/new` exist in Telegram; the user's CLAUDE.md already asks for handoff prompts |

**What devbox could implement**, best value first:
1. **Container defaults** for tool-output caps: `BASH_MAX_OUTPUT` (default 10000) sets
   `BASH_MAX_OUTPUT_LENGTH`. Still open: `MAX_MCP_OUTPUT_TOKENS`, and smaller caps with `LLM_URL`
   (open models have less room).
2. **An earlier auto-compact** with `LLM_URL`: a setting passed as the auto-compact threshold, so a
   128k-window model compacts at about 70% instead of near the end.
3. **devbox-rules lines** (in place): filter output, send long searches to a subagent, suggest
   `/clear` between unrelated tasks. `devbox inspect` shows what your setup adds at startup.
4. **Telegram:** the 85% warning gets a 📋 Copy button with `/compact keep: <current task>`.

Gateway-side compression isn't worth it for code: the gains are smaller than (1)–(3), and broken
tool calls are expensive.
