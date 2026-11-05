#!/usr/bin/python3
"""Pull requests for one project, from inside its devbox container, without credentials in it.

  gh-mcp.py serve --project DIR --sock PATH [--branches 'feat/* fix/* claude/*']
                     on the host: an MCP server on a unix socket that runs git push and gh with
                     your own login, for DIR's origin repo only
  gh-mcp.py bridge PATH
                     in the container (devbox-gh-mcp): Claude's stdio MCP server, relayed to PATH
  gh-mcp.py ping PATH
                     exit 0 when a server answers on PATH

Each tool is a fixed git/gh command with checked arguments: pushes go only to branches matching
--branches, never to master, main or the repo's default branch, and never forced; there is no
merge, close or other repo. Git hooks don't run on the host (core.hooksPath=/dev/null).
"""
import argparse
import fnmatch
import json
import os
import re
import socket
import socketserver
import subprocess
import sys
import threading
import time

PROTECTED = {"master", "main"}
LOG_LINES = 150
RECONNECT_S = 60
FAILED = ("failure", "timed_out", "startup_failure")
ERRORS = re.compile(r"\bFAIL|\berror\b|\bfailed\b|Traceback|\bpanic", re.I)


class ToolError(Exception):
    pass


def run(args, project, stdin=None, timeout=120):
    p = subprocess.run(args, cwd=project, input=stdin, capture_output=True, text=True, timeout=timeout)
    if p.returncode != 0:
        raise ToolError(f"{' '.join(args[:3])} failed ({p.returncode}): {(p.stderr or p.stdout).strip()[-2000:]}")
    return p.stdout


def github_repo(url):
    m = re.match(r"^(?:git@github\.com:|ssh://git@github\.com/|https://github\.com/)([\w.-]+)/([\w.-]+?)(?:\.git)?/?$", url)
    if not m:
        raise ToolError(f"origin is not a GitHub repo: {url}")
    return f"{m.group(1)}/{m.group(2)}"


def positive(n, what="number"):
    if not isinstance(n, int) or isinstance(n, bool) or n <= 0:
        raise ToolError(f"{what} must be a positive integer")
    return n


def text(v, what, limit=65000):
    if not isinstance(v, str) or not v.strip():
        raise ToolError(f"{what} must be a non-empty string")
    if len(v) > limit:
        raise ToolError(f"{what} is longer than {limit} characters")
    return v


class Project:
    def __init__(self, path, branches):
        self.path = path
        self.patterns = branches.split()
        self._default = {}

    def git(self, *args, **kw):
        return run(["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", *args], self.path, **kw)

    def gh(self, *args, **kw):
        return run(["gh", *args], self.path, **kw)

    def repo(self):
        return github_repo(self.git("config", "--get", "remote.origin.url").strip())

    def default_branch(self):
        r = self.repo()
        if r not in self._default:
            self._default[r] = self.gh("repo", "view", r, "--json", "defaultBranchRef",
                                       "-q", ".defaultBranchRef.name").strip()
        return self._default[r]

    def branch(self, name):
        if name is None:
            name = self.git("rev-parse", "--abbrev-ref", "HEAD").strip()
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
        b = self.branch(a.get("branch"))
        self.git("rev-parse", "--verify", "--quiet", f"refs/heads/{b}")
        p = subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "push",
                            "--no-verify", "--porcelain", "origin", f"refs/heads/{b}:refs/heads/{b}"],
                           cwd=self.path, capture_output=True, text=True, timeout=300)
        out = (p.stdout + p.stderr).strip()
        if p.returncode != 0:
            raise ToolError(f"push of {b} refused or failed (force-push is never done; rebase on the "
                            f"remote branch instead):\n{out[-2000:]}")
        return f"pushed {b} to {self.repo()}\n{out[-1000:]}"

    def fetch(self, a):
        self.git("fetch", "--no-recurse-submodules", "origin", timeout=300)
        return f"fetched {self.repo()} into origin/*"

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


S, I, B = {"type": "string"}, {"type": "integer"}, {"type": "boolean"}
BRANCH = {"type": "string", "description": "branch name; default: the checked-out branch"}
TOOLS = {
    "push": ("Push a local branch to the project's origin on GitHub (never forced; never master, main or "
             "the default branch; only branches matching the allowed patterns).", {"branch": BRANCH}, []),
    "fetch": ("git fetch origin on the host (the container has no credentials): updates origin/* "
              "so you can rebase or merge on the remote branch.", {}, []),
    "create_pr": ("Open a pull request from a pushed branch. Returns its number and URL.",
                  {"branch": BRANCH, "title": S, "body": S, "base": {"type": "string", "description": "default: the repo's default branch"},
                   "draft": B}, ["title"]),
    "update_pr": ("Change a pull request's title and/or description (the whole body is replaced).",
                  {"number": I, "title": S, "body": S}, ["number"]),
    "comment": ("Add a comment to a pull request.", {"number": I, "body": S}, ["number", "body"]),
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


def tool_list():
    return [{"name": n, "description": d, "inputSchema": {"type": "object", "properties": p, "required": r}}
            for n, (d, p, r) in TOOLS.items()]


def handle(project, msg, log):
    method, mid = msg.get("method"), msg.get("id")
    if mid is None:
        return None
    if method == "initialize":
        result = {"protocolVersion": (msg.get("params") or {}).get("protocolVersion", "2025-06-18"),
                  "capabilities": {"tools": {}},
                  "serverInfo": {"name": "devbox-gh", "version": "1"},
                  "instructions": f"Pull requests for {project.path}'s GitHub origin, with the user's login "
                                  "on the host. Commit in the container, then push and open or update PRs with "
                                  "these tools."}
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": tool_list()}
    elif method == "tools/call":
        p = msg.get("params") or {}
        name, args = p.get("name"), p.get("arguments") or {}
        if name not in TOOLS:
            return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": f"unknown tool {name}"}}
        try:
            out, err = getattr(project, name)(args), False
        except ToolError as e:
            out, err = str(e), True
        except subprocess.TimeoutExpired as e:
            out, err = f"timed out: {' '.join(e.cmd[:3])}", True
        except (ValueError, KeyError, OSError) as e:   # gh's output not as expected, or git/gh missing
            out, err = f"{name}: {type(e).__name__}: {e}", True
        log(f"{name} {json.dumps({k: v for k, v in args.items() if k != 'body'})[:300]}: {'error' if err else 'ok'}")
        result = {"content": [{"type": "text", "text": out}], "isError": err}
    else:
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"no method {method}"}}
    return {"jsonrpc": "2.0", "id": mid, "result": result}


def serve(args):
    project = Project(os.path.realpath(args.project), args.branches)
    lock = threading.Lock()

    def log(line):
        with lock:
            print(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {line}", flush=True)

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
    log(f"serving {project.path} on {args.sock}, pushes to: {args.branches}")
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


def bridge(args):
    """Relays Claude's stdio to the server, and outlives it: when the server restarts (an update,
    devbox restart, its watchdog), the bridge connects to the new one. Requests that were in flight
    get an error back; the server keeps no session state, so later calls just work."""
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
            with lock:
                lost, state["sock"] = list(pending), None
                pending.clear()
                if state["closing"]:
                    return
            for mid in lost:
                emit({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message":
                      "devbox-gh's server on the host restarted during this call; call it again"}})
            try:
                c = connect(RECONNECT_S)
            except OSError as e:
                print(f"devbox-gh: server on {args.sock} gone ({e}); on the host: devbox up", file=sys.stderr)
                os._exit(1)
            with lock:
                state["sock"] = c
                ready.notify_all()

    try:
        state["sock"] = connect(5)
    except OSError as e:
        print(f"devbox-gh: no server on {args.sock} ({e}); on the host: devbox up (GH_PR=on)", file=sys.stderr)
        return 1
    reader = threading.Thread(target=down, daemon=True)
    reader.start()
    for line in sys.stdin.buffer:
        try:
            mid = json.loads(line).get("id")
        except ValueError:
            continue
        with lock:
            if not ready.wait_for(lambda: state["sock"] is not None, RECONNECT_S):
                if mid is not None:
                    emit({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": "devbox-gh's server is down"}})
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
    p.add_argument("--branches", default="feat/* fix/* claude/*")
    for c in ("bridge", "ping"):
        sub.add_parser(c).add_argument("sock")
    args = ap.parse_args()
    return {"serve": serve, "bridge": bridge, "ping": ping}[args.cmd](args) or 0


if __name__ == "__main__":
    sys.exit(main())
