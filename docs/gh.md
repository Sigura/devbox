# Pull requests from the container (`GH_PR`)
The container has no push credentials. Claude still pushes its branch and works on the PR,
through **devbox-gh** (`GH_PR=on`, the default): an MCP server that runs on the host, in the project
folder, with your own `gh` login and git credentials. Nothing secret enters the container.

The host needs `gh`, logged in with `gh auth login`, and `python3`; `devbox doctor` checks them and
the server. A container made while it was off gets it with `devbox restart` (Claude continues).
**Turn it off**:
```bash
echo 'GH_PR=off' >> .devbox.conf   # this project; or in ~/.config/devbox/default.conf for all
devbox restart
```

**What Claude can do**, always on the project's `origin` repo on GitHub:

| Tool | Does |
|---|---|
| `push` | push a branch (default: the checked-out one); only `GH_PUSH_BRANCHES` (`feat/* fix/* claude/*`), never `master`, `main` or the default branch, never forced |
| `fetch` | `git fetch origin` (the container can't), so Claude can rebase onto the remote branch |
| `create_pr` | open a PR from a pushed branch (draft if asked); returns its number and URL |
| `update_pr` | change a PR's title or description (ticking checklist items, say) |
| `comment` | comment on a PR |
| `list_prs`, `pr_status` | the repo's PRs; one PR's state, checks (CI), review decision, mergeability, description |
| `ci_logs` | the CI runs of a PR's head commit, with the last 150 lines of failed steps and error lines (FAIL, error, Traceback) above them |
| `rerun_ci` | re-run the failed jobs of a PR's head-commit runs (`gh run rerun --failed`), for a failure that isn't the change's: a network flake, a runner problem |
| `review_comments`, `reply_review_comment` | inline review comments (with ids), reviews and comments; reply to one |

No merge, close, branch deletion or other repo. A typical run: Claude commits, `push`, `create_pr`
(number 12), then `pr_status 12` until CI ends, `ci_logs 12` when it fails, fixes (or `rerun_ci 12` when the failure is a flake), commits, `push`
again, and `update_pr 12` with the result. With Telegram it can send you the link.

**How it works.** `devbox up` starts `gh-mcp.py serve` on the host, detached, one per container,
under a watchdog that starts it again if it dies (the log is `.devbox/logs/gh.log`, every call
without its text). It listens on a socket in
`~/.devbox/gh/<container>/`, the only thing mounted for it. In the container, Claude starts
`devbox-gh-mcp bridge`, which relays the MCP messages to that socket. The host runs each tool as a
fixed `git` or `gh` command with checked arguments, git hooks off (`core.hooksPath=/dev/null`,
`--no-verify`). `devbox down` and `devbox reset` stop it.

**What remains.** Whoever steers Claude, a prompt injection included, can push branches matching
`GH_PUSH_BRANCHES`, open, edit and comment on PRs and re-run their failed CI jobs in this one repo. Protect the default branch
on GitHub too. More in [the design doc](design.md#4-security-model-and-what-you-may-have-missed).

**Troubleshooting**
- The server restarting (an update, `devbox restart`, a crash its watchdog restarts) needs nothing:
  the bridge connects to the new one, and only a call made at that moment gets an error.
- `/mcp` in Claude shows `devbox-gh` failed: no server for over a minute (after a host reboot, say):
  `devbox up` starts it, then `/mcp` → reconnect `devbox-gh` (or `/mcp` in Telegram).
- `GH_PR=on needs gh on the host …, so … has no PR tools`: the container starts without devbox-gh;
  install `gh` (and `gh auth login`) and `devbox restart`, or set `GH_PR=off` to stop the message.
- `GH_PR=on, but … was made without devbox-gh`: the container predates the setting: `devbox restart`.
- A tool says `origin is not a GitHub repo`: devbox-gh works with GitHub remotes only.
- A push refused as non-fast-forward: the remote branch has commits the local one lacks; devbox-gh
  never force-pushes. Claude fetches (`fetch`), rebases onto `origin/<branch>` and pushes again.
