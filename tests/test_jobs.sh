#!/usr/bin/env bash
# Job management against a stub docker: `devbox jobs`, `job logs`, `job stop`, `job --gpus`, and the
# Telegram notice when a job ends (to a local stub of the Bot API, no network).
. "$(dirname "$0")/lib.sh"
echo "test_jobs"
unset HTTPS_PROXY HTTP_PROXY https_proxy http_proxy

mkdir -p "$T/bin" "$T/proj/.devbox/logs" "$T/st" "$T/conda"; (cd "$T/proj" && git init -q)
P="$(readlink -f "$T/proj")"
export STUB_LOG="$T/docker.log" STUB_ST="$T/st" STUB_PROJ="$P"
# Each job is a file in $STUB_ST: "status exitcode oomkilled started finished", plus its .gpus label.
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
last="${*: -1}"; f="$STUB_ST/$last"
case "$1" in
  image) exit 0 ;;
  ps) [[ $* == *devbox.job=1*"devbox.project=$STUB_PROJ"* ]] && ls "$STUB_ST" | grep -v '\.' ; exit 0 ;;
  inspect)
    [ -f "$f" ] || exit 1
    case "${3:-}" in
      *State.Status*)      read -r a b c d e < "$f"; echo "$a|$b|$c|$d|$e|$(cat "$f.gpus" 2>/dev/null)|$STUB_PROJ" ;;
      *State.Running*)     [ "$(cut -d' ' -f1 "$f")" = running ] && echo true || echo false ;;
      *devbox.job.gpus*)   cat "$f.gpus" 2>/dev/null || echo '<no value>' ;;
      *devbox.project*)    echo "$STUB_PROJ" ;;
    esac ;;
  run) n="$(sed -n 's/.*--name \([^ ]*\) .*--label devbox.job=1.*/\1/p' <<<"$*")"
       [ -z "$n" ] || { echo "running 0 false $(date -u +%Y-%m-%dT%H:%M:%SZ) 0001-01-01T00:00:00Z" > "$STUB_ST/$n"; touch "$STUB_ST/$n.new"; } ;;
  wait) [ -z "${STUB_HANG:-}" ] || { trap '' INT; exec sleep 30; }   # a CLI that doesn't exit on Ctrl+C
        [ -f "$f" ] || exit 1   # a job started here: until the test ends it, at most 3 s
        for _ in $(seq 30); do [ -f "$f.new" ] && [ "$(cut -d' ' -f1 "$f")" = running ] || break; sleep 0.1; done
        cut -d' ' -f2 "$f" ;;
  rm) rm -f "$f" ;;
  stop) read -r _ _ oom start _ < "$f"   # what a command exits with varies
        echo "exited ${STUB_STOP_CODE:-1} $oom $start $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$f" ;;
  logs) [ -z "${STUB_HANG:-}" ] || [ "${2:-}" != -f ] || { trap '' INT; exec sleep 30; }
        echo "from docker logs" ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
printf "GPUS=all\nROLE=none\n" > .devbox.conf

# --gpus: this job only, docker's own syntax; a device list gets the quotes docker needs.
run_line() { grep -- '--label devbox.job=1' "$STUB_LOG" | tail -1; }
: > "$STUB_LOG"; out="$("$DEVBOX" job --gpus device=1 -- python train.py --lr 1e-3 2>&1)" || fail "job --gpus: $out"
has "--gpus overrides GPUS" "$(run_line)" "--gpus device=1 "
eq "--gpus: only one" "$(run_line | grep -o -- '--gpus' | wc -l)" 1
has "gpus label" "$(run_line)" "--label devbox.job.gpus=device=1 "
j="$(grep -o 'proj-job-[0-9-]*' <<<"$out" | head -1)"
eq "command kept word by word" "$(tr '\0' '|' < ".devbox/logs/$j.cmd")" "python|train.py|--lr|1e-3|"
has "says which GPUs" "$out" "(GPUs device=1)"
has "points at job logs -f" "$out" "devbox job logs -f 20"
: > "$STUB_LOG"; "$DEVBOX" job --gpus device=0,1 -- true >/dev/null 2>&1
has "device list quoted" "$(run_line)" '--gpus "device=0,1" '
: > "$STUB_LOG"; "$DEVBOX" job --gpus=none -- true >/dev/null 2>&1
eq "--gpus=none: no GPU" "$(run_line | grep -c -- '--gpus' || true)" 0
: > "$STUB_LOG"; "$DEVBOX" job -- true >/dev/null 2>&1
has "default GPUS without --gpus" "$(run_line)" "--gpus all "
eq "CAP_ADD/MEMLOCK off: none of theirs" "$(run_line | grep -cE -- 'SYS_NICE|IPC_LOCK|DEVBOX_CAPS|memlock' || true)" 0
# NUMA (docs/jobs.md): only the listed capabilities, handed to the user's processes by the entrypoint.
cp .devbox.conf "$T/conf.bak"; printf 'CAP_ADD=( SYS_NICE IPC_LOCK )\nMEMLOCK=unlimited\n' >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" job -- true >/dev/null 2>&1
has "CAP_ADD: --cap-add each" "$(run_line)" "--cap-add SYS_NICE --cap-add IPC_LOCK "
has "CAP_ADD: the entrypoint hands them on" "$(run_line)" "-e DEVBOX_CAPS=sys_nice,ipc_lock "
has "MEMLOCK=unlimited" "$(run_line)" "--ulimit memlock=-1:-1 "
echo 'CAP_ADD=( SYS_ADMIN )' >> .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" job -- true 2>&1 || true)"
has "CAP_ADD: others refused" "$out" "CAP_ADD: SYS_ADMIN isn't one devbox gives; only SYS_NICE"
eq "CAP_ADD refused: no container" "$(run_line)" ""
printf 'CAP_ADD=()\nMEMLOCK=1g\n' >> .devbox.conf
has "MEMLOCK: only unlimited" "$("$DEVBOX" job -- true 2>&1 || true)" "MEMLOCK must be unlimited"
cp "$T/conf.bak" .devbox.conf
# Two jobs in the same second get different names (CI's smoke test starts them that fast).
# A stub date pins the job's timestamp, so the clock can't move past the logs made for it.
rm -f "$T"/st/*   # earlier jobs here may have started in this very second
printf '#!/bin/sh\n[ "$*" = +%%Y%%m%%d-%%H%%M%%S ] && echo 20200101-000000 || exec /bin/date "$@"\n' > "$T/bin/date"
chmod +x "$T/bin/date"; touch .devbox/logs/proj-job-20200101-000000.log
out="$("$DEVBOX" job -- true 2>&1)" || fail "job, same second: $out"
rm "$T/bin/date"
[[ $out =~ proj-job-[0-9]{8}-[0-9]{6}-[0-9]+\ started ]] && ok "same second: suffixed name" || fail "same second: suffixed name: $out"
has "same second: logs -f ID with the suffix" "$out" "devbox job logs -f 20"
rm -f .devbox/logs/*.log
has "bad --gpus refused" "$("$DEVBOX" job --gpus 'all;rm' -- true 2>&1 || true)" "--gpus takes"
has "--gpus needs a command" "$("$DEVBOX" job --gpus 1 2>&1 || true)" "job [--gpus G] -- CMD"

# Four jobs: one failed, one running, one killed for memory, one whose container prune removed.
rm -f .devbox/logs/* "$T"/st/*
ago="$(date -u -d '-125 sec' +%Y-%m-%dT%H:%M:%SZ)"
echo "exited 3 false 2026-10-29T10:00:00.5Z 2026-10-29T11:23:00Z" > "$T/st/proj-job-20261029-100000"
printf '%s\0' python train.py > .devbox/logs/proj-job-20261029-100000.cmd; echo "device=1" > "$T/st/proj-job-20261029-100000.gpus"
echo "running 0 false $ago 0001-01-01T00:00:00Z" > "$T/st/proj-job-20261029-110000"
echo "exited 137 true 2026-10-28T09:00:00Z 2026-10-28T09:00:42Z" > "$T/st/proj-job-20261028-090000"
for j in proj-job-20261029-100000 proj-job-20261029-110000 proj-job-20261027-080000; do
  { for i in $(seq 30); do echo "line $i of $j"; done; } > ".devbox/logs/$j.log"
done
printf 'epoch 1\r\033[32m50%%\033[0m\rdone\n' >> .devbox/logs/proj-job-20261029-100000.log
echo "stray" > .devbox/logs/job-20261029-120000.log   # devbox run's log: not a job

out="$("$DEVBOX" jobs)"
eq "jobs: oldest first" "$(awk 'NR > 1 {print $1}' <<<"$out" | paste -sd' ')" \
  "proj-job-20261027-080000 proj-job-20261028-090000 proj-job-20261029-100000 proj-job-20261029-110000"
has "jobs: exit code and run time" "$(grep 100000 <<<"$out")" "exit 3"
has "jobs: run time" "$(grep 100000 <<<"$out")" "1h23m"
has "jobs: GPUs" "$(grep 100000 <<<"$out")" "device=1"
has "jobs: started" "$(grep 100000 <<<"$out")" "10-29 10:00"
has "jobs: log" "$(grep 100000 <<<"$out")" ".devbox/logs/proj-job-20261029-100000.log"
has "jobs: running" "$(grep 110000 <<<"$out")" "running"
has "jobs: running for" "$(grep 110000 <<<"$out")" "2m0"
has "jobs: out of memory" "$(grep 090000 <<<"$out")" "exit 137 (out of memory)"
has "jobs: pruned one from its log" "$(grep 080000 <<<"$out")" "removed"
has "jobs: command" "$(grep 100000 <<<"$out")" "python train.py"
[ ! -e "$T/st/proj-job-20261029-100000" ] && [ ! -e "$T/st/proj-job-20261028-090000" ] \
  && ok "jobs: finished containers removed" || fail "jobs: finished containers removed"
[ -e "$T/st/proj-job-20261029-110000" ] && ok "jobs: running one kept" || fail "jobs: running one kept"
eq "jobs: how it ended kept" "$(cat .devbox/logs/proj-job-20261028-090000.state)" "137 true 1793178000 1793178042 -"
has "jobs: removed, still listed as it ended" "$("$DEVBOX" jobs | grep 090000)" "exit 137 (out of memory)"
eq "jobs --running: only running" "$("$DEVBOX" jobs --running | awk 'NR > 1 {print $1}')" "proj-job-20261029-110000"
has "jobs: bad option" "$("$DEVBOX" jobs --nope 2>&1 || true)" "unknown option --nope"
eq "jobs: devbox run logs are not jobs" "$(grep -c stray <<<"$out" || true)" 0

# job logs: by suffix, by name, newest by default; ambiguous and unknown IDs refused.
has "logs by timestamp" "$("$DEVBOX" job logs 20261029-100000)" "line 30 of proj-job-20261029-100000"
has "logs by short suffix" "$("$DEVBOX" job logs 080000)" "line 1 of proj-job-20261027-080000"
has "logs by name" "$("$DEVBOX" job logs proj-job-20261027-080000)" "line 1 of proj-job-20261027-080000"
has "logs: newest by default" "$("$DEVBOX" job logs)" "line 1 of proj-job-20261029-110000"
has "ambiguous id" "$("$DEVBOX" job logs 0000 2>&1 || true)" "matches"
has "unknown id" "$("$DEVBOX" job logs 999 2>&1 || true)" "no job '999'"
# A log-less job whose container is still there (devbox jobs removed the one above).
echo "exited 137 true 2026-10-28T09:00:00Z 2026-10-28T09:00:42Z" > "$T/st/proj-job-20261028-090000"
has "no log file: docker logs" "$("$DEVBOX" job logs 090000)" "from docker logs"
out="$("$DEVBOX" job logs -f 110000 2>&1)"
has "logs -f prints the log" "$out" "line 30 of proj-job-20261029-110000"
has "logs -f says how it ended" "$out" "devbox: proj-job-20261029-110000 ended:"
STUB_HANG=1 ctrl_c "logs -f on a running job: Ctrl+C ends it" "$DEVBOX" job logs -f 110000
STUB_HANG=1 ctrl_c "logs -f without a log file: Ctrl+C ends it" "$DEVBOX" job logs -f 090000
has "logs -f on a finished job" "$("$DEVBOX" job logs -f 100000)" "line 30 of proj-job-20261029-100000"
out="$("$DEVBOX" job logs -n 3 080000)"
eq "logs -n: last N lines" "$(head -1 <<<"$out")" "line 28 of proj-job-20261027-080000"
eq "logs -n: N lines" "$(wc -l <<<"$out")" 3
has "logs -n needs a number" "$("$DEVBOX" job logs -n x 2>&1 || true)" "-n takes a number"
: > "$STUB_LOG"; "$DEVBOX" job logs -n 5 090000 >/dev/null
has "logs -n without a log file: docker logs --tail" "$(cat "$STUB_LOG")" "docker logs --tail 5 proj-job-20261028-090000"
out="$("$DEVBOX" job attach 110000 2>&1)"
has "attach follows the log" "$out" "line 30 of proj-job-20261029-110000"
has "attach says how it ended" "$out" "ended:"
STUB_HANG=1 ctrl_c "attach: Ctrl+C detaches" "$DEVBOX" job attach 110000

# job sh: into a running job only; a command after --.
: > "$STUB_LOG"; "$DEVBOX" job sh 110000 >/dev/null 2>&1 || fail "job sh"
has "sh: login shell in the job" "$(cat "$STUB_LOG")" "proj-job-20261029-110000 bash -l"
: > "$STUB_LOG"; "$DEVBOX" job sh 110000 -- nvidia-smi -l 1 >/dev/null 2>&1 || fail "job sh -- CMD"
has "sh -- CMD" "$(cat "$STUB_LOG")" "proj-job-20261029-110000 bash -lc nvidia-smi -l 1"
: > "$STUB_LOG"; "$DEVBOX" job sh -- nvidia-smi >/dev/null 2>&1 || fail "job sh -- CMD, newest"
has "sh -- CMD: newest job" "$(cat "$STUB_LOG")" "proj-job-20261029-110000 bash -lc nvidia-smi"
has "sh: finished job refused" "$("$DEVBOX" job sh 100000 2>&1 || true)" "is not running (exit 3)"

# job stop: running ones only.
: > "$STUB_LOG"; out="$("$DEVBOX" job stop 110000)"
has "stop: docker stop with grace" "$(cat "$STUB_LOG")" "docker stop -t 30 proj-job-20261029-110000"
has "stop: reports, whatever the exit code" "$out" "stopped proj-job-20261029-110000 (exit 1 (stopped)"
has "jobs: stopped stays stopped" "$("$DEVBOX" jobs | grep 110000)" "exit 1 (stopped)"
[ ! -e "$T/st/proj-job-20261029-110000" ] && ok "stop: container removed" || fail "stop: container removed"
has "stop: finished job left alone" "$("$DEVBOX" job stop 100000)" "is not running (exit 3)"
has "stop needs an ID" "$("$DEVBOX" job stop 2>&1 || true)" "job stop ID"

# job restart: the exact words and GPUs again, as a new job; a running one stopped first.
printf '%s\0' python train.py --name 'a b' '$HOME' > .devbox/logs/proj-job-20261029-100000.cmd
: > "$STUB_LOG"; out="$("$DEVBOX" job restart 100000 2>&1)" || fail "restart: $out"
j="$(grep -o 'proj-job-[0-9-]*' <<<"$out" | head -1)"
eq "restart: same words" "$(tr '\0' '|' < ".devbox/logs/$j.cmd")" 'python|train.py|--name|a b|$HOME|'
has "restart: runs them" "$(run_line)" 'bash -lc set -o pipefail; python train.py --name a\ b \$HOME  2>&1'
has "restart: same GPUs" "$(run_line)" "--gpus device=1 "
has "restart: a new job" "$out" "started"
echo "running 0 false $ago 0001-01-01T00:00:00Z" > "$T/st/proj-job-20261029-110000"
printf '%s\0' python b.py > .devbox/logs/proj-job-20261029-110000.cmd
: > "$STUB_LOG"; out="$("$DEVBOX" job restart 110000 2>&1)" || fail "restart running: $out"
has "restart: stops a running one first" "$(cat "$STUB_LOG")" "docker stop -t 30 proj-job-20261029-110000"
has "restart: then starts it again" "$(run_line)" 'bash -lc set -o pipefail; python b.py  2>&1'
has "restart: no exact command refused" "$("$DEVBOX" job restart 090000 2>&1 || true)" "older devbox"
: > .devbox/logs/job-20261029-120000.log
has "restart: a devbox run window is named as one" "$("$DEVBOX" job restart 20261029-120000 2>&1 || true)" "job-20261029-120000 was started by devbox run"
rm .devbox/logs/job-20261029-120000.log
has "restart needs an ID" "$("$DEVBOX" job restart 2>&1 || true)" "job restart ID"

# job rm: finished ones only, container and log.
"$DEVBOX" job stop 110000 >/dev/null
echo "running 0 false $ago 0001-01-01T00:00:00Z" > "$T/st/proj-job-20261029-110000"
has "rm: running job refused" "$("$DEVBOX" job rm 110000 2>&1 || true)" "is running"
# One whose watcher didn't remove it (devbox jobs would).
echo "exited 0 false 2026-10-28T09:00:00Z 2026-10-28T09:00:42Z" > "$T/st/proj-job-20261028-090000"
touch .devbox/logs/proj-job-20261028-090000.{log,stopped,cmd,state}
: > "$STUB_LOG"; "$DEVBOX" job rm 090000 >/dev/null || fail "rm"
has "rm: removes the container" "$(cat "$STUB_LOG")" "docker rm proj-job-20261028-090000"
eq "rm: removes the log, stop mark, words and end" "$(compgen -G '.devbox/logs/*20261028-090000*' | wc -l)" 0
eq "rm: gone from jobs" "$("$DEVBOX" jobs | grep -c 20261028-090000 || true)" 0
touch .devbox/logs/proj-job-20261026-070000.log
"$DEVBOX" job rm 070000 >/dev/null && [ ! -e .devbox/logs/proj-job-20261026-070000.log ] \
  && ok "rm: pruned job, only its log" || fail "rm: pruned job, only its log"
has "rm needs an ID" "$("$DEVBOX" job rm 2>&1 || true)" "job rm ID"

# jobs prune: finished jobs (a container not reaped yet, a kept end, a bare log) by age and count;
# a running one stays. In a clean state, put back afterwards.
mv "$T/st" "$T/st.bak"; mv .devbox/logs .devbox/logs.bak; mkdir -p "$T/st" .devbox/logs
d() { date -d "$1" +%Y%m%d-%H%M%S; }
o1="$(d '40 days ago')" o2="$(d '39 days ago')" o3="$(d '38 days ago')" new="$(d '1 hour ago')" run="$(d '2 hours ago')"
echo "exited 0 false 2026-10-01T10:00:00Z 2026-10-01T10:01:00Z" > "$T/st/proj-job-$o1"; touch ".devbox/logs/proj-job-$o1".{log,cmd}
echo "0 false 1 2 -" > ".devbox/logs/proj-job-$o2.state"; touch ".devbox/logs/proj-job-$o2.log"
touch ".devbox/logs/proj-job-$o3.log"
echo "1 false 1 2 -" > ".devbox/logs/proj-job-$new.state"; touch ".devbox/logs/proj-job-$new.log"
echo "running 0 false $ago 0001-01-01T00:00:00Z" > "$T/st/proj-job-$run"; touch ".devbox/logs/proj-job-$run.log"
out="$("$DEVBOX" jobs prune --older-than 7 --dry-run)" || fail "prune --dry-run: $out"
eq "prune: lists the old finished ones" "$(grep -o 'proj-job-[0-9-]*' <<<"$out" | sort | paste -sd' ')" "proj-job-$o1 proj-job-$o2 proj-job-$o3"
eq "prune --dry-run: removes nothing" "$(compgen -G '.devbox/logs/*.log' | wc -l)" 5
: > "$STUB_LOG"; out="$("$DEVBOX" jobs prune --keep 2 -y)" || fail "prune --keep: $out"
has "prune --keep: says so" "$out" "removed 2 jobs and their logs"
eq "prune --keep: the newest 2 finished and the running one stay" "$(ls .devbox/logs | sed 's/\..*//' | sort -u | paste -sd' ')" \
  "$(printf 'proj-job-%s\n' "$o3" "$new" "$run" | sort | paste -sd' ')"
eq "prune: running job's container left alone" "$(grep -c "rm proj-job-$run" "$STUB_LOG" || true)" 0
"$DEVBOX" jobs prune --older-than 7 >/dev/null || fail "prune --older-than"
[ ! -e ".devbox/logs/proj-job-$o3.log" ] && [ -e ".devbox/logs/proj-job-$new.log" ] \
  && ok "prune --older-than: only the old one" || fail "prune --older-than: only the old one"
has "prune: nothing left to remove" "$("$DEVBOX" jobs prune --older-than 7)" "no finished jobs to remove"
"$DEVBOX" jobs prune -y >/dev/null || fail "prune, no options"
eq "prune, no options: every finished one" "$(ls .devbox/logs | sed 's/\..*//' | sort -u)" "proj-job-$run"
has "prune: bad option" "$("$DEVBOX" jobs prune --keep x 2>&1 || true)" "--keep takes a number"
has "prune: unknown option" "$("$DEVBOX" jobs prune --all 2>&1 || true)" "jobs prune [--older-than DAYS] [--keep N] [--dry-run] [-y]"
rm -rf "$T/st" .devbox/logs; mv "$T/st.bak" "$T/st"; mv .devbox/logs.bak .devbox/logs

# Telegram notice: a local stub of the Bot API records each sendMessage; thread 99 is "deleted".
cat > "$T/tgapi.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        gone = body.get("message_thread_id") == 99
        with open(sys.argv[1], "a") as f:
            f.write(json.dumps({"path": self.path, "gone": gone, **body}) + "\n")
        self.send_response(400 if gone else 200); self.end_headers()
        self.wfile.write(b'{"ok":false}' if gone else b'{"ok":true,"result":{}}')
    def log_message(self, *a): pass
s = HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[2], "w").write(str(s.server_port))
s.serve_forever()
PY
python3 "$T/tgapi.py" "$T/sent.jsonl" "$T/port" & srv=$!
trap 'kill $srv 2>/dev/null; rm -rf "$T"' EXIT
for _ in $(seq 50); do [ -s "$T/port" ] && break; sleep 0.1; done
DEVBOX_TG_API="http://127.0.0.1:$(cat "$T/port")"; export DEVBOX_TG_API
tg="$HOME/.claude/channels/telegram"; mkdir -p "$tg"
echo 'TELEGRAM_BOT_TOKEN="123:abc"' > "$tg/.env"
echo '{"dmPolicy": "allowlist", "allowFrom": ["111", "222"]}' > "$tg/access.json"
printf '{"111": {"%s": 7, "/other": 8}, "222": {"/other": 9}}\n' "$P" > "$tg/topics.json"
sent() { python3 -c 'import json,sys; [print(json.dumps(json.loads(l), ensure_ascii=False)) for l in open(sys.argv[1])]' "$T/sent.jsonl" 2>/dev/null; }

finished() { echo "exited 3 false 2026-10-29T10:00:00.5Z 2026-10-29T11:23:00Z" > "$T/st/proj-job-20261029-100000"; }
finished; : > "$T/sent.jsonl"; "$DEVBOX" _job-notify proj-job-20261029-100000 >/dev/null || fail "_job-notify"
[ ! -e "$T/st/proj-job-20261029-100000" ] && ok "notify: container removed" || fail "notify: container removed"
msgs="$(sent)"
eq "one message per paired chat" "$(wc -l <<<"$msgs")" 2
has "token in the API path" "$msgs" '"path": "/bot123:abc/sendMessage"'
has "project's topic" "$(grep '"chat_id": "111"' <<<"$msgs")" '"message_thread_id": 7'
eq "no topic: the chat itself" "$(grep '"chat_id": "222"' <<<"$msgs" | grep -c message_thread_id || true)" 0
text="$(head -1 "$T/sent.jsonl" | python3 -c 'import json,sys; print(json.load(sys.stdin)["text"])')"
has "notice: failed, exit code" "$text" "❌ proj-job-20261029-100000: exit 3 after 1h23m"
has "notice: command" "$text" '$ python train.py'
has "notice: log path" "$text" ".devbox/logs/proj-job-20261029-100000.log, last lines:"
has "notice: last lines" "$text" "line 30 of proj-job-20261029-100000"
eq "notice: only the last 20 lines" "$(grep -c '^line ' <<<"$text")" 17
has "notice: progress bar split, colours gone" "$text" $'50%\ndone'
eq "notice: no escape codes" "$(grep -c $'\033' <<<"$text" || true)" 0

printf '{"111": {"%s": 99}}\n' "$P" > "$tg/topics.json"
finished; : > "$T/sent.jsonl"; "$DEVBOX" _job-notify proj-job-20261029-100000 >/dev/null || fail "_job-notify, deleted topic"
eq "deleted topic: tried, then the chat itself" "$(grep '"chat_id": "111"' "$T/sent.jsonl" | python3 -c 'import json,sys; print(" ".join(str(json.loads(l).get("message_thread_id")) for l in sys.stdin))')" "99 None"
rm "$tg/topics.json"
: > "$T/sent.jsonl"; "$DEVBOX" _job-notify proj-job-20261027-080000 >/dev/null 2>&1 \
  && fail "removed job: nothing to wait for" || ok "removed job: nothing to wait for"

# `devbox job` with Telegram set up starts the watcher, which posts once the job ends.
: > "$T/sent.jsonl"; s0=$SECONDS; out="$("$DEVBOX" job -- python ok.py 2>&1)" || fail "job with Telegram: $out"
eq "job returns at once, the watcher stays behind" "$((SECONDS - s0 < 3))" 1
j="$(grep -o 'proj-job-[0-9-]*' <<<"$out" | head -1)"
echo "exited 0 false 2026-10-29T10:00:00Z 2026-10-29T10:00:42Z" > "$T/st/$j"
for _ in $(seq 50); do [ "$(wc -l < "$T/sent.jsonl")" -ge 2 ] && break; sleep 0.1; done
has "watcher posts when the job ends" "$(sent)" "✅ $j: exit 0 after 42s"
has "watcher logs it" "$(cat .devbox/logs/notify.log 2>/dev/null)" "$j: exit 0, posted to Telegram"
[ ! -e "$T/st/$j" ] && ok "watcher removes the container" || fail "watcher removes the container"
eq "watcher keeps how it ended" "$(cut -d' ' -f1,2 ".devbox/logs/$j.state")" "0 false"
echo 'JOB_NOTIFY=off' >> .devbox.conf
: > "$T/sent.jsonl"; out="$("$DEVBOX" job -- true 2>&1)"; j="$(grep -o 'proj-job-[0-9-]*' <<<"$out" | head -1)"
echo "exited 0 false 2026-10-29T10:00:00Z 2026-10-29T10:00:42Z" > "$T/st/$j"
for _ in $(seq 50); do [ -e "$T/st/$j" ] || break; sleep 0.1; done
[ ! -e "$T/st/$j" ] && ok "JOB_NOTIFY=off: container still removed" || fail "JOB_NOTIFY=off: container still removed"
eq "JOB_NOTIFY=off: no message" "$(wc -l < "$T/sent.jsonl")" 0

# devbox-jobs (JOB_MCP): the host's server runs devbox job commands for the container's bridge.
GHMCP="$ROOT/gh-mcp.py"; mkdir -p "$T/s"
serve_jobs() {   # serve_jobs MODE: a server on $T/s/sock
  [ -z "${jsrv:-}" ] || { kill "$jsrv"; wait "$jsrv" 2>/dev/null || true; }
  python3 -I "$GHMCP" serve-jobs --project "$P" --sock "$T/s/sock" --devbox "$DEVBOX" --mode "$1" >"$T/serve.log" 2>&1 & jsrv=$!
  for _ in $(seq 50); do python3 -I "$GHMCP" ping "$T/s/sock" && break; sleep 0.1; done
}
mcp() {
  { echo '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    printf '%s\n' "$@"; } | python3 -I "$GHMCP" bridge --name devbox-jobs "$T/s/sock"
}
call() {   # call TOOL ARGS_JSON → the tool's text, prefixed "ERROR: " when it failed
  mcp "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}" \
    | python3 -c 'import json,sys
for l in sys.stdin:
    m = json.loads(l)
    if m.get("id") == 1:
        r = m.get("result") or {"isError": True, "content": [{"text": m["error"]["message"]}]}
        print(("ERROR: " if r["isError"] else "") + r["content"][0]["text"])'
}
serve_jobs restart   # it ends with its socket, at the latest when $T goes
out="$(mcp '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')"
has "mcp: server name" "$out" '"name": "devbox-jobs"'
has "mcp restart: restart tool" "$out" '"name": "restart"'
eq "mcp restart: no start tool" "$(grep -c '"name": "start"' <<<"$out" || true)" 0
has "mcp restart: start refused" "$(call start '{"command":["true"]}')" "unknown tool start"
has "mcp list" "$(call list '{}')" "proj-job-20261029-100000"
has "mcp logs: last lines" "$(call logs '{"id":"100000","lines":2}')" "line 30 of proj-job-20261029-100000"
has "mcp: an option is no id" "$(call stop '{"id":"-f"}')" "ERROR: not a job id"
: > "$STUB_LOG"; out="$(call restart '{"id":"100000"}')"
has "mcp restart: a new job" "$out" "started"
has "mcp restart: the kept words" "$(run_line)" 'bash -lc set -o pipefail; python train.py --name a\ b \$HOME  2>&1'
j="$(grep -o 'proj-job-[0-9-]*' <<<"$out" | head -1)"
has "mcp stop" "$(call stop "{\"id\":\"$j\"}")" "stopped $j"
has "mcp: devbox's refusal is the tool's error" "$(call restart '{"id":"nosuch"}')" "ERROR: "
has "mcp serve: list" "$(call serve_list '{}')" "no services"
echo "running 0 false x x" > "$T/st/proj-serve-api"; printf 'line 1\nline 2\n' > .devbox/logs/proj-serve-api.log
has "mcp serve: logs" "$(call serve_logs '{"name":"api","lines":1}')" "line 2"
: > "$STUB_LOG"; has "mcp serve: restart" "$(call serve_restart '{"name":"api"}')" "restarted api"
has "mcp serve: restart is the same container" "$(cat "$STUB_LOG")" "docker restart -t 30 proj-serve-api"
has "mcp serve: stop" "$(call serve_stop '{"name":"api"}')" "stopped api"
has "mcp serve: an option is no name" "$(call serve_stop '{"name":"-f"}')" "ERROR: not a service name"
has "mcp serve: a stopped one is the user's" "$(call serve_restart '{"name":"api"}')" "ERROR: "
rm -f .devbox/logs/proj-serve-api.log
serve_jobs on
: > "$STUB_LOG"; out="$(call start '{"command":["python","x.py","a b"],"gpus":"device=1"}')"
has "mcp on: start" "$out" "started (GPUs device=1)"
has "mcp on: its words and GPUs" "$(run_line)" 'python x.py a\ b '
has "mcp on: gpus checked" "$(call start '{"command":["true"],"gpus":"--rm"}')" "ERROR: gpus"
rm "$T/s/sock"; for _ in $(seq 40); do kill -0 "$jsrv" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$jsrv" 2>/dev/null && ok "mcp: the server ends with its socket" || fail "mcp: the server ends with its socket"

# JOB_MCP in up: on by default, off with SAMPLES_ANONYMIZE or JOB_MCP=off.
d="$HOME/.devbox/jobs/proj"
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 || fail "up"
has "up: socket for Claude" "$(grep -- '--name proj ' "$STUB_LOG")" "DEVBOX_JOBS_SOCK=$d/sock -v $d:$d "
python3 -I "$GHMCP" ping "$d/sock" && ok "up: server running" || fail "up: server running"
has "up: on by default" "$(pgrep -af -- "--sock $d/sock" | grep -v bash)" "--mode on"
pid="$(cat "$d/pid")"; "$DEVBOX" down >/dev/null 2>&1
for _ in $(seq 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$pid" 2>/dev/null && [ ! -e "$d" ] && ok "down: server stopped" || fail "down: server stopped"
echo "SAMPLES_ANONYMIZE='cp \"\$1\" \"\$2\"'" >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 || fail "up, SAMPLES_ANONYMIZE"
eq "SAMPLES_ANONYMIZE: no socket by default" "$(grep -c DEVBOX_JOBS_SOCK "$STUB_LOG" || true)" 0
"$DEVBOX" down >/dev/null 2>&1; sed -i '/^SAMPLES_ANONYMIZE=/d' .devbox.conf
echo 'JOB_MCP=off' >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 || fail "up, JOB_MCP=off"
eq "JOB_MCP=off: no socket" "$(grep -c DEVBOX_JOBS_SOCK "$STUB_LOG" || true)" 0
"$DEVBOX" down >/dev/null 2>&1
# PROJECTS_MCP=on: devbox-projects for Claude, its own socket; off (the default): none.
eq "PROJECTS_MCP off by default: no socket" "$(grep -c DEVBOX_PROJECTS_SOCK "$STUB_LOG" || true)" 0
d="$HOME/.devbox/projects/proj"
echo 'PROJECTS_MCP=on' >> .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 || fail "up, PROJECTS_MCP=on"
has "PROJECTS_MCP=on: socket for Claude" "$(grep -- '--name proj ' "$STUB_LOG")" "DEVBOX_PROJECTS_SOCK=$d/sock -v $d:$d "
python3 -I "$GHMCP" ping "$d/sock" && ok "PROJECTS_MCP=on: server running" || fail "PROJECTS_MCP=on: server running"
has "PROJECTS_MCP=on: lists under PROJECTS_ROOT" "$(pgrep -af -- "--sock $d/sock" | grep -v bash)" "--root $HOME "
pid="$(cat "$d.pid")"; "$DEVBOX" down >/dev/null 2>&1
for _ in $(seq 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$pid" 2>/dev/null && [ ! -e "$d" ] && ok "down: devbox-projects stopped" || fail "down: devbox-projects stopped"
G="$HOME/.config/devbox/default.conf"; mkdir -p "${G%/*}"; touch "$G"; cp "$G" "$T/default.conf"
echo 'PROJECTS_MCP_PROJECTS=(~/elsewhere)' >> "$G"
: > "$STUB_LOG"; out="$("$DEVBOX" up 2>&1)" || fail "up, not in PROJECTS_MCP_PROJECTS"
has "PROJECTS_MCP_PROJECTS without it: says so" "$out" "PROJECTS_MCP_PROJECTS doesn't list $P"
eq "PROJECTS_MCP_PROJECTS without it: no socket" "$(grep -c DEVBOX_PROJECTS_SOCK "$STUB_LOG" || true)" 0
"$DEVBOX" down >/dev/null 2>&1
echo "PROJECTS_MCP_PROJECTS=($P)" >> .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" up 2>&1)" || fail "up, PROJECTS_MCP_PROJECTS in the project"
has "PROJECTS_MCP_PROJECTS in the project: ignored, says so" "$out" "PROJECTS_MCP_PROJECTS in $P/.devbox.conf is ignored"
eq "PROJECTS_MCP_PROJECTS in the project: no socket" "$(grep -c DEVBOX_PROJECTS_SOCK "$STUB_LOG" || true)" 0
sed -i '/^PROJECTS_MCP_PROJECTS=/d' .devbox.conf
"$DEVBOX" down >/dev/null 2>&1
echo "PROJECTS_MCP_PROJECTS=(~/elsewhere $P)" >> "$G"
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 || fail "up, in PROJECTS_MCP_PROJECTS"
has "PROJECTS_MCP_PROJECTS with it: socket for Claude" "$(grep -- '--name proj ' "$STUB_LOG")" "DEVBOX_PROJECTS_SOCK=$d/sock"
"$DEVBOX" down >/dev/null 2>&1; cp "$T/default.conf" "$G"
echo 'PROJECTS_MCP=x' >> .devbox.conf
has "PROJECTS_MCP checked" "$("$DEVBOX" jobs 2>&1 || true)" "PROJECTS_MCP must be"
sed -i '/^PROJECTS_MCP=/d' .devbox.conf
echo 'JOB_MCP=x' >> .devbox.conf
has "JOB_MCP checked" "$("$DEVBOX" jobs 2>&1 || true)" "JOB_MCP must be"
done_
