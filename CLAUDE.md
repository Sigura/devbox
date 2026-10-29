# ml2claude-devbox

Bash tooling that runs Claude Code per project in a Docker container: `devbox` (host CLI),
`Dockerfile`, and in-container `entrypoint.sh` (root: create user, firewall, drop) → `session.sh`
(user: tmux + `tg-claude.sh`), `profile.sh` (conda in every shell), `firewall.sh`.
Design and rationale: docs/design.md.

## Commands
make check   # shellcheck -S warning + tests/run.sh; must pass before work is done (~5 s, no Docker)
make smoke   # real image build + container checks; needs Docker, CI runs it

## Invariants (break these and consumers' setups break)
- Paths inside the container == host paths (project, ~/.claude, conda, mounts); the container runs as the host uid/gid.
- One image for all users and projects: nothing user- or project-specific in the Dockerfile.
- The container never gets ~/.ssh, ~/.aws, the docker socket or push credentials.
- Container labels `devbox`, `devbox.project`, `devbox.session` identify our containers; never touch one whose
  `devbox.project` differs (`mine()`).
- Settings live in `.devbox.conf` (sourced bash). New settings get a default in `devbox` and a line in
  devbox.conf.example and the README.

## Conventions
- Commits `type(scope): message`. New commands go into the `devbox` usage header (it is the help text),
  the README command table and a test in tests/ (use the stub docker in test_fleet.sh).
- Don't run `devbox up` against real projects or datasets from here; use tests/smoke_docker.sh.
