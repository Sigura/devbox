# Roles: agent templates for new projects
`devbox up` in an **empty folder** (nothing but `.git`, `.devbox.conf`, `.devbox/`) first gives it
the agent setup of a role: hooks, skills, rules and `settings.json` in `.claude/`. The default role
is `ml`, the ML template [ml2danlapko-agent-template](https://github.com/smile2impress/ml2danlapko-agent-template).
- `devbox up --role NAME` (or `ROLE=NAME` in `.devbox.conf`; the first-run menu asks in an empty
  folder) picks another role. A role without a template, or `--role none`, adds nothing, so the
  folder gets no ml files.
- `ROLE_TEMPLATES` maps roles to git URLs, e.g. in `~/.config/devbox/default.conf`:
  `ROLE_TEMPLATES+=( "backend=git@github.com:smile2impress/<backend-template>.git" )`.
- A folder with files in it is never touched: an existing repo keeps its own setup.
- Role `ml` also gives every project an env built on the first `up` without asking
  ([Project env](env.md)) and asks about dataset samples. Other roles skip both: no env (the
  image's Python) and no samples question, unless `--conda-env new`, `--samples` or `--advanced`.
  Every conda env, whatever the role, is built with devbox's own conda.
- The template is cloned on the host with your git credentials (containers have none) and copied
  the way its `sync.sh` does: `claude/` → `.claude/`, `templates/settings.json` →
  `.claude/settings.json`, plus `.claude/template-version`. Per-repo files (`AGENTS.md`, `CLAUDE.md`,
  prod S3 prefixes) are the template's `agent-bootstrap` skill's job. A failed clone only warns.
