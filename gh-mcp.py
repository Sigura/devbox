#!/usr/bin/python3
"""Pull requests for one project, from inside its devbox container, without credentials in it.

  gh-mcp.py serve --project DIR --sock PATH --mirror GITDIR [--branches 'feat/* fix/* claude/*']
                  [--force on|off] [--repo MOUNT]...
                     on the host: an MCP server on a unix socket that runs git push and gh with
                     your own login, for the repo of DIR's origin only, and each --repo's (an RW
                     mount; the tools' repo argument picks it)
  gh-mcp.py serve-jobs --project DIR --sock PATH --devbox DEVBOX [--session NAME] [--mode restart|on]
                     on the host: devbox-jobs, the project's `devbox job`s as MCP tools (JOB_MCP)
  gh-mcp.py serve-projects --root DIR --sock PATH --devbox DEVBOX [--own PROJECT]
                     on the host: devbox-projects, the projects under DIR and devbox up for one
                     (PROJECTS_MCP, and Telegram's /projects and /devbox)
  gh-mcp.py bridge [--name devbox-jobs] PATH | --env VAR
                     in the container (devbox-gh-mcp): Claude's stdio MCP server, relayed to PATH
                     (or $VAR's path; VAR unset: no tools, for VS Code's shared mcp.json)
  gh-mcp.py ping PATH
                     exit 0 when a server answers on PATH

Each tool is a fixed git/gh command with checked arguments: pushes go only to branches matching
--branches, never to master, main or the repo's default branch, and forced only when asked (never with --force off), with a
lease on the remote branch as the container last fetched it; delete_branch takes only such branches,
with the same lease and none that an open PR comes from; there is no merge, close or repo but DIR's and --repo's.

The host never runs git in DIR: the container can write all of DIR/.git, and git takes its config
(core.sshCommand, the remote, ...) from there, via a .git/commondir or a .git it swapped in, too.
The server keeps its own bare repo (--mirror, outside anything mounted into the container) with
origin as DIR/.git/config, read as a file, had it when the repo was made; a call after it
changed is refused, the repo is never repointed. The bridge sends a pushed branch's new commits as a git bundle, which the server
reads as data and pushes from the mirror; fetch sends origin's branches back the same way.
"""
import argparse
import base64
import fcntl
import fnmatch
import hashlib
import json
import os
import re
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time

PROTECTED = {"master", "main"}
LOG_LINES = 150
RECONNECT_S = 60
SHA = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")
MAX_HAVES = 2000
FAILED = ("failure", "timed_out", "startup_failure")
ERRORS = re.compile(r"\bFAIL|\berror\b|\bfailed\b|Traceback|\bpanic", re.I)


class ToolError(Exception):
    pass


def run(args, project, stdin=None, timeout=120):
    p = subprocess.run(args, cwd=project, input=stdin, capture_output=True, text=True, timeout=timeout)
    if p.returncode != 0:
        raise ToolError(f"{' '.join(args[:3])} failed ({p.returncode}): {(p.stderr or p.stdout).strip()[-2000:]}")
    return p.stdout


def github_repo(url, where):
    m = re.match(r"^(?:git@github\.com:|ssh://git@github\.com/|https://github\.com/)([\w.-]+)/([\w.-]+?)(?:\.git)?/?$", url)
    if not m:
        raise ToolError(f"origin is not a GitHub repo: {url!r} (read from {where}): devbox-gh works with GitHub "
                        "remotes only. Set one in the project (git remote add origin URL, or git remote set-url "
                        "origin URL), then call again")
    return f"{m.group(1)}/{m.group(2)}"


def positive(n, what="number"):
    if isinstance(n, str) and re.fullmatch(r"[0-9]+", n):
        n = int(n)
    if not isinstance(n, int) or isinstance(n, bool) or n <= 0:
        raise ToolError(f"{what} must be a positive integer")
    return n


def text(v, what, limit=65000):
    if not isinstance(v, str) or not v.strip():
        raise ToolError(f"{what} must be a non-empty string")
    if len(v) > limit:
        raise ToolError(f"{what} is longer than {limit} characters")
    return v


def sha(v, what="sha"):
    if not isinstance(v, str) or not SHA.fullmatch(v):
        raise ToolError(f"{what}: not a commit id: {v!r}")
    return v


class Project:
    name = "devbox-gh"

    def __init__(self, path, branches, mirror, log=print, force=True):
        self.path = path
        self.force = force
        self.patterns = branches.split()
        self.mirror = mirror
        self.config = os.path.join(path, ".git", "config")
        self.log = log
        self._default = {}
        self.tools = TOOLS
        self.instructions = (f"Pull requests for {path}'s GitHub origin, with the user's login on the host. "
                             "Commit in the container, then push and open or update PRs with these tools.")

    def git(self, *args, **kw):
        self.ensure_mirror()
        return run(["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", *args], self.mirror, **kw)

    def gh(self, *args, **kw):
        self.ensure_mirror()
        return run(["gh", *args], self.mirror, **kw)

    def origin(self):
        """origin as the project's .git/config says now, read as a file: the container writes .git, and git
        run in the project would take its settings from there."""
        p = subprocess.run(["git", "config", "-f", self.config, "--get", "remote.origin.url"], cwd="/",
                           capture_output=True, text=True)
        return p.stdout.strip() if p.returncode == 0 else ""

    def ensure_mirror(self):
        if os.path.isdir(self.mirror):
            return
        origin = self.origin()
        github_repo(origin, self.config)
        tmp = f"{self.mirror}.new-{os.getpid()}"
        run(["git", "init", "-q", "--bare", tmp], "/")
        run(["git", "-C", tmp, "remote", "add", "origin", origin], "/")
        os.rename(tmp, self.mirror)
        self.log(f"mirror {self.mirror} for {origin}")

    def repo(self):
        url = self.git("config", "--get", "remote.origin.url").strip()
        origin = self.origin()
        if origin and url != origin:
            raise ToolError(f"the project's origin is now {origin}, devbox-gh's copy pushes to {url}: "
                            f"ask the user to remove {self.mirror} on the host, then call again")
        return github_repo(url, self.mirror)

    def has(self, rev):
        return subprocess.run(["git", "cat-file", "-e", rev], cwd=self.mirror, capture_output=True).returncode == 0

    def fetch_origin(self):
        self.git("fetch", "--prune", "--no-recurse-submodules", "origin", timeout=300)

    def unbundle(self, data):
        try:
            raw = base64.b64decode(data, validate=True)
        except (TypeError, ValueError):
            raise ToolError("bundle: not base64")
        fd, path = tempfile.mkstemp(suffix=".bundle", dir=self.mirror)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(raw)
            try:
                self.git("bundle", "verify", "-q", path)
            except ToolError:
                self.fetch_origin()
                try:
                    self.git("bundle", "verify", "-q", path)
                except ToolError as e:
                    raise ToolError(f"the branch builds on commits GitHub doesn't have: fetch, rebase on origin, "
                                    f"push again\n{e}")
            self.git("bundle", "unbundle", path)
        finally:
            os.unlink(path)

    def default_branch(self):
        r = self.repo()
        if r not in self._default:
            self._default[r] = self.gh("repo", "view", r, "--json", "defaultBranchRef",
                                       "-q", ".defaultBranchRef.name").strip()
        return self._default[r]

    def branch(self, name):
        if name is None:
            raise ToolError("no branch given")
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9._][A-Za-z0-9._/-]*", name) or ".." in name:
            raise ToolError(f"not a branch name: {name!r}")
        if name in PROTECTED or name == self.default_branch():
            raise ToolError(f"{name} is protected: push to a feature branch and open a PR")
        if not any(fnmatch.fnmatchcase(name, p) for p in self.patterns):
            raise ToolError(f"{name} doesn't match the branches devbox may push ({' '.join(self.patterns)}); "
                            "rename it (git branch -m) or ask the user to change GH_PUSH_BRANCHES")
        return name

    # --- tools ---------------------------------------------------------------------------------
    def push(self, a):
        if "sha" not in a:
            raise ToolError("push needs the branch's commit from the bridge: this container's devbox-gh-mcp "
                            "is older than the host's devbox; ask the user to run devbox build, then devbox restart")
        b = self.branch(a.get("branch"))
        if a["sha"] is None:
            raise ToolError(f"no local branch {b}")
        c = sha(a["sha"])
        lease = []
        if a.get("force"):
            if not self.force:
                raise ToolError("forced pushes are turned off for this project (GH_FORCE_PUSH=off): tell the user "
                                "the branch needs one; they push it from the host or change the setting")
            if not a.get("lease"):
                raise ToolError(f"a forced push replaces origin/{b} as you last fetched it, and there is none: "
                                "fetch, then push again (a new branch needs no force)")
            lease = [f"--force-with-lease=refs/heads/{b}:{sha(a['lease'], 'lease')}"]
        if a.get("bundle"):
            self.unbundle(a["bundle"])
        if not self.has(f"{c}^{{commit}}"):
            self.fetch_origin()
            if not self.has(f"{c}^{{commit}}"):
                raise ToolError(f"{b} ({c[:12]}) isn't on GitHub and came without its commits: fetch, then push again")
        p = subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "push",
                            "--no-verify", "--porcelain", *lease, "origin", f"{c}:refs/heads/{b}"],
                           cwd=self.mirror, capture_output=True, text=True, timeout=300)
        out = (p.stdout + p.stderr).strip()
        if p.returncode != 0 and lease:
            raise ToolError(f"forced push of {b} refused or failed (when stale: the remote branch changed since "
                            f"your last fetch; fetch, see what is new there, then push again):\n{out[-2000:]}")
        if p.returncode != 0:
            raise ToolError(f"push of {b} refused or failed (when non-fast-forward: rebase on the remote branch; "
                            f"after a rebase onto the default branch, when the user wants it, fetch and push "
                            f"with force):\n{out[-2000:]}")
        return f"{'force-pushed' if lease else 'pushed'} {b} to {self.repo()}\n{out[-1000:]}"

    def fetch(self, a):
        haves = a.get("have") or []
        if not isinstance(haves, list) or len(haves) > MAX_HAVES:
            raise ToolError(f"have: a list of at most {MAX_HAVES} commit ids")
        repo = self.repo()
        self.fetch_origin()
        refs = dict(l.split(" ", 1)[::-1] for l in
                    self.git("for-each-ref", "--format=%(objectname) %(refname)", "refs/remotes/origin/").splitlines())
        refs.pop("refs/remotes/origin/HEAD", None)
        known = [h for h in map(sha, haves) if self.has(h)]
        data = None
        if refs and int(self.git("rev-list", "--count", *refs.values(), "--not", *known, "--").strip() or 0):
            fd, path = tempfile.mkstemp(suffix=".bundle", dir=self.mirror)
            os.close(fd)
            try:
                self.git("bundle", "create", "-q", path, *refs.keys(), "--not", *known, timeout=300)
                with open(path, "rb") as f:
                    data = base64.b64encode(f.read()).decode()
            finally:
                os.unlink(path)
        return f"fetched {repo} into origin/*", {"refs": refs, "bundle": data}

    def create_pr(self, a):
        b = self.branch(a.get("branch"))
        base = a.get("base") or self.default_branch()
        if not re.fullmatch(r"[A-Za-z0-9._][A-Za-z0-9._/-]*", base):
            raise ToolError(f"not a branch name: {base!r}")
        args = ["pr", "create", "-R", self.repo(), "--head", b, "--base", base,
                "--title", text(a.get("title"), "title", 256), "--body-file", "-"]
        if a.get("draft"):
            args.append("--draft")
        url = self.gh(*args, stdin=a.get("body") or "").strip().splitlines()[-1]
        return json.dumps({"number": int(url.rstrip("/").rsplit("/", 1)[-1]), "url": url})

    def update_pr(self, a):
        n = positive(a.get("number"))
        # REST, not gh pr edit: that one fails on repos once used with classic Projects (projectCards).
        args = ["api", "-X", "PATCH", f"repos/{self.repo()}/pulls/{n}", "--silent"]
        if a.get("title") is not None:
            args += ["-f", f"title={text(a['title'], 'title', 256)}"]
        body = a.get("body")
        if body is not None:
            args += ["-F", "body=@-"]
        if len(args) == 5:
            raise ToolError("give a title, a body or both")
        self.gh(*args, stdin=text(body, "body") if body is not None else None)
        return f"updated PR #{n}"

    def comment(self, a):
        n = positive(a.get("number"))
        self.gh("pr", "comment", str(n), "-R", self.repo(), "--body-file", "-", stdin=text(a.get("body"), "body"))
        return f"commented on PR #{n}"

    def add_labels(self, a):
        n, labels = positive(a.get("number")), a.get("labels")
        if not isinstance(labels, list) or not labels:
            raise ToolError("labels must be a non-empty list of names")
        labels = [text(l, "label", 100) for l in labels]
        # Only the repo's own: the issues endpoint would create an unknown name as a new label.
        known = self.gh("api", "--paginate", f"repos/{self.repo()}/labels", "--jq", ".[].name").splitlines()
        unknown = [l for l in labels if l not in known]
        if unknown:
            raise ToolError(f"not labels of {self.repo()}: {', '.join(unknown)} (it has: {', '.join(known)})")
        self.gh("api", "-X", "POST", f"repos/{self.repo()}/issues/{n}/labels", "--silent",
                *[x for l in labels for x in ("-f", f"labels[]={l}")])
        return f"added {', '.join(labels)} to PR #{n}"

    def delete_branch(self, a):
        if "lease" not in a:
            raise ToolError("delete_branch needs origin/BRANCH from the bridge: this container's devbox-gh-mcp is older "
                            "than the host's devbox; ask the user to run devbox build, then devbox restart")
        b = self.branch(a.get("branch"))
        if not a["lease"]:
            raise ToolError(f"no origin/{b} here: fetch first, to see what you would delete")
        lease = sha(a["lease"], "lease")
        repo = self.repo()
        prs = self.gh("api", f"repos/{repo}/pulls?state=open&head={repo.split('/')[0]}:{b}", "--jq", ".[].number").split()
        if prs:
            raise ToolError(f"{b} is the head of open PR #{', #'.join(prs)}: deleting it would close the PR")
        p = subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "push",
                            "--no-verify", "--porcelain", f"--force-with-lease=refs/heads/{b}:{lease}",
                            "origin", f":refs/heads/{b}"],
                           cwd=self.mirror, capture_output=True, text=True, timeout=300)
        out = (p.stdout + p.stderr).strip()
        if p.returncode != 0:
            raise ToolError(f"deleting {b} refused or failed (when stale: the remote branch changed since your last "
                            f"fetch; fetch and see what is new there first):\n{out[-2000:]}")
        return f"deleted {b} on {repo}"

    def list_prs(self, a):
        state = a.get("state") or "open"
        if state not in ("open", "closed", "merged", "all"):
            raise ToolError("state: open, closed, merged or all")
        return self.gh("pr", "list", "-R", self.repo(), "--state", state, "-L", "50",
                       "--json", "number,title,headRefName,baseRefName,state,isDraft,url")

    def pr_status(self, a):
        n = positive(a.get("number"))
        return self.gh("pr", "view", str(n), "-R", self.repo(), "--json",
                       "number,title,url,state,isDraft,headRefName,baseRefName,headRefOid,mergeable,"
                       "reviewDecision,statusCheckRollup,body")

    def head_runs(self, n):  # → the runs of PR n's head commit, and that commit
        pr = json.loads(self.gh("pr", "view", str(n), "-R", self.repo(), "--json", "headRefName,headRefOid"))
        runs = [r for r in json.loads(self.gh("run", "list", "-R", self.repo(), "-b", pr["headRefName"], "-L", "30",
                                              "--json", "databaseId,name,status,conclusion,headSha,url"))
                if r.get("headSha") == pr["headRefOid"]]
        return runs, pr["headRefOid"][:12]

    def ci_logs(self, a):
        n = positive(a.get("number"))
        runs, head = self.head_runs(n)
        if not runs:
            return f"no workflow runs for PR #{n}'s head {head} yet"
        out = [f"{r['name']}: {r['status']} {r.get('conclusion') or ''} {r['url']}" for r in runs]
        for r in runs:
            if r.get("conclusion") in FAILED:
                log = self.gh("run", "view", str(r["databaseId"]), "-R", self.repo(), "--log-failed", timeout=180)
                lines = log.splitlines()
                # A failing test can sit far above the tail: its lines come first.
                errs = [l for l in lines[:-LOG_LINES] if ERRORS.search(l)][:LOG_LINES // 3]
                if errs:
                    out += ["", f"== {r['name']}: error lines before the tail", *errs]
                out += ["", f"== {r['name']}: last {LOG_LINES} lines of the failed steps", *lines[-LOG_LINES:]]
        return "\n".join(out)

    def rerun_ci(self, a):
        n = positive(a.get("number"))
        runs, head = self.head_runs(n)
        failed = [r for r in runs if r.get("conclusion") in FAILED]
        if not failed:
            return f"no failed runs for PR #{n}'s head {head}: nothing to re-run"
        for r in failed:
            self.gh("run", "rerun", str(r["databaseId"]), "-R", self.repo(), "--failed")
        return "\n".join(f"re-running the failed jobs of {r['name']}: {r['url']}" for r in failed)

    def review_comments(self, a):
        n = positive(a.get("number"))
        inline = json.loads(self.gh("api", "--paginate", f"repos/{self.repo()}/pulls/{n}/comments"))
        rest = json.loads(self.gh("pr", "view", str(n), "-R", self.repo(), "--json", "reviews,comments"))
        return json.dumps({
            "inline": [{k: c.get(k) for k in ("id", "in_reply_to_id", "path", "line", "body", "created_at")}
                       | {"user": (c.get("user") or {}).get("login")} for c in inline],
            "reviews": [{"user": (r.get("author") or {}).get("login"), "state": r.get("state"), "body": r.get("body")}
                        for r in rest.get("reviews", [])],
            "comments": [{"user": (c.get("author") or {}).get("login"), "body": c.get("body")}
                         for c in rest.get("comments", [])],
        }, indent=1)

    def reply_review_comment(self, a):
        n, cid = positive(a.get("number")), positive(a.get("comment_id"), "comment_id")
        self.gh("api", "-X", "POST", f"repos/{self.repo()}/pulls/{n}/comments/{cid}/replies",
                "-f", f"body={text(a.get('body'), 'body')}")
        return f"replied to comment {cid} on PR #{n}"


class Repos:
    """The project and the git repos among its RW_MOUNTS, each a Project with a mirror of its own; a tool's
    `repo` argument picks one (default: the project). Only the folders devbox up passed, never another."""
    name = Project.name

    def __init__(self, path, others, branches, mirror, log=print, force=True):
        self.path = path
        self.main = Project(path, branches, mirror, log, force)
        base = mirror[:-4] if mirror.endswith(".git") else mirror
        self.others = {}
        for o in others:
            h = hashlib.sha1(o.encode()).hexdigest()[:10]
            self.others[o] = Project(o, branches, os.path.join(f"{base}.repos", f"{os.path.basename(o)}-{h}.git"),
                                     log, force)
        self.tools = self.main.tools
        self.instructions = self.main.instructions
        if self.others:
            self.tools = {n: (d, {**p, "repo": REPO}, r) for n, (d, p, r) in self.main.tools.items()}
            self.instructions += (" For a mounted repo (" + ", ".join(self.others) + "), pass its path as repo, "
                                  "and run git for it in that folder.")

    def pick(self, a):
        r = a.get("repo")
        if r in (None, ""):
            return self.main
        if isinstance(r, str) and self.path in (os.path.normpath(r), os.path.realpath(r)):
            return self.main
        if isinstance(r, str) and os.path.normpath(r) in self.others:
            return self.others[os.path.normpath(r)]
        raise ToolError(f"repo: not one devbox-gh serves: {r!r} (it has {self.path}"
                        + "".join(f", {o}" for o in self.others) + "; a repo among RW_MOUNTS needs devbox restart)")

    def __getattr__(self, tool):
        if tool not in TOOLS:
            raise AttributeError(tool)
        return lambda a: getattr(self.pick(a), tool)(a)


S, I, B = {"type": "string"}, {"type": "integer"}, {"type": "boolean"}
BRANCH = {"type": "string", "description": "branch name; default: the checked-out branch"}
REPO = {"type": "string", "description": "a mounted repo's path; default: the project"}
TOOLS = {
    "push": ("Push a local branch to the project's origin on GitHub (never master, main or the default "
             "branch; only branches matching the allowed patterns).",
             {"branch": BRANCH, "force": {"type": "boolean", "description": "replace the remote branch after a rebase "
              "(--force-with-lease on origin/BRANCH as last fetched: fetch first). Only when the user wants "
              "the branch's history rewritten"}}, []),
    "fetch": ("git fetch origin on the host (the container has no credentials): updates origin/* "
              "so you can rebase or merge on the remote branch.", {}, []),
    "delete_branch": ("Delete a branch on GitHub that is no longer needed (merged, abandoned): only branches push may "
                      "push to, never master, main or the default branch, not while a PR from it is open, and only "
                      "as origin/BRANCH was at your last fetch.",
                      {"branch": {"type": "string"}}, ["branch"]),
    "create_pr": ("Open a pull request from a pushed branch. Returns its number and URL.",
                  {"branch": BRANCH, "title": S, "body": S, "base": {"type": "string", "description": "default: the repo's default branch"},
                   "draft": B}, ["title"]),
    "update_pr": ("Change a pull request's title and/or description (the whole body is replaced).",
                  {"number": I, "title": S, "body": S}, ["number"]),
    "comment": ("Add a comment to a pull request.", {"number": I, "body": S}, ["number", "body"]),
    "add_labels": ("Add labels the repo already has (e.g. agent-authored) to a pull request.",
                   {"number": I, "labels": {"type": "array", "items": S}}, ["number", "labels"]),
    "list_prs": ("Pull requests of the project's repo.", {"state": {"type": "string", "enum": ["open", "closed", "merged", "all"]}}, []),
    "pr_status": ("A pull request's state, checks (CI), review decision, mergeability and description.",
                  {"number": I}, ["number"]),
    "ci_logs": ("The CI runs for a pull request's head commit, with the last lines of failed steps' logs.",
                {"number": I}, ["number"]),
    "rerun_ci": ("Re-run the failed jobs of a pull request's head-commit CI runs. Only for a failure ci_logs shows "
                 "is not the change's (a network flake, a runner problem); otherwise fix the cause.",
                 {"number": I}, ["number"]),
    "review_comments": ("Review comments (inline, with ids), reviews and comments of a pull request.",
                        {"number": I}, ["number"]),
    "reply_review_comment": ("Reply to an inline review comment.", {"number": I, "comment_id": I, "body": S},
                             ["number", "comment_id", "body"]),
}


JOB_ID = {"type": "string", "description": "the job's name or the end of its timestamp (101500), as list shows"}
JOB_TOOLS = {
    "list": ("The project's devbox jobs (full runs in their own containers on the host): state or exit code, "
             "started, run time, GPUs, log file, command.", {"running": B}, []),
    "logs": ("The last lines of a job's log (the whole file is in the project: .devbox/logs/<job>.log).",
             {"id": {"type": "string", "description": "default: the newest job"},
              "lines": {"type": "integer", "description": "default 100, at most 2000"}}, []),
    "stop": ("Stop a running job (SIGTERM, SIGKILL after 30 s).", {"id": JOB_ID}, ["id"]),
    "restart": ("Run a job's command again on its GPUs as a new job, with the project's files as they are now; "
                "a running one is stopped first. Only when the user asked for the run or the restart.",
                {"id": JOB_ID}, ["id"]),
    "start": ("Start a command as a new job: same image, env, mounts and GPUs as this container, no Claude. "
              "Only when the user asked for the run.",
              {"command": {"type": "array", "items": S, "description": "the command's words, e.g. [\"python\", \"train.py\"]"},
               "gpus": {"type": "string", "description": "default: the project's GPUS; all, none, a count, device=1, device=0,1"}},
              ["command"]),
}
SERVE_NAME = {"type": "string", "description": "the service's name, as serve_list shows"}
SERVE_TOOLS = {
    "serve_list": ("The project's devbox services (long-running servers in their own containers on the host): "
                   "state, restarts, ports, command. State finished: its command exited 0 and won't run again.",
                   {}, []),
    "serve_logs": ("The last lines of a service's log (the whole file is in the project: "
                   ".devbox/logs/<project>-serve-<name>.log).",
                   {"name": SERVE_NAME, "lines": {"type": "integer", "description": "default 100, at most 2000"}}, ["name"]),
    "serve_stop": ("Stop a service and remove its container (SIGTERM, SIGKILL after 30 s); the log stays. Starting it "
                   "again is the user's: devbox serve NAME ... -- CMD. Only when the user asked for it, or when serve_list "
                   "shows it finished and your work needs it gone: then stop it yourself and say so.",
                   {"name": SERVE_NAME}, ["name"]),
    "serve_restart": ("Restart a service in its container: the same command, ports and GPUs, with the project's files "
                      "as they are now. Only when the user asked for the restart.", {"name": SERVE_NAME}, ["name"]),
}


class Jobs:
    """devbox-jobs: each tool is one `devbox job` or `devbox serve` command run on the host in the project folder."""
    name = "devbox-jobs"

    def __init__(self, path, devbox, session, mode, log=print):
        self.path = path
        self.cmd = [devbox, *(["-s", session] if session else [])]
        self.log = log
        self.tools = {n: t for n, t in {**JOB_TOOLS, **SERVE_TOOLS}.items() if n != "start" or mode == "on"}
        self.instructions = (f"devbox jobs of {path}: full runs in their own containers on the host. "
                             + ("Start, restart" if mode == "on" else "Restart")
                             + " and stop them with these tools when the user asks for it"
                             + ("." if mode == "on" else "; a new command is the user's to start: devbox job -- CMD (when you hand it over, "
                                                           "add that JOB_MCP=on in .devbox.conf and devbox restart let you start it).")
                             + " The serve_ tools do the same for its services (devbox serve): list, logs, stop and "
                             "restart; a new or a stopped one is the user's to start, and a finished one "
                             "(serve_list) you may stop yourself.")

    def devbox(self, *args):
        return run([*self.cmd, *args], self.path, timeout=300)

    @staticmethod
    def job_id(v):
        if not isinstance(v, str) or not re.fullmatch(r"[A-Za-z0-9_.][A-Za-z0-9_.-]*", v):
            raise ToolError(f"not a job id: {v!r}")
        return v

    def list(self, a):
        return self.devbox("jobs", *(["--running"] if a.get("running") else []))

    def logs(self, a):
        n = positive(a.get("lines") or 100, "lines")
        return self.devbox("job", "logs", "-n", str(min(n, 2000)), *([self.job_id(a["id"])] if a.get("id") else []))

    def stop(self, a):
        return self.devbox("job", "stop", self.job_id(a.get("id")))

    def restart(self, a):
        return self.devbox("job", "restart", self.job_id(a.get("id")))

    def start(self, a):
        words = a.get("command")
        if not isinstance(words, list) or not words or not all(isinstance(w, str) for w in words) or not words[0]:
            raise ToolError("command: the command's words as a list of strings")
        gpus = a.get("gpus")
        if gpus is not None and (not isinstance(gpus, str) or not re.fullmatch(r"[a-z0-9=,]+", gpus)):
            raise ToolError("gpus: all, none, a count, device=1 or device=0,1")
        return self.devbox("job", *(["--gpus", gpus] if gpus else []), "--", *words)

    @staticmethod
    def serve_name(v):
        if not isinstance(v, str) or not re.fullmatch(r"[a-z0-9][a-z0-9_.-]*", v):
            raise ToolError(f"not a service name: {v!r}")
        return v

    def serve_list(self, a):
        return self.devbox("serve", "ls")

    def serve_logs(self, a):
        n = positive(a.get("lines") or 100, "lines")
        return self.devbox("serve", "logs", "-n", str(min(n, 2000)), self.serve_name(a.get("name")))

    def serve_stop(self, a):
        return self.devbox("serve", "stop", self.serve_name(a.get("name")))

    def serve_restart(self, a):
        return self.devbox("serve", "restart", self.serve_name(a.get("name")))


PROJECTS_TOOLS = {
    "list_projects": ("Your devbox projects: the folders under the projects root (PROJECTS_ROOT, two levels deep) "
                      "that have a .devbox.conf, and whether a devbox session runs for each.", {}, []),
    "start_project": ("Start a project's devbox session (devbox up in its folder, on the host) when none runs. "
                      "Only when the user asked for it.",
                      {"name": {"type": "string", "description": "the project as list_projects shows it"}}, ["name"]),
    "restart_project": ("Restart a project's devbox session (devbox restart in its folder: its container is made "
                        "again with the current settings, Claude continues). Only when the user asked for it.",
                        {"name": {"type": "string", "description": "the project as list_projects shows it"}}, ["name"]),
    "stop_project": ("Stop a project's running devbox session (devbox stop in its folder: its container stops, "
                     "start_project starts it again). Only when the user asked for it.",
                     {"name": {"type": "string", "description": "the project as list_projects shows it"}}, ["name"]),
}
UP_WAIT_S = 90


class Projects:
    """devbox-projects: the projects under a root folder, and `devbox up` for one that isn't running."""
    name = "devbox-projects"

    def __init__(self, root, devbox, own="", log=print):
        self.path = root
        self.devbox = devbox
        self.own = own
        self.log = log
        self.tools = PROJECTS_TOOLS
        self.instructions = (f"devbox projects under {root}: list them, and start, restart or stop one's devbox "
                             "session (devbox up, restart or stop on the host) when the user asks for it.")

    def scan(self):
        found = {}

        def subdirs(d):
            try:
                return sorted(e.path for e in os.scandir(d) if e.is_dir() and not e.name.startswith("."))
            except OSError:
                return []

        for d in subdirs(self.path):
            for p in [d, *subdirs(d)]:
                if os.path.isfile(os.path.join(p, ".devbox.conf")):
                    found[os.path.relpath(p, self.path)] = p
        return found

    def running(self):
        out = run(["docker", "ps", "--filter", "label=devbox=1", "--format", '{{.Label "devbox.project"}}'], self.path)
        return {os.path.realpath(p) for p in out.splitlines() if p}

    def find(self, name):
        if not isinstance(name, str) or not name.strip():
            raise ToolError("name: the project as list_projects shows it")
        found = self.scan()
        if name in found:
            return name, os.path.realpath(found[name])
        hits = [n for n in found if os.path.basename(n) == name]
        if len(hits) == 1:
            return hits[0], os.path.realpath(found[hits[0]])
        if hits:
            raise ToolError(f"{name} is more than one project: {', '.join(hits)}")
        raise ToolError(f"no project {name} under {self.path} (a folder with a .devbox.conf, two levels deep at most)")

    def list_projects(self, a):
        found, up = self.scan(), self.running()
        if not found:
            return f"no projects under {self.path}: a project is a folder with a .devbox.conf, two levels deep at most"
        on = {n for n, p in found.items() if os.path.realpath(p) in up}
        return "\n".join(f"{'▶' if n in on else '·'} {n}{' (running)' if n in on else ''}" for n in found)

    def up(self, name, path, verb):
        """devbox up or restart, which may build an image for minutes: detached, its output in the project."""
        logs = os.path.join(path, ".devbox", "logs")
        os.makedirs(logs, exist_ok=True)
        log = os.path.join(logs, "projects-up.log")
        # Held until devbox exits, by whichever devbox-projects server started it (the daemon's or a
        # PROJECTS_MCP one): a second start or restart meanwhile would run devbox up twice.
        lock = open(os.path.join(logs, "projects-up.lock"), "w")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with open(log, "w") as f:
                p = subprocess.Popen([self.devbox, verb], cwd=path, stdin=subprocess.DEVNULL, stdout=f,
                                     stderr=subprocess.STDOUT, start_new_session=True)
        except BlockingIOError:
            lock.close()
            raise ToolError(f"{name}: a devbox up or restart is still going there; its log: {log}")
        except OSError:
            lock.close()
            raise

        def release():
            p.wait()
            lock.close()
        try:
            code = p.wait(UP_WAIT_S)
        except subprocess.TimeoutExpired:
            threading.Thread(target=release, daemon=True).start()
            return f"{name}: devbox {verb} is still going after {UP_WAIT_S} s (an image build?); its log: {log}"
        lock.close()
        with open(log) as f:
            tail = "".join(f.readlines()[-20:]).strip()
        if code != 0:
            raise ToolError(f"{name}: devbox {verb} failed ({code}):\n{tail}")
        return f"{name}: {'started' if verb == 'up' else 'restarted'}\n{tail}"

    def start_project(self, a):
        name, path = self.find(a.get("name"))
        if path in self.running():
            return f"{name} is already running"
        return self.up(name, path, "up")

    def not_own(self, name, path, verb):
        # The server ends with its container: the call would die halfway, its answer lost.
        if self.own and path == self.own:
            raise ToolError(f"{name} is this session's own project: {verb} it from Telegram (/devbox {name} {verb}) "
                            "or the host (devbox " + verb + ")")
        return name, path

    def restart_project(self, a):
        return self.up(*self.not_own(*self.find(a.get("name")), "restart"), "restart")

    def stop_project(self, a):
        name, path = self.not_own(*self.find(a.get("name")), "stop")
        if path not in self.running():
            return f"{name} isn't running"
        return f"{name}: {run([self.devbox, 'stop'], path).strip()}"


def tool_list(tools):
    return [{"name": n, "description": d, "inputSchema": {"type": "object", "properties": p, "required": r}}
            for n, (d, p, r) in tools.items()]


def handle(project, msg, log):
    method, mid = msg.get("method"), msg.get("id")
    if mid is None:
        return None
    if method == "initialize":
        result = {"protocolVersion": (msg.get("params") or {}).get("protocolVersion", "2025-06-18"),
                  "capabilities": {"tools": {}},
                  "serverInfo": {"name": project.name, "version": "1"},
                  "instructions": project.instructions}
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": tool_list(project.tools)}
    elif method == "tools/call":
        p = msg.get("params") or {}
        name, args = p.get("name"), p.get("arguments") or {}
        if name not in project.tools:
            return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": f"unknown tool {name}"}}
        extra = None
        try:
            out, err = getattr(project, name)(args), False
            if isinstance(out, tuple):
                out, extra = out
        except ToolError as e:
            out, err = str(e), True
        except subprocess.TimeoutExpired as e:
            out, err = f"timed out: {' '.join(e.cmd[:3])}", True
        except (ValueError, KeyError, OSError) as e:   # gh's output not as expected, or git/gh missing
            out, err = f"{name}: {type(e).__name__}: {e}", True
        log(f"{name} {json.dumps({k: v for k, v in args.items() if k not in ('body', 'bundle', 'have')})[:300]}: "
            f"{'error' if err else 'ok'}")
        result = {"content": [{"type": "text", "text": out}], "isError": err}
        if extra is not None:
            result["devbox"] = extra
    else:
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"no method {method}"}}
    return {"jsonrpc": "2.0", "id": mid, "result": result}


def serve(args):
    lock = threading.Lock()

    def log(line):
        with lock:
            print(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {line}", flush=True)

    if args.cmd == "serve-jobs":
        project = Jobs(os.path.realpath(args.project), args.devbox, args.session, args.mode, log)
        what = f"jobs: {args.mode}"
    elif args.cmd == "serve-projects":
        project = Projects(os.path.realpath(args.root), args.devbox, args.own and os.path.realpath(args.own), log)
        what = "projects"
    else:
        project = Repos(os.path.realpath(args.project), [os.path.normpath(r) for r in args.repo], args.branches,
                        os.path.realpath(args.mirror), log, force=args.force == "on")
        what = f"pushes to: {args.branches}, forced: {args.force}" + "".join(f", repo {r}" for r in project.others)

    class Handler(socketserver.StreamRequestHandler):
        def handle(self):
            for raw in self.rfile:
                try:
                    msg = json.loads(raw)
                except ValueError:
                    continue
                if msg.get("method") == "devbox/ping":
                    reply = {"jsonrpc": "2.0", "id": msg.get("id"), "result": {"project": project.path}}
                else:
                    reply = handle(project, msg, log)
                if reply is not None:
                    self.wfile.write((json.dumps(reply) + "\n").encode())
                    self.wfile.flush()

    if os.path.exists(args.sock):
        os.unlink(args.sock)
    old = os.umask(0o077)
    server = socketserver.ThreadingUnixStreamServer(args.sock, Handler)
    os.umask(old)
    server.daemon_threads = True
    log(f"serving {project.path} on {args.sock}, {what}")

    def gone():   # the socket's folder goes with its container (devbox down, restart)
        while os.path.exists(args.sock):
            time.sleep(2)
        os._exit(0)

    threading.Thread(target=gone, daemon=True).start()
    server.serve_forever()


def ping(args):
    try:
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(3)
            s.connect(args.sock)
            s.sendall(b'{"jsonrpc":"2.0","id":1,"method":"devbox/ping"}\n')
            return 0 if b'"result"' in s.recv(4096) else 1
    except OSError:
        return 1


def local_git(*args, data=False, cwd=None):
    p = subprocess.run(["git", *args], capture_output=True, text=not data, cwd=cwd)
    if p.returncode != 0:
        raise ToolError(f"git {' '.join(args[:2])} failed: {(p.stderr.decode() if data else p.stderr).strip()[-1000:]}")
    return p.stdout


def checked_out(cwd=None):
    b = local_git("rev-parse", "--abbrev-ref", "HEAD", cwd=cwd).strip()
    if b == "HEAD":
        raise ToolError("no branch checked out (detached HEAD): give the branch")
    return b


def origin_tips(cwd=None):
    return local_git("for-each-ref", "--format=%(objectname)", "refs/remotes/origin/", cwd=cwd).split()


def origin_tip(b, cwd=None):
    """origin/b's commit as this repo last fetched it, the lease of a forced push or a delete; None without one."""
    p = subprocess.run(["git", "rev-parse", "--verify", "--quiet", f"refs/remotes/origin/{b}^{{commit}}"],
                       capture_output=True, text=True, cwd=cwd) if isinstance(b, str) else None
    return p.stdout.strip() if p and p.returncode == 0 else None


def bundle_of(rev, cwd=None):
    """A bundle of rev's commits that origin/* don't have, base64; None when there are none."""
    if local_git("rev-list", "--count", rev, "--not", "--remotes=origin", "--", cwd=cwd).strip() == "0":
        return None
    with tempfile.TemporaryDirectory() as d:
        path = os.path.join(d, "b.bundle")
        local_git("bundle", "create", "-q", path, rev, "--not", "--remotes=origin", cwd=cwd)
        with open(path, "rb") as f:
            return base64.b64encode(f.read()).decode()


def repo_dir(a):
    """Where the bridge runs git: the repo argument's folder, else where Claude runs (the project)."""
    r = a.get("repo")
    if r in (None, ""):
        return None
    if not isinstance(r, str) or not os.path.isdir(r):
        raise ToolError(f"repo: no folder {r!r} here")
    return r


def prepare(name, a):
    """The bridge's part of push, create_pr, fetch and delete_branch: what only the container's own repo knows."""
    a = dict(a)
    cwd = repo_dir(a)
    if name in ("push", "create_pr") and not a.get("branch"):
        a["branch"] = checked_out(cwd)
    if name == "push":
        b = a["branch"]
        p = subprocess.run(["git", "rev-parse", "--verify", "--quiet", f"refs/heads/{b}^{{commit}}"],
                           capture_output=True, text=True, cwd=cwd) if isinstance(b, str) else None
        a["sha"] = p.stdout.strip() if p and p.returncode == 0 else None
        if a["sha"]:
            a["bundle"] = bundle_of(f"refs/heads/{b}", cwd)
        if a["sha"] and a.get("force"):
            a["lease"] = origin_tip(b, cwd)
    if name == "delete_branch":
        a["lease"] = origin_tip(a.get("branch"), cwd)
    if name == "fetch":
        a["have"] = origin_tips(cwd)
    return a


def apply_fetch(extra, cwd=None):
    """origin/* in the container's repo := the host's, from the bundle the server sent."""
    refs = extra.get("refs") or {}
    if extra.get("bundle"):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "f.bundle")
            with open(path, "wb") as f:
                f.write(base64.b64decode(extra["bundle"]))
            local_git("bundle", "unbundle", path, cwd=cwd)
    cmds = [f"update {r} {c}" for r, c in refs.items()
            if r.startswith("refs/remotes/origin/") and SHA.fullmatch(c) and "\n" not in r]
    cmds += [f"delete {r}" for r in local_git("for-each-ref", "--format=%(refname)", "refs/remotes/origin/", cwd=cwd).split()
             if r not in refs and r != "refs/remotes/origin/HEAD"]
    p = subprocess.run(["git", "update-ref", "--stdin"], input="\n".join(cmds) + "\n", capture_output=True, text=True,
                       cwd=cwd)
    if p.returncode != 0:
        raise ToolError(f"updating origin/* failed: {p.stderr.strip()[-1000:]}")


def empty_server(name):
    for line in sys.stdin.buffer:
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        method, mid = msg.get("method"), msg.get("id")
        if mid is None:
            continue
        if method == "initialize":
            reply = {"result": {"protocolVersion": (msg.get("params") or {}).get("protocolVersion", "2025-06-18"),
                                "capabilities": {"tools": {}}, "serverInfo": {"name": name, "version": "1"},
                                "instructions": f"{name} is off in this container: no tools."}}
        elif method == "ping":
            reply = {"result": {}}
        elif method == "tools/list":
            reply = {"result": {"tools": []}}
        else:
            reply = {"error": {"code": -32601, "message": f"{name} is off in this container"}}
        sys.stdout.buffer.write((json.dumps({"jsonrpc": "2.0", "id": mid, **reply}) + "\n").encode())
        sys.stdout.buffer.flush()
    return 0


def bridge(args):
    """Relays Claude's stdio to the server, and outlives it: when the server restarts (an update,
    devbox restart, its watchdog), the bridge connects to the new one. Requests that were in flight
    get an error back; the server keeps no session state, so later calls just work.
    With --env, one config serves every container (VS Code's mcp.json sits on a volume they share):
    where the variable is unset, the feature is off there and the bridge is a server without tools."""
    if args.env:
        args.sock = os.environ.get(args.env, "")
        if not args.sock:
            return empty_server(args.name)
    elif not args.sock:
        print("bridge needs SOCK or --env VAR", file=sys.stderr)
        return 2
    lock = threading.Lock()
    out_lock = threading.Lock()
    state = {"sock": None, "closing": False}
    pending = set()
    ready = threading.Condition(lock)

    def emit(obj):
        with out_lock:
            sys.stdout.buffer.write((json.dumps(obj) + "\n").encode())
            sys.stdout.buffer.flush()

    def connect(wait):
        deadline = time.time() + wait
        while True:
            try:
                c = socket.socket(socket.AF_UNIX)
                c.connect(args.sock)
                return c
            except OSError as e:
                c.close()
                if time.time() >= deadline:
                    raise e
                time.sleep(0.5)

    def down():
        while True:
            with lock:
                c = state["sock"]
            f = c.makefile("rb")
            try:
                for line in f:
                    try:
                        mid = json.loads(line).get("id")
                    except ValueError:
                        mid = None
                    with lock:
                        pending.discard(mid)
                    with out_lock:
                        sys.stdout.buffer.write(line)
                        sys.stdout.buffer.flush()
            except ConnectionResetError:
                pass   # the server died after a send to it failed: gone, as at EOF
            with lock:
                lost, state["sock"] = list(pending), None
                pending.clear()
                if state["closing"]:
                    return
            for mid in lost:
                emit({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message":
                      f"{args.name}'s server on the host restarted during this call; call it again"}})
            try:
                c = connect(RECONNECT_S)
            except OSError as e:
                print(f"{args.name}: server on {args.sock} gone ({e}); on the host: devbox up", file=sys.stderr)
                os._exit(1)
            with lock:
                state["sock"] = c
                ready.notify_all()

    try:
        state["sock"] = connect(5)
    except OSError as e:
        print(f"{args.name}: no server on {args.sock} ({e}); on the host: devbox up", file=sys.stderr)
        return 1
    def tool_result(mid, text):
        return {"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": text}], "isError": True}}

    def local_call(msg):
        """push, create_pr, fetch and delete_branch: filled in from the container's repo, sent on a connection of their
        own, and fetch's reply applied to that repo before Claude gets it."""
        mid, p = msg.get("id"), msg.get("params") or {}
        try:
            p = {**p, "arguments": prepare(p.get("name"), p.get("arguments") or {})}
        except ToolError as e:
            return tool_result(mid, str(e))
        try:
            with connect(5) as c:
                c.sendall((json.dumps({**msg, "params": p}) + "\n").encode())
                reply = json.loads(c.makefile("rb").readline() or b"null")
        except (OSError, ValueError) as e:
            return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": f"devbox-gh: {e}"}}
        if not isinstance(reply, dict):
            return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": "devbox-gh: no reply"}}
        name = p.get("name")
        if name == "delete_branch" and isinstance(reply.get("result"), dict) and not reply["result"].get("isError"):
            try:
                local_git("update-ref", "-d", f"refs/remotes/origin/{p['arguments']['branch']}",
                          cwd=repo_dir(p["arguments"]))
            except ToolError as e:
                return tool_result(mid, f"deleted on GitHub, but origin/* here wasn't updated (fetch): {e}")
        extra = (reply.get("result") or {}).pop("devbox", None)
        if extra is not None and not reply["result"].get("isError"):
            try:
                apply_fetch(extra, repo_dir(p["arguments"]))
            except (ToolError, ValueError) as e:
                return tool_result(mid, f"fetched on the host, but: {e}")
        return reply

    reader = threading.Thread(target=down, daemon=True)
    reader.start()
    for line in sys.stdin.buffer:
        try:
            msg = json.loads(line)
            mid = msg.get("id")
        except ValueError:
            continue
        if msg.get("method") == "tools/call" and (msg.get("params") or {}).get("name") in ("push", "create_pr", "fetch", "delete_branch"):
            emit(local_call(msg))
            continue
        with lock:
            if not ready.wait_for(lambda: state["sock"] is not None, RECONNECT_S):
                if mid is not None:
                    emit({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": f"{args.name}'s server is down"}})
                continue
            if mid is not None:
                pending.add(mid)
            try:
                state["sock"].sendall(line)
            except OSError:
                # The server is gone, though down() may not have seen it yet: this line never reached it,
                # so it waits for the new server instead of getting down()'s "restarted during this call".
                pending.discard(mid)
                old = state["sock"]
                if not ready.wait_for(lambda: state["sock"] not in (None, old), RECONNECT_S):
                    if mid is not None:
                        emit({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": f"{args.name}'s server is down"}})
                    continue
                if mid is not None:
                    pending.add(mid)
                try:
                    state["sock"].sendall(line)
                except OSError:
                    pass   # down() sees the socket close, answers this call and reconnects
    with lock:
        state["closing"] = True
        if state["sock"] is not None:
            state["sock"].shutdown(socket.SHUT_WR)
    reader.join()   # the replies to what was sent
    return 0


def main():
    ap = argparse.ArgumentParser(prog="devbox-gh-mcp")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("serve")
    p.add_argument("--project", required=True)
    p.add_argument("--sock", required=True)
    p.add_argument("--mirror", required=True)
    # Unused: a watchdog started by an older devbox still passes it when it restarts the server.
    p.add_argument("--origin", default="")
    p.add_argument("--branches", default="feat/* fix/* claude/*")
    p.add_argument("--force", choices=["on", "off"], default="on")
    p.add_argument("--repo", action="append", default=[], help="a git repo among RW_MOUNTS: its PRs, too")
    p = sub.add_parser("serve-jobs")
    p.add_argument("--project", required=True)
    p.add_argument("--sock", required=True)
    p.add_argument("--devbox", required=True)
    p.add_argument("--session", default="")
    p.add_argument("--mode", choices=["restart", "on"], default="restart")
    p = sub.add_parser("serve-projects")
    p.add_argument("--root", required=True)
    p.add_argument("--sock", required=True)
    p.add_argument("--devbox", required=True)
    p.add_argument("--own", default="", help="the project of the container it serves: no restart or stop of it")
    p = sub.add_parser("bridge")
    p.add_argument("--name", default="devbox-gh")
    p.add_argument("--env", help="read the socket path from this variable; unset: a server without tools")
    p.add_argument("sock", nargs="?")
    sub.add_parser("ping").add_argument("sock")
    args = ap.parse_args()
    return {"serve": serve, "serve-jobs": serve, "serve-projects": serve, "bridge": bridge, "ping": ping}[args.cmd](args) or 0


if __name__ == "__main__":
    sys.exit(main())
