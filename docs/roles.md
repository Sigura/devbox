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
- `ROLE` is the kind of project: `devbox up --role NAME` (or `--role=NAME`; `devbox attach` takes
  it too, for the `up` it does first) / `ROLE=NAME` in `.devbox.conf`. With neither it is `ml`, or
  `web` in a folder with a `package.json` and none of Python's env files (`environment.yml`,
  `requirements.txt`, `pyproject.toml`, `setup.py`). `--role none` adds no template and no conda. A container keeps the role it was
  made with (label `devbox.role`): a later `up`, `attach` or `restart` without `--role` doesn't
  switch it back to the settings' role; another `--role` makes it again with that one.
- Role `ml` gets conda: the first start installs Miniforge and the project env in the container,
  into a Docker volume of the project's, writable for Claude ([Project env](env.md)). Other roles
  get no conda (the image's `python3` and `uv`).
- Role `web` (a TypeScript/Node project) also gets devbox's rules for it, `roles/web.md`, appended
  to Claude's prompt after `devbox-rules.md` (not with `CLAUDE_RULES=none`): the package manager of
  the lockfile through `corepack`, servers in the background on `0.0.0.0` for `PORTS`, Playwright
  screenshots sent to the user. A `roles/NAME.md` in devbox does the same for a role `NAME`; ports,
  apt packages and allowed domains stay in the project's `.devbox.conf`. The samples question comes only with `--data`,
  whatever the role.

## A web project: role `web`
For a TypeScript/Node project (a site, an API, a frontend):
```bash
cd ~/my-site
devbox up --role web    # or ROLE=web in .devbox.conf; not needed when the folder has a package.json and no Python env files
```
- **No conda, no project env:** the first start doesn't install Miniforge. Node (22), `npm` and
  `npx` are in the image, pnpm and yarn come through `corepack` (`corepack pnpm install`).
  `node_modules` is the project's own, in its folder. pnpm's store and npm's cache go with the
  container unless `PACKAGE_CACHE` is set, which keeps them for all projects and for offline
  installs ([package-cache.md](package-cache.md)).
- **The dev server in your browser:** list its port in `.devbox.conf`, `PORTS=(127.0.0.1:3000:3000)`,
  and `devbox restart`. Claude starts servers in the background, bound to `0.0.0.0`, so the
  forwarded port reaches them. A server that should outlive the session: `devbox serve`.
- **The registry and other hosts** the install needs go in `ALLOW_DOMAINS` when one is blocked
  ([Network](network.md)); system packages in `APT_PACKAGES`.
- **What Claude is told** (`roles/web.md`, after `devbox-rules.md`): use the package manager the
  lockfile names; run the project's own test and typecheck scripts, else `npx vitest run` and
  `npx tsc --noEmit`; check the UI with the project's Playwright and headless Chromium, and send you
  the screenshot (in Telegram when the session has it). The project's `CLAUDE.md` takes precedence.
- **Changing an existing container's role:** `devbox restart --role web` (or `devbox attach --role
  web` for a stopped one) makes it again with the role; without `--role` it keeps the one it has.
