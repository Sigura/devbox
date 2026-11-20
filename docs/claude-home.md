# Claude's home in containers (`CLAUDE_HOME`)
- **`devbox`** (default): containers keep history, sessions and login in `~/.claude-devbox/shared`.
  Your host sessions and the container sessions of the same folder don't mix, and `--continue`
  stays inside its own world.
- **`container`**: one home per container (`~/.claude-devbox/<container>`), so projects don't see
  each other's history either.
- **`host`**: your `~/.claude`, shared with the host as before.

With `~/.claude` itself as the project (`cd ~/.claude && devbox up`, to work on your skills, agents
and CLAUDE.md), the home is always `host`: the folder is mounted once. `PROTECT_HOST` keeps
`settings.json`, `hooks`, `scripts` and the plugins read-only there; edit those on the host.

Outside `host` mode, these stay shared from `~/.claude`: settings and hooks, your CLAUDE.md,
plugins, agents, commands, skills and scripts (read-only), plus the Telegram state (writable,
so one bot serves everyone). A Claude home with no login starts from a copy of the host's
(`~/.claude/.credentials.json`, if you are logged in there); a `/login` in the container later
replaces only that copy and is kept. **`devbox login --from-host`** copies the host's login over it
again when you want that; it changes nothing when the host has no login, and never writes to the
host. **`devbox login --account`** signs the containers' home in with the account you choose
(`claude auth login` in a one-off container, the same as `/login` in `devbox attach`), so it can
differ from the host's: a personal account for Telegram, say. The first-run menus offer it first.
**`devbox login`** instead runs `claude setup-token` and stores the long-lived token in
`~/.config/devbox/claude.env` (mode 600); it keeps Telegram channels off.

To log in with a browser profile other than your default (a company one, say): Claude opens your
default browser (from a VS Code or Cursor terminal, the host's), and 3 seconds later shows the login
URL. Press `c` to copy it, open it in the profile you want, and paste the code that page shows at
Claude's prompt. Both ways stay open until one finishes, so ignore or close the first tab.
