#!/usr/bin/env bash
# devbox-gh (gh-mcp.py): the host server and the container's bridge, against a stub gh and a local
# bare repo as origin's push URL (a global insteadOf, which the server's own repo copy follows).
. "$(dirname "$0")/lib.sh"
echo "test_gh_mcp"
command -v python3 >/dev/null || { echo "  skip: no python3"; exit 0; }
GHMCP="$ROOT/gh-mcp.py"

mkdir -p "$T/bin" "$T/s"
git init -q --bare "$T/origin.git"
p="$T/proj"; git init -q -b master "$p"; cd "$p" || exit 1
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git remote add origin https://github.com/o/r.git; git config --global url."$T/origin.git".insteadOf https://github.com/o/r.git
git push -q origin master 2>/dev/null
git checkout -q -b feat/x; git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
sha="$(git rev-parse HEAD)"
printf '#!/bin/sh\ntouch %s/hook-ran\n' "$T" > .git/hooks/pre-push; chmod +x .git/hooks/pre-push

export GH_LOG="$T/gh.log" SHA="$sha"
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
{ echo "gh $*"; [ -t 0 ] || sed 's/^/  stdin: /'; } >> "$GH_LOG"
case "$*" in
  "repo view"*) echo master ;;
  "pr create"*) echo "https://github.com/o/r/pull/7" ;;
  "pr view 7 -R o/r --json headRefName,headRefOid") echo "{\"headRefName\":\"feat/x\",\"headRefOid\":\"$SHA\"}" ;;
  "run list"*) echo "[{\"databaseId\":11,\"name\":\"CI\",\"status\":\"completed\",\"conclusion\":\"failure\",\"headSha\":\"$SHA\",\"url\":\"u\"},
                     {\"databaseId\":12,\"name\":\"old\",\"status\":\"completed\",\"conclusion\":\"failure\",\"headSha\":\"other\",\"url\":\"u\"}]" ;;
  "run view 11"*) { echo "  FAIL early test"; seq 1 300 | sed 's/^/log line /'; } ;;
  "run view"*) echo "wrong run" ;;
  "api --paginate repos/o/r/labels"*) printf 'bug\nagent-authored\n' ;;
  "api --paginate repos/o/m/labels"*) printf 'agent-authored\n' ;;
  "api repos/o/r/pulls?state=open&head=o:feat/open "*) echo 9 ;;
esac
EOF
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH"

sock="$T/s/sock"
mirror="$T/mirror/r.git"; mkdir -p "$T/mirror"
python3 -I "$GHMCP" serve --project "$p" --sock "$sock" --branches 'feat/* fix/*' --mirror "$mirror" >"$T/serve.log" 2>&1 &
srv=$!; trap 'kill $srv 2>/dev/null; rm -rf "$T"' EXIT
for _ in $(seq 50); do python3 -I "$GHMCP" ping "$sock" && break; sleep 0.1; done
python3 -I "$GHMCP" ping "$sock" && ok "server answers ping" || fail "server answers ping"
eq "socket: yours only" "$(stat -c %a "$sock")" 700

# One MCP session through the bridge: initialize, then each message given; prints the replies.
mcp() {
  { echo '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    echo '{"jsonrpc":"2.0","method":"notifications/initialized"}'
    printf '%s\n' "$@"; } | python3 -I "$GHMCP" bridge "$sock"
}
call() {   # call TOOL ARGS_JSON → the tool's text, prefixed "ERROR: " when isError
  mcp "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}" \
    | python3 -c 'import json,sys
for l in sys.stdin:
    m = json.loads(l)
    if m.get("id") == 1:
        r = m["result"]; print(("ERROR: " if r["isError"] else "") + r["content"][0]["text"])'
}

out="$(mcp '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')"
has "initialize: server name" "$out" '"name": "devbox-gh"'
eq "tools listed" "$(sed -n 2p <<<"$out" | python3 -c 'import json,sys; print(" ".join(t["name"] for t in json.load(sys.stdin)["result"]["tools"]))')" \
  "push fetch delete_branch create_pr update_pr comment add_labels list_prs pr_status ci_logs rerun_ci review_comments reply_review_comment"

has "push: current branch" "$(call push '{}')" "pushed feat/x to o/r"
eq "push: on origin" "$(git --git-dir="$T/origin.git" rev-parse feat/x)" "$sha"
[ ! -e "$T/hook-ran" ] && ok "push: hooks don't run on the host" || fail "push: hooks don't run on the host"
# What the container can write in .git doesn't reach the host's git: a .git/commondir pointing at
# a config with its own core.sshCommand and remote (the real .git/config is read-only in devbox).
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m y; sha2="$(git rev-parse HEAD)"
cp -r .git "$T/evil"; git config -f "$T/evil/config" core.sshCommand "touch $T/host-ran #"
git config -f "$T/evil/config" remote.origin.url git@github.com:attacker/other.git
echo "$T/evil" > .git/commondir
has "push: a .git/commondir doesn't redirect it" "$(call push '{"branch":"feat/x"}')" "pushed feat/x to o/r"
rm .git/commondir
[ ! -e "$T/host-ran" ] && ok "push: the container's git config never runs on the host" || fail "push: the container's git config never runs on the host"
eq "push: new commits arrive" "$(git --git-dir="$T/origin.git" rev-parse feat/x)" "$sha2"
sha="$sha2"
has "push: no such branch" "$(call push '{"branch":"feat/none"}')" "ERROR: no local branch feat/none"
has "push: an old bridge's call refused" "$(python3 -c 'import json,socket,sys
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
s.sendall(b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"push\",\"arguments\":{\"branch\":\"feat/x\"}}}\n")
print(json.loads(s.makefile().readline())["result"]["content"][0]["text"])' "$sock")" "older than the host's devbox"
has "push: master refused" "$(call push '{"branch":"master"}')" "ERROR: master is protected"
has "push: main refused" "$(call push '{"branch":"main"}')" "ERROR: main is protected"
has "push: other pattern refused" "$(call push '{"branch":"exp/y"}')" "doesn't match the branches devbox may push (feat/* fix/*)"
has "push: odd name refused" "$(call push '{"branch":"feat/../x"}')" "ERROR: not a branch name"
has "push: option as name refused" "$(call push '{"branch":"--force"}')" "ERROR: not a branch name"
git checkout -q -b feat/z master; git -c user.name=t -c user.email=t@t commit -q --allow-empty -m z
git branch -q -f feat/x feat/z
has "push: not forced unasked" "$(call push '{"branch":"feat/x"}')" "ERROR: push of feat/x refused or failed"
eq "push: origin unchanged" "$(git --git-dir="$T/origin.git" rev-parse feat/x)" "$sha"
# force: only over the remote branch as this repo last fetched it, and never the protected branches.
git update-ref refs/remotes/origin/feat/x "$(git rev-parse master)"
has "push force: a stale origin/* refused" "$(call push '{"branch":"feat/x","force":true}')" "ERROR: forced push of feat/x refused or failed"
eq "push force: origin unchanged" "$(git --git-dir="$T/origin.git" rev-parse feat/x)" "$sha"
git update-ref -d refs/remotes/origin/feat/x
has "push force: no origin/* refused" "$(call push '{"branch":"feat/x","force":true}')" "ERROR: a forced push replaces origin/feat/x as you last fetched it"
has "push force: master refused" "$(call push '{"branch":"master","force":true}')" "ERROR: master is protected"
git update-ref refs/remotes/origin/feat/x "$sha"
has "push force: the rewritten branch" "$(call push '{"branch":"feat/x","force":true}')" "force-pushed feat/x to o/r"
sha="$(git rev-parse feat/z)"
eq "push force: on origin" "$(git --git-dir="$T/origin.git" rev-parse feat/x)" "$sha"
git update-ref -d refs/remotes/origin/feat/x
has "fetch" "$(call fetch '{}')" "fetched o/r"
eq "fetch: origin/* updated" "$(git rev-parse origin/feat/x)" "$sha"
# Someone else pushes a branch with a new commit and deletes one: fetch brings both into origin/*.
git clone -q "$T/origin.git" "$T/other"
git -C "$T/other" checkout -q -b feat/theirs; git -C "$T/other" -c user.name=t -c user.email=t@t commit -q --allow-empty -m theirs
git -C "$T/other" push -q origin feat/theirs; theirs="$(git -C "$T/other" rev-parse HEAD)"
git --git-dir="$T/origin.git" branch -q gone master; call fetch '{}' >/dev/null
git --git-dir="$T/origin.git" branch -q -D gone
has "fetch: again" "$(call fetch '{}')" "fetched o/r"
eq "fetch: another's branch and commit" "$(git rev-parse origin/feat/theirs 2>&1)" "$theirs"
git cat-file -e "$theirs" && ok "fetch: its objects arrive" || fail "fetch: its objects arrive"
git rev-parse --verify -q origin/gone >/dev/null && fail "fetch: a deleted branch goes" || ok "fetch: a deleted branch goes"
has "fetch: nothing new" "$(call fetch '{}')" "fetched o/r"

# delete_branch: only push's branches, as origin/* was at the last fetch, and none with an open PR.
git branch -q feat/del master; git branch -q feat/open master
call push '{"branch":"feat/del"}' >/dev/null; call push '{"branch":"feat/open"}' >/dev/null
has "delete_branch: no origin/* refused" "$(call delete_branch '{"branch":"feat/del"}')" "ERROR: no origin/feat/del here: fetch first"
call fetch '{}' >/dev/null
has "delete_branch: master refused" "$(call delete_branch '{"branch":"master"}')" "ERROR: master is protected"
has "delete_branch: main refused" "$(call delete_branch '{"branch":"main"}')" "ERROR: main is protected"
has "delete_branch: other patterns refused" "$(call delete_branch '{"branch":"other"}')" "ERROR: other doesn't match the branches"
has "delete_branch: an open PR's head refused" "$(call delete_branch '{"branch":"feat/open"}')" "ERROR: feat/open is the head of open PR #9"
git --git-dir="$T/origin.git" rev-parse -q --verify feat/open >/dev/null && ok "delete_branch: open PR's branch stays" || fail "delete_branch: open PR's branch stays"
git update-ref refs/remotes/origin/feat/del "$sha"
has "delete_branch: a stale origin/* refused" "$(call delete_branch '{"branch":"feat/del"}')" "ERROR: deleting feat/del refused or failed"
git --git-dir="$T/origin.git" rev-parse -q --verify feat/del >/dev/null && ok "delete_branch: stale, stays" || fail "delete_branch: stale, stays"
git update-ref refs/remotes/origin/feat/del "$(git rev-parse master)"
has "delete_branch" "$(call delete_branch '{"branch":"feat/del"}')" "deleted feat/del on o/r"
git --git-dir="$T/origin.git" rev-parse -q --verify feat/del >/dev/null && fail "delete_branch: gone on origin" || ok "delete_branch: gone on origin"
git rev-parse -q --verify origin/feat/del >/dev/null && fail "delete_branch: origin/* updated" || ok "delete_branch: origin/* updated"

: > "$GH_LOG"
out="$(call create_pr '{"branch":"feat/z","title":"T","body":"line1\nline2"}')"
eq "create_pr: number and url" "$out" '{"number": 7, "url": "https://github.com/o/r/pull/7"}'
has "create_pr: this repo, default base" "$(cat "$GH_LOG")" "gh pr create -R o/r --head feat/z --base master --title T --body-file -"
has "create_pr: body on stdin" "$(cat "$GH_LOG")" "  stdin: line2"
has "create_pr: master as head refused" "$(call create_pr '{"branch":"master","title":"T"}')" "ERROR: master is protected"

has "update_pr: needs a field" "$(call update_pr '{"number":7}')" "ERROR: give a title, a body or both"
has "update_pr: number checked" "$(call update_pr '{"number":"7; rm -rf /","title":"x"}')" "ERROR: number must be a positive integer"
: > "$GH_LOG"; call update_pr '{"number":7,"body":"- [x] done"}' >/dev/null
has "update_pr: body replaced (REST)" "$(cat "$GH_LOG")" "gh api -X PATCH repos/o/r/pulls/7 --silent -F body=@-"
has "update_pr: body on stdin" "$(cat "$GH_LOG")" "  stdin: - [x] done"
: > "$GH_LOG"; call update_pr '{"number":7,"title":"New"}' >/dev/null
has "update_pr: title" "$(cat "$GH_LOG")" "gh api -X PATCH repos/o/r/pulls/7 --silent -f title=New"
: > "$GH_LOG"; call update_pr '{"number":"7","title":"New"}' >/dev/null
has "update_pr: number as a string of digits (other models send it so)" "$(cat "$GH_LOG")" "gh api -X PATCH repos/o/r/pulls/7 --silent -f title=New"
has "update_pr: a non-ASCII digit refused" "$(call update_pr '{"number":"²","title":"x"}')" "ERROR: number must be a positive integer"

has "add_labels: needs a list" "$(call add_labels '{"number":7,"labels":"bug"}')" "ERROR: labels must be a non-empty list"
: > "$GH_LOG"; out="$(call add_labels '{"number":7,"labels":["agent-authored","new"]}')"
has "add_labels: only the repo's labels" "$out" "ERROR: not labels of o/r: new (it has: bug, agent-authored)"
eq "add_labels: none added then" "$(grep -c 'POST' "$GH_LOG" || true)" 0
has "add_labels: added" "$(call add_labels '{"number":7,"labels":["agent-authored","bug"]}')" "added agent-authored, bug to PR #7"
has "add_labels: REST, each label" "$(cat "$GH_LOG")" "gh api -X POST repos/o/r/issues/7/labels --silent -f labels[]=agent-authored -f labels[]=bug"

out="$(call ci_logs '{"number":7}')"
has "ci_logs: the head commit's run" "$out" "CI: completed failure u"
eq "ci_logs: other commits' runs left out" "$(grep -c 'old:' <<<"$out" || true)" 0
has "ci_logs: last lines" "$out" "log line 300"
eq "ci_logs: only the tail" "$(grep -c 'log line' <<<"$out")" 150
has "ci_logs: an error above the tail" "$out" "  FAIL early test"

: > "$GH_LOG"; out="$(call rerun_ci '{"number":7}')"
has "rerun_ci: the head commit's failed run" "$out" "re-running the failed jobs of CI: u"
has "rerun_ci: only its failed jobs" "$(cat "$GH_LOG")" "gh run rerun 11 -R o/r --failed"
eq "rerun_ci: other commits' runs left alone" "$(grep -c 'run rerun 12' "$GH_LOG" || true)" 0

has "unknown tool" "$(mcp '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"merge","arguments":{}}}')" "unknown tool merge"
has "calls logged without bodies" "$(cat "$p/../serve.log")" 'update_pr {"number": 7}: ok'

# The origin is the project's .git/config's at each call. None at devbox up (git init, the remote added
# later) or not GitHub's: every tool refuses, until it is one. Another than the mirror's: refused, never repointed.
git init -q "$T/late"; s3="$T/s/sock3"
python3 -I "$GHMCP" serve --project "$T/late" --sock "$s3" --mirror "$T/mirror/late.git" >>"$T/serve.log" 2>&1 &
late=$!; for _ in $(seq 50); do python3 -I "$GHMCP" ping "$s3" && break; sleep 0.1; done
has "no origin: the error says what it read, and where" "$(sock="$s3" call list_prs '{}')" \
  "ERROR: origin is not a GitHub repo: '' (read from $T/late/.git/config)"
git -C "$T/late" remote add origin "$T/origin.git"
has "non-GitHub origin refused" "$(sock="$s3" call list_prs '{}')" \
  "ERROR: origin is not a GitHub repo: '$T/origin.git' (read from $T/late/.git/config)"
git -C "$T/late" remote set-url origin https://github.com/o/r.git
case "$(sock="$s3" call list_prs '{}')" in ERROR*) fail "origin added after up: the next call works" ;; *) ok "origin added after up: the next call works" ;; esac
eq "origin added after up: the mirror gets it" "$(git --git-dir="$T/mirror/late.git" config remote.origin.url)" https://github.com/o/r.git
git -C "$T/late" remote set-url origin https://github.com/o/new.git
has "a changed origin refused" "$(sock="$s3" call list_prs '{}')" "ERROR: the project's origin is now https://github.com/o/new.git"
eq "the mirror keeps its origin" "$(git --git-dir="$T/mirror/late.git" config remote.origin.url)" https://github.com/o/r.git
kill "$late"; wait "$late" 2>/dev/null || true

# --repo (RW_MOUNTS that are git repos): the tools take repo, its path; the bridge runs git there, not in the project.
git init -q --bare "$T/morigin.git"; m="$T/mnt"; git init -q -b master "$m"
git -C "$m" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$m" remote add origin https://github.com/o/m.git; git config --global url."$T/morigin.git".insteadOf https://github.com/o/m.git
git -C "$m" push -q origin master 2>/dev/null
git -C "$m" checkout -q -b feat/m; git -C "$m" -c user.name=t -c user.email=t@t commit -q --allow-empty -m m
s4="$T/s/sock4"
python3 -I "$GHMCP" serve --project "$p" --sock "$s4" --branches 'feat/*' --mirror "$T/mirror/r4.git" --repo "$m/" >>"$T/serve.log" 2>&1 &
rsrv=$!; for _ in $(seq 50); do python3 -I "$GHMCP" ping "$s4" && break; sleep 0.1; done
out="$(sock="$s4" mcp '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')"
eq "repo: every tool takes it" "$(sed -n 2p <<<"$out" | python3 -c 'import json,sys; print(sorted({"repo" in t["inputSchema"]["properties"] for t in json.load(sys.stdin)["result"]["tools"]}))')" "[True]"
has "repo: named in the instructions" "$(sed -n 1p <<<"$out")" "$m"
has "repo: push of its checked-out branch" "$(sock="$s4" call push "{\"repo\":\"$m\"}")" "pushed feat/m to o/m"
eq "repo: on its origin" "$(git --git-dir="$T/morigin.git" rev-parse feat/m)" "$(git -C "$m" rev-parse feat/m)"
[ -d "$T/mirror/r4.repos" ] && ok "repo: a mirror of its own" || fail "repo: a mirror of its own"
has "repo: fetch" "$(sock="$s4" call fetch "{\"repo\":\"$m\"}")" "fetched o/m"
eq "repo: fetch updates its origin/*" "$(git -C "$m" rev-parse origin/feat/m)" "$(git -C "$m" rev-parse feat/m)"
git rev-parse -q --verify origin/feat/m >/dev/null && fail "repo: fetch leaves the project's origin/*" || ok "repo: fetch leaves the project's origin/*"
: > "$GH_LOG"; sock="$s4" call create_pr "{\"repo\":\"$m\",\"title\":\"T\"}" >/dev/null
has "repo: create_pr on its GitHub repo" "$(cat "$GH_LOG")" "pr create -R o/m --head feat/m --base master"
: > "$GH_LOG"; sock="$s4" call add_labels "{\"repo\":\"$m\",\"number\":7,\"labels\":[\"agent-authored\"]}" >/dev/null
has "repo: add_labels on its GitHub repo" "$(cat "$GH_LOG")" "api -X POST repos/o/m/issues/7/labels"
has "repo: default the project" "$(sock="$s4" call push '{"branch":"feat/x"}')" "pushed feat/x to o/r"
has "repo: another folder refused" "$(sock="$s4" call list_prs "{\"repo\":\"$T/late\"}")" "ERROR: repo: not one devbox-gh serves"
has "repo: without --repo refused" "$(call list_prs "{\"repo\":\"$m\"}")" "ERROR: repo: not one devbox-gh serves"
kill "$rsrv"; wait "$rsrv" 2>/dev/null || true

has "bridge without a server" "$(python3 -I "$GHMCP" bridge "$T/s/none" </dev/null 2>&1 || true)" "no server on $T/s/none"

# --env VAR (VS Code's shared mcp.json): the socket from the container's env; unset: a server without tools.
envmcp() {
  { echo '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    echo '{"jsonrpc":"2.0","method":"notifications/initialized"}'
    echo '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
    echo '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_prs","arguments":{}}}'; } \
    | python3 -I "$GHMCP" bridge --name devbox-jobs --env DEVBOX_T_SOCK
}
out="$(DEVBOX_T_SOCK="$sock" envmcp)"
has "bridge --env: relays to the socket in the variable" "$out" '"name": "list_prs"'
out="$(env -u DEVBOX_T_SOCK bash -c "$(declare -f envmcp); GHMCP='$GHMCP' envmcp" 2>&1; echo "rc=$?")"
eq "bridge --env unset: initialize, no tools, calls refused, exit 0" "$(python3 -c 'import json,sys
r = {}
for l in sys.stdin:
    if l.startswith("rc="): r["rc"] = l.strip(); continue
    m = json.loads(l); r[m["id"]] = m
print(r[0]["result"]["serverInfo"]["name"], r[1]["result"]["tools"], r[2]["error"]["message"], r["rc"])' <<<"$out")" \
  "devbox-jobs [] devbox-jobs is off in this container rc=0"
has "bridge without SOCK or --env" "$(python3 -I "$GHMCP" bridge </dev/null 2>&1; echo "rc=$?")" "rc=2"

# One bridge (one Claude session) across a server restart: the next call reaches the new server.
coproc BR { python3 -I "$GHMCP" bridge "$sock" 2>"$T/bridge.err"; }
ask() { echo "{\"jsonrpc\":\"2.0\",\"id\":$1,\"method\":\"tools/list\"}" >&"${BR[1]}"; read -r -t 20 reply <&"${BR[0]}"; echo "$reply"; }
has "bridge: before the restart" "$(ask 1)" '"id": 1, "result"'
kill "$srv"; wait "$srv" 2>/dev/null || [ $? = 143 ]   # SIGTERM
python3 -I "$GHMCP" serve --project "$p" --sock "$sock" --mirror "$mirror" --force off >>"$T/serve.log" 2>&1 &
srv=$!
has "bridge: after the restart, same session" "$(ask 2)" '"id": 2, "result"'
br_pid="$BR_PID" br_in="${BR[1]}"; exec {br_in}>&-; rc=0; wait "$br_pid" || rc=$?
eq "bridge: exits when Claude closes it" "$rc" 0
has "push default branches: master still refused" "$(cd "$p" && call push '{"branch":"master"}')" "ERROR: master is protected"
has "push default branches: any other name allowed" "$(cd "$p" && call push '{"branch":"ML-1/x"}')" "ERROR: no local branch ML-1/x"
has "push force: refused by a server with --force off" "$(cd "$p" && call push '{"branch":"feat/x","force":true}')" "ERROR: forced pushes are turned off for this project (GH_FORCE_PUSH=off)"
# devbox wiring (stub docker): up starts the server and mounts only its folder; down stops it.
mkdir -p "$T/dbin"; export PATH="$T/dbin:$PATH"
cat > "$T/dbin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "inspect "*) exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/dbin/docker"; export STUB_LOG="$T/docker.log"
mkdir -p "$T/box"; cd "$T/box" || exit 1; git init -q; touch README.md
git remote add origin https://github.com/o/r.git
mkdir -p "$T/plain"; printf 'GPUS=none\nGH_PR=on\nRW_MOUNTS=("%s" "%s")\n' "$m" "$T/plain" > .devbox.conf
"$DEVBOX" up >/dev/null 2>&1 || fail "up with GH_PR=on"
d="$HOME/.devbox/gh/box"
run="$(grep -- '--name box ' "$STUB_LOG" || true)"
has "up: socket path for Claude" "$run" "DEVBOX_GH_SOCK=$d/sock"
has "up: only the socket's folder mounted" "$run" "-v $d:$d "
python3 -I "$GHMCP" ping "$d/sock" && ok "up: server running" || fail "up: server running"
has "up: its repo copy outside what's mounted" "$(pgrep -af -- "--sock $d/sock" | grep -v bash)" \
  "--mirror $HOME/.devbox/gh-mirror/box.git --force on --repo $m"
case "$(pgrep -af -- "--sock $d/sock" | grep -v bash)" in *"--repo $T/plain"*) fail "up: an RW mount without .git isn't a repo" ;; *) ok "up: an RW mount without .git isn't a repo" ;; esac
eq "up: folder yours only" "$(stat -c %a "$d")" 700
pid="$(cat "$d/pid")"
pkill -f -- "--sock $d/sock"
for _ in $(seq 50); do python3 -I "$GHMCP" ping "$d/sock" 2>/dev/null && break; sleep 0.1; done
python3 -I "$GHMCP" ping "$d/sock" && ok "watchdog: a dead server starts again" || fail "watchdog: a dead server starts again"
echo 'GH_FORCE_PUSH=off' >> .devbox.conf
"$DEVBOX" restart >/dev/null 2>&1 || fail "restart with GH_PR=on"
for _ in $(seq 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$pid" 2>/dev/null && ok "restart: old server stopped" || fail "restart: old server stopped"
python3 -I "$GHMCP" ping "$d/sock" && ok "restart: new server running" || fail "restart: new server running"
has "restart: GH_FORCE_PUSH=off reaches the server" "$(pgrep -af -- "--sock $d/sock" | grep -v bash)" "--force off"
pid="$(cat "$d/pid")"
"$DEVBOX" down >/dev/null 2>&1
for _ in $(seq 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$pid" 2>/dev/null && ok "down: server stopped" || fail "down: server stopped"
pgrep -f -- "--sock $d/sock" >/dev/null && fail "down: no server left" || ok "down: no server left"
[ ! -e "$d" ] && ok "down: folder removed" || fail "down: folder removed"
# A PATH with every tool but gh (CI runners have a real one).
mkdir -p "$T/nogh"; IFS=: read -ra dirs <<<"$PATH"
for dir in "${dirs[@]}"; do for f in "$dir"/*; do
  n="${f##*/}"; [ "$n" = gh ] || [ -e "$T/nogh/$n" ] || [ ! -x "$f" ] || ln -s "$f" "$T/nogh/$n"
done; done
printf 'GPUS=none\n' > .devbox.conf
out="$(PATH="$T/nogh" "$DEVBOX" up 2>&1)" && ok "default GH_PR without gh: up goes on" || fail "default GH_PR without gh: up goes on: $out"
has "GH_PR=on by default; without gh: says so" "$out" "GH_PR=on needs gh on the host"
done_
