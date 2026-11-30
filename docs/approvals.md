# Approvals: nothing waits for you (`APPROVALS`)
`--dangerously-skip-permissions` doesn't silence every prompt. Claude Code still asks for a
settings file's `permissions.ask` rules (ml2perfect-smile has 30), for a PreToolUse hook that answers
`"ask"` (its `guard_bash.py`), and for `rm` commands its own check flags. In a container nobody is at
that prompt, so Claude would sit there until you attach. devbox answers instead:

| `APPROVALS` | What happens to those prompts |
|---|---|
| `auto` (default) | `allow` with `--dangerously-skip-permissions` (the default, "never ask"), else `ask` |
| `allow` | approved, flagged `rm` included (the container reaches only its mounts; the project is in git) |
| `deny` | refused; Claude is told to print the command for you and go on |
| `ask` | they wait for you (`devbox attach`), as before |

- Every answer goes to `.devbox/logs/approvals.log`, so you see what would have asked.
- `deny` rules and hooks that block (exit 2) still apply: those are refusals, not prompts.
  AskUserQuestion still reaches you on Telegram.
- `devbox inspect` shows everything Claude loads (hooks, skills, commands, agents, MCP servers,
  CLAUDE.md files) and where each comes from; `devbox approvals` is the part of it that prompts.
- `devbox approvals` lists what makes Claude ask in the settings the container loads (your
  `~/.claude/settings.json`, the project's `.claude/settings*.json`) and in the plugins they enable
  (their `hooks/hooks.json` and `plugin.json` hooks): ask rules, hooks that can
  answer "ask", `disableBypassPermissionsMode` (the flag is then refused), `disableAllHooks` (turns the
  answering off), plus the last answers.
- **Never asking is the default**: without `CLAUDE_ARGS` in your config, Claude runs with
  `--dangerously-skip-permissions` behind the network allowlist. With `FIREWALL=0` it falls back to
  `--permission-mode acceptEdits` (every command outside the allow rules is a prompt), unless you set
  `CLAUDE_ARGS` yourself. Set `CLAUDE_ARGS="--permission-mode acceptEdits"` to be asked again.
- When a container that never asked is made again (`up`, `restart`, `upgrade`) with settings that ask,
  devbox says so, names the file that sets them (or devbox's defaults, e.g. after `FIREWALL=0`) and
  gives the two lines that bring never asking back. The last mode per container is in
  `~/.devbox/asks/`.
- How: entrypoint.sh writes `/etc/devbox/approvals.json` (root-owned, so Claude can't
  change it) with a `PermissionRequest` hook (`devbox-approve.py`) and, in bypass mode,
  `skipDangerousModePermissionPrompt`, so the one-time bypass consent dialog doesn't stop a fresh
  container either. session.sh passes it to Claude with `--settings`. Not managed settings: when
  your organization pushes remote managed settings, Claude Code ignores
  `/etc/claude-code/managed-settings.json`. A `claude` you start yourself in `devbox sh` doesn't
  get the hook unless you pass the same flag.
- Claude's folder-trust question ("Yes, I trust this folder") doesn't stop it either: session.sh
  marks the project folder trusted in the container's Claude config before Claude starts (that
  path only; the container is the sandbox).
