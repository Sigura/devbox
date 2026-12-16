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

**What Claude can do**, on the project's `origin` repo on GitHub (or a mounted repo's, below):

| Tool | Does |
|---|---|
| `push` | push a branch (default: the checked-out one); only `GH_PUSH_BRANCHES` (default `*`: any branch; narrow it with e.g. `"feat/* fix/* claude/*"`), never `master`, `main` or the default branch. `force: true` replaces the remote branch after a rebase, with `--force-with-lease` on `origin/<branch>` as the container last fetched it; `GH_FORCE_PUSH=off` (`.devbox.conf`, then `devbox restart`) turns that off |
| `fetch` | `git fetch origin` on the host (the container can't), into the container's `origin/*`, so Claude can rebase onto the remote branch |
| `delete_branch` | delete a branch on GitHub that is no longer needed (merged, abandoned): only `GH_PUSH_BRANCHES`, never `master`, `main` or the default branch, not while a PR from it is open, and only as `origin/<branch>` was at the container's last fetch (`--force-with-lease`) |
| `create_pr` | open a PR from a pushed branch (draft if asked); returns its number and URL |
| `update_pr` | change a PR's title or description (ticking checklist items, say) |
| `comment` | comment on a PR |
| `add_labels` | add labels the repo already has (`agent-authored`, say) to a PR; a name it doesn't have is refused, not created |
| `list_prs`, `pr_status` | the repo's PRs; one PR's state, checks (CI), review decision, mergeability, description |
| `ci_logs` | the CI runs of a PR's head commit, with the last 150 lines of failed steps and error lines (FAIL, error, Traceback) above them |
| `rerun_ci` | re-run the failed jobs of a PR's head-commit runs (`gh run rerun --failed`), for a failure that isn't the change's: a network flake, a runner problem |
| `review_comments`, `reply_review_comment` | inline review comments (with ids), reviews and comments; reply to one |

**Mounted repos.** A folder of `RW_MOUNTS` (or of `devbox mount SRC rw`) that is a git repo (a `.git` folder) at `devbox up` gets
the same tools: Claude passes its path as `repo` (`push` with `repo: /data/other-repo`), commits in
that folder, and the PRs go to that folder's own GitHub `origin`, with the same rules (`GH_PUSH_BRANCHES`,
the default branch protected, `GH_FORCE_PUSH`). Without `repo` a tool works on the project. Each such
repo has a bare copy of its own beside the project's, in `~/.devbox/gh-mirror/<container>.repos/`. A
repo mounted or made later (`devbox mount SRC rw`, a `git init` in a mount) needs `devbox restart`;
`RO_MOUNTS` never get the tools.

No merge, close or other repo. A typical run: Claude commits, `push`, `create_pr`
(number 12), then `pr_status 12` until CI ends, `ci_logs 12` when it fails, fixes (or `rerun_ci 12` when the failure is a flake), commits, `push`
again, and `update_pr 12` with the result. With Telegram it can send you the link.

**How it works.** `devbox up` starts `gh-mcp.py serve` on the host, detached, one per container,
under a watchdog that starts it again if it dies (the log is `.devbox/logs/gh.log`, every call
without its text). It listens on a socket in
`~/.devbox/gh/<container>/`, the only thing mounted for it. In the container, Claude starts
`devbox-gh-mcp bridge`, which relays the MCP messages to that socket. The host runs each tool as a
fixed `git` or `gh` command with checked arguments, git hooks off (`core.hooksPath=/dev/null`,
`--no-verify`). `devbox down` and `devbox reset` stop it.

The host never runs git in the project folder: the container can write all of `.git`, and git
takes its settings (`core.sshCommand`, the remote) from there, through a `.git/commondir` or a
`.git` swapped in too. The server pushes from its own bare copy of the repo,
`~/.devbox/gh-mirror/<container>.git`, made on the first call with origin as the project's
`.git/config` says then (read as a file, at each call), and never repointed. The bridge sends a branch's new commits
to it as a git bundle (data, nothing in it runs), and `fetch` sends origin's branches back the
same way. Delete the copy when it gets in the way (the origin changed, say); the next call makes
it again.

**What remains.** Whoever steers Claude, a prompt injection included, can push branches matching
`GH_PUSH_BRANCHES`, by default every branch but the default one (forced too, unless `GH_FORCE_PUSH=off`: their commits on GitHub can be replaced), open, edit and comment on PRs and re-run their failed CI jobs in this one repo. Protect the default branch
on GitHub too, and narrow `GH_PUSH_BRANCHES` when the repo has shared branches (`develop`, `release/*`). More in [the design doc](design.md#4-security-model-and-what-you-may-have-missed).

**Troubleshooting**
- The server restarting (an update, `devbox restart`, a crash its watchdog restarts) needs nothing:
  the bridge connects to the new one, and only a call made at that moment gets an error.
- `/mcp` in Claude shows `devbox-gh` failed: no server for over a minute (after a host reboot, say):
  `devbox up` starts it, then `/mcp` → reconnect `devbox-gh` (or `/mcp` in Telegram).
- `GH_PR=on needs gh on the host …, so … has no PR tools`: the container starts without devbox-gh;
  install `gh` (and `gh auth login`) and `devbox restart`, or set `GH_PR=off` to stop the message.
- `GH_PR=on, but … was made without devbox-gh`: the container predates the setting: `devbox restart`.
- A tool says `origin is not a GitHub repo: '…' (read from …/.git/config)`: devbox-gh works with
  GitHub remotes only, and the message shows the origin it read (`''`: none). A project made with
  `git init` gets one with `git remote add origin git@github.com:OWNER/REPO.git`, before or after
  `devbox up`: the next call reads it, no restart. (A devbox from before this was fixed read the
  origin once, at `devbox up`: update it, then `devbox restart`.)
- A tool says `the project's origin is now …`: origin changed since devbox-gh's copy was made.
  On the host: `rm -rf ~/.devbox/gh-mirror/<container>.git`; the next call makes it again.
- `push` says `this container's devbox-gh-mcp is older than the host's devbox`: the image
  predates the host's devbox: `devbox build`, then `devbox restart`.
- `push` says `the branch builds on commits GitHub doesn't have`: Claude fetches (`fetch`),
  rebases onto `origin/<branch>` (or the default branch) and pushes again.
- A push refused as non-fast-forward: the remote branch has commits the local one lacks. Claude
  fetches (`fetch`), rebases onto `origin/<branch>` and pushes again. After a rebase onto the
  default branch the histories differ for good: Claude fetches and pushes with `force`, when you
  ask for it.
- `forced pushes are turned off for this project`: `GH_FORCE_PUSH=off` is set. Push the rebased
  branch from the host, or take the setting out and `devbox restart`.
- `forced push … refused`: the remote branch changed since the container's last `fetch` (someone
  else pushed), or was never fetched. Claude fetches, looks at what is new and pushes again.
