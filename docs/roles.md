# Roles and agent templates
devbox adds no agent template by default: a project starts with your `~/.claude` setup and whatever
it has in `.claude/`. A template is a repo or folder with hooks, skills and rules for `.claude/`.

## Add a template
```bash
devbox template git@github.com:smile2impress/ml2danlapko-agent-template.git   # from a repo
devbox template ~/my-template                                                 # from a folder
devbox template ml                                                            # by its name in ROLE_TEMPLATES
```
- It works in any project, also one with files in it. Files already in `.claude/` are kept, and it
  says how many.
- A running container's Claude loads it on its next start: `devbox restart`.
- The repo is cloned on the host with your git credentials (containers have none).
- It is copied the way the template's `sync.sh` does: `claude/` → `.claude/`, `templates/settings.json`
  → `.claude/settings.json`, plus `.claude/template-version`. Per-repo files (`AGENTS.md`, `CLAUDE.md`,
  prod S3 prefixes) are the template's `agent-bootstrap` skill's job.

## A template for every new project
`ROLE_TEMPLATES` maps roles to templates, e.g. in `~/.config/devbox/default.conf`:
```bash
ROLE_TEMPLATES+=( "ml=git@github.com:smile2impress/ml2danlapko-agent-template.git" )
```
- `devbox up` in an **empty folder** (nothing but `.git`, `.devbox.conf`, `.devbox/`) then copies the
  template of the project's role first. A failed clone only warns. A folder with files is never touched.
- With `ROLE_TEMPLATES` set, the first-run menu asks for the role in an empty folder.

## Roles
- `ROLE` is the kind of project: `ml` by default, or `devbox up --role NAME` / `ROLE=NAME` in
  `.devbox.conf`. `--role none` adds no template and no env.
- Role `ml` gives every project an env built on the first `up` without asking
  ([Project env](env.md)). Other roles get no env (the image's Python), unless `--conda-env new` or
  `--advanced`. The samples question comes only with `--data`, whatever the role.
  Every conda env, whatever the role, is built with devbox's own conda.
