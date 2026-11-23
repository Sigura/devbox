# ml2claude-devbox

Bash tooling that runs Claude Code per project in a Docker container: `devbox` (host CLI: help text,
settings, dispatch; its commands live in `lib/*.sh` by topic — box, cache, fleet, samples, setup, tg, proxy, env,
jobs, serve, llm, gh, doctor — sourced after the settings; `wizard.sh` holds the first-run menus, `ide.sh` the editor extensions, telegram/tg-setup.sh the in-container Telegram setup,
proxy/ the egress proxy for FIREWALL=proxy, gh-mcp.py devbox-gh: PRs through the host for GH_PR=on, opencode-config.sh the config for AGENT=opencode),
`Dockerfile`, and in-container `entrypoint.sh` (root: create user, firewall, drop) → `session.sh`
(user: tmux + `tg-claude.sh`), `profile.sh` (conda in every shell), `firewall.sh`.
Design and rationale: docs/design.md. Symptoms → why → fix: docs/faq.md (keep it in step with doctor/tg check messages).

## Commands
make check   # shellcheck -S warning + tests/run.sh; must pass before work is done (~5 s, no Docker)
make smoke   # real image build + container checks; needs Docker, CI runs it

## Invariants (break these and consumers' setups break)
- Paths inside the container == host paths (project, ~/.claude, mounts); the container runs as the host uid/gid.
  ROLE=ml projects get conda installed by their container into a docker volume of the project's at a fixed path
  (~/.devbox/conda; rw for Claude, ro for jobs/services): nothing is installed on the host, and the host's own
  conda is never mounted, run or written to.
- One image for all users and projects: nothing user- or project-specific in the Dockerfile.
- The container never gets ~/.ssh, ~/.aws, the docker socket or push credentials.
- Container labels `devbox`, `devbox.project`, `devbox.session` identify our containers; never touch one whose
  `devbox.project` differs (`mine()`).
- telegram/ is a patch of the official plugin: keep `ours.ts` changes minimal, and record each one in telegram/README.md.
  Code that doesn't depend on the chat goes into `chat-core.ts` beside it, which imports nothing of Telegram's.
- Settings live in `.devbox.conf` (sourced bash). New settings get a default in `devbox` and a line in
  devbox.conf.example and the README or the docs/ page for its topic.

## Git workflow (preferred actions)
- `master` is the default branch. Work on a feature branch (`feat/...`, `fix/...`) and open a PR to `master`, which needs one review.
- Commit when a change passes `make check`. Push only your own feature branch, never `master`. Never rewrite pushed history.
- CI (`check` + `smoke` on a real Docker daemon) must be green before asking for review. When it's red, fix the cause and don't
  re-run blindly.

## Instructions inside devbox containers
Claude in a container gets devbox-rules.md appended to its prompt (`CLAUDE_RULES`). The project's CLAUDE.md and the user's
~/.claude/CLAUDE.md take precedence; devbox-rules.md only fills gaps. Keep it short, generic, and free of project specifics.

## Conventions
- Interactive input goes through the wizard's prompt helpers (Enter = default) and stays testable with piped answers;
  never require a flag for something the menus can ask (exception: data folders, `--data DIR`, by the owner's choice).
  Every menu question also gets a word-valued setup flag (`devbox up --help`, SETUP OPTS) and a row in
  docs/setup-flags.md.
- Commits `type(scope): message`. New commands go into the `devbox` usage header (it is the help text),
  the README command table and a test in tests/ (use the stub docker in test_fleet.sh).
- Don't run `devbox up` against real projects or datasets from here; use tests/smoke_docker.sh.
