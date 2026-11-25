# ml2claude-devbox

Bash tooling that runs Claude Code per project in a Docker container: `devbox` (host CLI: help text,
settings, dispatch; its commands live in `lib/*.sh` by topic — box, cache, fleet, samples, setup, tg, proxy, env,
jobs, serve, llm, gh, doctor — sourced after the settings; `wizard.sh` holds the first-run menus, `ide.sh` the editor extensions, telegram/tg-setup.sh the in-container Telegram setup,
proxy/ the egress proxy for FIREWALL=proxy, gh-mcp.py devbox-gh: PRs through the host for GH_PR=on, opencode-config.sh the config for AGENT=opencode),
`Dockerfile`, and in-container `entrypoint.sh` (root: create user, firewall, drop) → `session.sh`
(user: tmux + `tg-claude.sh`), `profile.sh` (conda in every shell), `firewall.sh`.
Design and rationale: docs/design.md. Symptoms → why → fix: docs/faq.md (keep it in step with doctor/tg check messages).

## Commands
sudo apt-get install -y shellcheck zsh   # prepare (.agents/project.yaml); bun is optional, test_telegram.sh skips without it
make lint    # shellcheck -S warning; required gate (.agents/quality-gates.yaml)
make test    # tests/run.sh; required gate (~5 s, no Docker)
make check   # both; must pass before work is done
make smoke   # real image build + container checks; needs Docker, CI runs it (advisory gate)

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
- A PR written with an agent gets the label `agent-authored`. That label is the only AI disclaimer: no AI note in commits,
  PR text or tickets. The agent never approves or merges its own PR.

## Specs and tasks (company Agent delivery contract)
- `.agents/project.yaml` and `.agents/quality-gates.yaml` describe the repo to agents and tools. A gate changes there, in the
  Makefile and in ci.yml together, and never gets weaker to let a change pass.
- `specs/initiatives/NNN-slug.md` is the design: people write and approve Initiatives, an agent never does. Small changes hang
  from the run Initiative, specs/initiatives/000-run.md.
- `specs/specifications/NNN-slug.md` is the contract for exactly one PR (Objective, Context, Constraints, Acceptance criteria,
  References). If it is wrong or can't be implemented as written, stop: a person amends it.
- A task is a GitHub Issue titled `[JIRA-KEY] <title>` whose body ends with the trailers `Initiative:`, `Specification:` and,
  when needed, `Depends-On:`, `Complexity:`, `Criticality:`. Its branch is `feature/NNN-<spec-slug>`: one task, one branch, one PR.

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
