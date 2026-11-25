# shellcheck shell=bash
# Full-size runs in their own containers (devbox job), and their notice in Telegram. Sourced by devbox.

# Full-size run in its own container: same image, env, mounts and GPU as Claude's, but no Claude,
# conda read-only, output only to the project and RW_MOUNTS. Listed by `devbox jobs` and `devbox ls`.
# The container goes when the job ends; its log, words (.cmd) and end (.state) stay in .devbox/logs.
# --gpus G overrides GPUS for this job only: all, none, a count, device=1, device=0,1.
job() {
  local gpus=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --gpus)   val --gpus "${2:-}" "all, none, a count or device=0,1"; gpus="$2"; shift 2 ;;
      --gpus=*) gpus="${1#--gpus=}"; shift ;;
      --)       shift; break ;;
      -s|-n)    die "$1 goes before the command: devbox $1 NAME job" ;;
      -?*)      die "job: unknown option $1; the command goes after --: devbox job [--gpus G] -- CMD..." ;;
      *)        break ;;
    esac
  done
  [ $# -gt 0 ] || die "job [--gpus G] -- CMD..."
  if [ -n "$gpus" ]; then
    gpus="$(gpus_value "job: --gpus" "$gpus")" || exit 1
    GPUS="$gpus"
  fi
  need_image; need_box_image
  conda_need
  jobs_reap
  local ts jname log n=1; ts="$(date +%Y%m%d-%H%M%S)"; jname="$NAME-job-$ts"
  # Two jobs in the same second: -2, -3, …
  while docker inspect "$jname" >/dev/null 2>&1 || [ -e "$PROJECT/.devbox/logs/$jname.log" ]; do
    n=$((n + 1)); jname="$NAME-job-$ts-$n"
  done
  log="$PROJECT/.devbox/logs/$jname.log"; mkdir -p "$(dirname "$log")"
  local a=(run -d --name "$jname" --hostname "$jname" --label devbox.job=1 --label devbox.job.gpus="$GPUS")
  box_args job "$jname"
  run_box "$jname" "${a[@]}" "$BOX_IMAGE" bash -lc "set -o pipefail; $(printf '%q ' "$@") 2>&1 | tee $(printf '%q' "$log")"
  printf '%s\0' "$@" > "${log%.log}.cmd"
  echo "devbox: $jname started${gpus:+ (GPUs $GPUS)}, log: $log (devbox jobs; devbox job logs -f ${jname##*-job-})"
  job_watch "$jname"
}

# This project's jobs, oldest first: their containers, and the logs and ends of those already removed.
job_names() {
  { docker ps -a --filter label=devbox.job=1 --filter "label=devbox.project=$PROJECT" --format '{{.Names}}'
    find "$PROJECT/.devbox/logs" -maxdepth 1 \( -name '*-job-*.log' -o -name '*-job-*.state' \) -printf '%f\n' 2>/dev/null \
      | sed 's/\.\(log\|state\)$//' || true
  } | awk 'NF && !seen[$0]++ {n = split($0, p, "-job-"); print p[n], $0}' | sort | cut -d' ' -f2
}

# `devbox run` calls its tmux windows job-<time> too and prints that name: they have a log, but
# no container, command or end for the job commands to work on.
job_not_run() {
  local r=""
  [ -z "$1" ] || r="$(compgen -G "$PROJECT/.devbox/logs/job-*${1#job-}.log" | head -n 1)"
  [ -n "$r" ] || return 0
  r="${r##*/}"; r="${r%.log}"
  die "$r was started by devbox run: a window in Claude's tmux (devbox attach; log .devbox/logs/$r.log), which devbox job can't stop or restart. Run the command as a job to get that: devbox job -- CMD"
}

# A job by its name or a suffix of its timestamp (20261029-101500, 101500); no ID: the newest.
job_find() {
  local id="${1:-}" j all=() m=()
  mapfile -t all < <(job_names)
  [ ${#all[@]} -gt 0 ] || { job_not_run "$id"; die "no jobs in $PROJECT yet (devbox job -- CMD)"; }
  [ -n "$id" ] || { echo "${all[-1]}"; return 0; }
  for j in "${all[@]}"; do
    [ "$j" = "$id" ] && { echo "$j"; return 0; }
    [[ $j == *-job-*"$id" ]] && m+=("$j")
  done
  [ ${#m[@]} -gt 0 ] || { job_not_run "$id"; die "no job '$id' in $PROJECT (devbox jobs)"; }
  [ ${#m[@]} -eq 1 ] || die "'$id' matches ${m[*]}; give more of it"
  echo "${m[0]}"
}

dur() {
  local s="$1"
  if [ "$s" -lt 60 ]; then echo "${s}s"; elif [ "$s" -lt 3600 ]; then printf '%dm%02ds\n' $((s / 60)) $((s % 60))
  elif [ "$s" -lt 86400 ]; then printf '%dh%02dm\n' $((s / 3600)) $((s % 3600 / 60))
  else printf '%dd%02dh\n' $((s / 86400)) $((s % 86400 / 3600)); fi
}

# A job container's state and labels in one call: the watcher may remove it between two.
JOB_INSPECT='{{.State.Status}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{.State.StartedAt}}|{{.State.FinishedAt}}|{{index .Config.Labels "devbox.job.gpus"}}|{{index .Config.Labels "devbox.project"}}'

# Sets J_STATE (running, exit N, removed…), J_RAN (how long it ran or has been running) and J_GPUS for job $1:
# from its container, or once that is gone from the .state job_end left (the container can write it,
# so only numbers are taken from it).
job_info() {
  local st="" code oom start end
  J_RAN="" J_GPUS=""
  IFS='|' read -r st code oom start end J_GPUS _ < <(docker inspect -f "$JOB_INSPECT" "$1" 2>/dev/null) || st=""
  # Gone, or being removed by job_end (empty or "removing"): the .state it leaves tells the rest.
  if [ "$st" = running ] || [ "$st" = exited ]; then
    [ "$J_GPUS" != "<no value>" ] || J_GPUS=""
    start="$(date -d "$start" +%s)"
    if [ "$st" = running ]; then end="$(date +%s)"; else end="$(date -d "$end" +%s)"; fi
  elif [ -f "$PROJECT/.devbox/logs/$1.state" ] && read -r code oom start end J_GPUS < "$PROJECT/.devbox/logs/$1.state" \
    && [[ $code =~ ^[0-9]+$ && $start =~ ^[0-9]+$ && $end =~ ^[0-9]+$ ]]; then
    st=exited; [ "$J_GPUS" != - ] || J_GPUS=""
  else
    J_STATE="${st:-removed}"; J_GPUS=""; return 0
  fi
  J_STATE="$st"
  if [ "$st" = exited ]; then
    J_STATE="exit $code"
    # The exit code of a stopped job is the command's (143, 1, …); `job stop` leaves a mark.
    [ -f "$PROJECT/.devbox/logs/$1.stopped" ] && code=143
    case "$code" in
      143) J_STATE+=" (stopped)" ;;
      137) if [ "$oom" = true ]; then J_STATE+=" (out of memory)"; else J_STATE+=" (killed)"; fi ;;
    esac
  fi
  J_RAN="$(dur $((end - start)))"
}

# Job $1's command as one line, from the words `devbox job` kept.
job_cmd() {
  local w=() f="$PROJECT/.devbox/logs/$1.cmd"
  [ -f "$f" ] || return 0
  mapfile -d '' -t w < "$f"
  echo "${w[*]}"
}

# A finished job: how it ended goes into .state next to its log (whichever project it is), then
# its container is removed. Anything not finished (running, starting) is left alone.
job_end() {
  local st code oom start end gpus dir
  IFS='|' read -r st code oom start end gpus dir < <(docker inspect -f "$JOB_INSPECT" "$1" 2>/dev/null) || return 0
  [ "$st" = exited ] || return 0
  dir="$dir/.devbox/logs"
  [ -n "$gpus" ] && [ "$gpus" != "<no value>" ] || gpus=-
  if [ -d "$dir" ]; then
    printf '%s %s %s %s %s\n' "$code" "$oom" "$(date -d "$start" +%s)" "$(date -d "$end" +%s)" "$gpus" > "$dir/$1.state"
  fi
  # Fails when the other job_end (watcher or job stop) got there first: then it is gone or going,
  # though for a moment docker may still call it exited.
  local _
  for _ in 1 2 3 4 5; do
    docker rm "$1" >/dev/null 2>&1 && return 0
    [[ $(docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null) =~ ^(removing)?$ ]] && return 0
    sleep 1
  done
  docker rm "$1" >/dev/null
}

# Finished jobs of this project whose watcher didn't remove them (a reboot, a killed watcher).
jobs_reap() {
  local c
  for c in $(docker ps -a --filter label=devbox.job=1 --filter "label=devbox.project=$PROJECT" --filter status=exited --format '{{.Names}}'); do
    job_end "$c"
  done
}

jobs_ls() {
  local running="" j ts all cmd
  case "${1:-}" in
    "") ;;
    -r|--running) running=1 ;;
    *) die "jobs: unknown option $1 (devbox jobs [--running])" ;;
  esac
  jobs_reap
  all="$(job_names)"
  [ -n "$all" ] || { echo "devbox: no jobs in $PROJECT yet (devbox job -- CMD)"; return 0; }
  printf '%-40s %-18s %-12s %-8s %-12s %-44s %s\n' JOB STATE STARTED RAN GPUS LOG COMMAND
  for j in $all; do
    job_info "$j"; ts="${j##*-job-}"
    [ -z "$running" ] || [ "$J_STATE" = running ] || continue
    cmd="$(job_cmd "$j")"
    printf '%-40s %-18s %-12s %-8s %-12s %-44s %s\n' "$j" "$J_STATE" "${ts:4:2}-${ts:6:2} ${ts:9:2}:${ts:11:2}" \
      "${J_RAN:--}" "${J_GPUS:--}" "$([ -f "$PROJECT/.devbox/logs/$j.log" ] && echo ".devbox/logs/$j.log" || echo -)" "${cmd:--}"
  done
}

job_running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }

# The job's log (it sits in the project, same path as inside); -f follows it until the job ends
# (Ctrl+C leaves it running), -n N only the last N lines.
job_logs() {
  local follow="" n="" j log t w
  while [ $# -gt 0 ]; do
    case "$1" in
      -f)  follow=1; shift ;;
      -n)  val -n "${2:-}" "a number of lines"; [[ $2 == +([0-9]) ]] || die "-n takes a number of lines, e.g. 100"
           n="$2"; shift 2 ;;
      -?*) die "job logs: unknown option $1 (devbox job logs [-f] [-n N] [ID])" ;;
      *)   break ;;
    esac
  done
  j="$(job_find "${1:-}")"; log="$PROJECT/.devbox/logs/$j.log"
  if [ ! -f "$log" ]; then
    if [ -n "$follow" ]; then follow_logs ${n:+--tail "$n"} "$j"; else docker logs ${n:+--tail "$n"} "$j"; fi
    return
  fi
  if [ -n "$follow" ] && job_running "$j"; then
    tail -n "${n:-50}" -F "$log" & t=$!
    docker wait "$j" >/dev/null 2>&1 & w=$!
    trap 'kill -9 "$t" "$w" 2>/dev/null; exit 130' INT TERM
    wait "$w" || true
    sleep 1; kill "$t" 2>/dev/null; wait "$t" 2>/dev/null || true
    job_info "$j"; echo "devbox: $j ended: $J_STATE after $J_RAN"
  elif [ -n "$n" ]; then
    tail -n "$n" "$log"
  else
    cat "$log"
  fi
}

# A shell (or CMD after --) inside a running job, e.g. to watch nvidia-smi or py-spy it.
job_sh() {
  local id=""
  [ $# -eq 0 ] || [ "$1" = -- ] || { id="$1"; shift; }
  [ $# -eq 0 ] || [ "$1" = -- ] || die "job sh [ID] [-- CMD...]"
  [ "${1:-}" != -- ] || shift
  local j; j="$(job_find "$id")"
  job_running "$j" || { job_info "$j"; die "$j is not running ($J_STATE)"; }
  if [ $# -gt 0 ]; then
    ux -it -w "$PROJECT" "$j" bash -lc "$(printf '%q ' "$@")"
  else
    ux -it -w "$PROJECT" "$j" bash -l
  fi
}

job_stop() {
  [ -n "${1:-}" ] || die "job stop ID (devbox jobs lists them)"
  local j; j="$(job_find "$1")"
  if ! job_running "$j"; then
    job_info "$j"; echo "devbox: $j is not running ($J_STATE)"; return 0
  fi
  touch "$PROJECT/.devbox/logs/$j.stopped"
  docker stop -t 30 "$j" >/dev/null
  job_end "$j"
  job_info "$j"; echo "devbox: stopped $j ($J_STATE after $J_RAN)"
}

# The same command on the same GPUs as a new job; a running one is stopped first.
job_restart() {
  [ -n "${1:-}" ] || die "job restart ID (devbox jobs lists them)"
  local j argv=() gpus; j="$(job_find "$1")"
  [ -f "$PROJECT/.devbox/logs/$j.cmd" ] \
    || die "$j was started by an older devbox, which kept no exact command; start it again: devbox job -- CMD"
  mapfile -d '' -t argv < "$PROJECT/.devbox/logs/$j.cmd"
  [ ${#argv[@]} -gt 0 ] || die "$j's command (.devbox/logs/$j.cmd) is empty; start it again: devbox job -- CMD"
  job_info "$j"; gpus="$J_GPUS"
  ! job_running "$j" || job_stop "$j"
  job ${gpus:+--gpus "$gpus"} -- "${argv[@]}"
}

# A finished job's container, log, stop mark, words and end.
job_rm() {
  [ -n "${1:-}" ] || die "job rm ID (devbox jobs lists them)"
  local j; j="$(job_find "$1")"
  ! job_running "$j" || die "$j is running (devbox job stop ${j##*-job-} first)"
  job_del "$j"
  echo "devbox: removed $j and its log"
}
job_del() {
  ! docker inspect "$1" >/dev/null 2>&1 || docker rm "$1" >/dev/null
  rm -f "$PROJECT/.devbox/logs/$1".{log,stopped,cmd,state}
}

# Finished jobs (whichever way they ended) and what devbox kept of them: those started more than DAYS
# ago, all but the newest N finished ones, or with neither option every finished one.
jobs_prune() {
  local days="" keep=0 dry=0 j ts t cut=0 fin=() gone=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --older-than) val --older-than "${2:-}" "a number of days"; [[ $2 == +([0-9]) ]] || die "--older-than takes a number of days, e.g. 30"
                    days="$2"; shift 2 ;;
      --keep)       val --keep "${2:-}" "a number of jobs"; [[ $2 == +([0-9]) ]] || die "--keep takes a number of jobs, e.g. 10"
                    keep="$2"; shift 2 ;;
      --dry-run)    dry=1; shift ;;
      *)            die "jobs prune [--older-than DAYS] [--keep N] [--dry-run] [-y]" ;;
    esac
  done
  jobs_reap
  [ -z "$days" ] || cut="$(date -d "$days days ago" +%s)"
  for j in $(job_names); do
    job_info "$j"
    [[ $J_STATE == exit* || $J_STATE == removed ]] && fin+=("$j")
  done
  for j in "${fin[@]:0:$(( ${#fin[@]} > keep ? ${#fin[@]} - keep : 0 ))}"; do
    ts="${j##*-job-}"
    t="$(date -d "${ts:0:8} ${ts:9:2}:${ts:11:2}:${ts:13:2}" +%s)"
    [ -z "$days" ] || [ "$t" -lt "$cut" ] || continue
    gone+=("$j")
    job_info "$j"; echo "  $j ($J_STATE, started ${ts:0:4}-${ts:4:2}-${ts:6:2} ${ts:9:2}:${ts:11:2})"
  done
  [ ${#gone[@]} -gt 0 ] || { echo "devbox: no finished jobs to remove in $PROJECT"; return 0; }
  [ "$dry" = 0 ] || return 0
  confirm "devbox: remove these ${#gone[@]} jobs and their logs?" || return 1
  for j in "${gone[@]}"; do job_del "$j"; done
  echo "devbox: removed ${#gone[@]} jobs and their logs"
}

# --- devbox-jobs: jobs from the container (JOB_MCP) ---------------------------------------------
# A detached host process per container (gh-mcp.py serve-jobs) runs `devbox jobs` and `devbox job
# logs|stop|restart` (JOB_MCP=on: also `devbox job -- CMD`) in the project folder; the container gets
# its socket's folder, and Claude an MCP server (devbox-gh-mcp bridge) that relays to it.
# auto: restart, but off with SAMPLES_ANONYMIZE: there a job reads data Claude must not see, and a
# restarted job runs the project's code as Claude last left it.
jobmcp_mode() {
  case "$JOB_MCP" in
    auto) if [ -n "$SAMPLES_ANONYMIZE" ]; then echo off; else echo restart; fi ;;
    *)    echo "$JOB_MCP" ;;
  esac
}
jobmcp_dir() { echo "$HOME/.devbox/jobs/$1"; }
jobmcp_on() { [ "$(jobmcp_mode)" != off ] && command -v python3 >/dev/null; }
jobmcp_running() { command -v python3 >/dev/null && python3 -I "$DEVBOX_DIR/gh-mcp.py" ping "$(jobmcp_dir "$1")/sock"; }
jobmcp_up() {
  jobmcp_on || return 0
  jobmcp_running "$NAME" && return 0
  local d; d="$(jobmcp_dir "$NAME")"
  mkdir -p "$d" "$PROJECT/.devbox/logs"; chmod 700 "$d"
  # The watchdog and its server end when gh_stop removes the socket's folder.
  (cd "$PROJECT" || exit; setsid bash -c 'while [ -d "${2%/*}" ]; do python3 -I "$0" serve-jobs --project "$1" --sock "$2" --devbox "$3" --session "$4" --mode "$5"
    echo "$(date -Is) devbox-jobs exited ($?), starting it again"; sleep 2; done' \
    "$DEVBOX_DIR/gh-mcp.py" "$PROJECT" "$d/sock" "$SELF" "$SESSION" "$(jobmcp_mode)" </dev/null >>"$PROJECT/.devbox/logs/jobs-mcp.log" 2>&1 & echo $! > "$d/pid")
  local _; for _ in $(seq 20); do jobmcp_running "$NAME" && return 0; sleep 0.1; done
  echo "devbox: devbox-jobs didn't start: $PROJECT/.devbox/logs/jobs-mcp.log" >&2
}

# --- job end notice in Telegram ---------------------------------------------------------------
# The daemon's socket only registers Claude sessions (a hello opens a topic), and the hook bridge is
# each Claude's own loopback port, so neither carries a message from outside Claude. sendMessage
# doesn't compete with the daemon's getUpdates poller, so the notice goes straight to the Bot API,
# into the thread topics.json keeps for the project folder (its Claude session's topic). It is sent
# from the host: the token never enters the job container.
tg_notify_wanted() { [ "$JOB_NOTIFY" != off ] && [ -f "$TG_STATE/.env" ] && [ -f "$TG_STATE/access.json" ]; }

# A detached host process waits for job $1, removes its container and posts how it ended. It
# survives the terminal closing; after a reboot jobs_reap removes what it left.
job_watch() {
  if tg_notify_wanted && ! command -v python3 >/dev/null; then
    echo "devbox: no python3 on the host: no Telegram message when $1 ends" >&2
  fi
  (cd "$PROJECT" || exit; setsid "$SELF" _job-notify "$1" </dev/null >>"$PROJECT/.devbox/logs/notify.log" 2>&1 &)
}

# The notice for finished job $1: how it ended, how long it ran, the command, the log's last lines.
job_report() {
  local log="$PROJECT/.devbox/logs/$1.log" cmd
  job_info "$1"; cmd="$(job_cmd "$1")"
  printf '%s %s: %s after %s\n' "$([ "$J_STATE" = "exit 0" ] && echo ✅ || echo ❌)" "$1" "$J_STATE" "${J_RAN:-?}"
  [ -z "$cmd" ] || printf '$ %.300s\n' "$cmd"
  [ -f "$log" ] || return 0
  printf '%s, last lines:\n\n' "${log#"$PROJECT"/}"
  # Progress bars (\r), colours and long lines would drown the message.
  { tr '\r' '\n' < "$log" | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' | grep -v '^[[:space:]]*$' | tail -n 20 | cut -c1-300; } || true
}

# Posts stdin to every paired chat: in the project's topic, or in the chat itself when the project
# has no topic (yet, or it was deleted). DEVBOX_TG_API points the tests at a local stub.
tg_post() {
  python3 -I -c '
import json, os, sys, urllib.request
state, key = sys.argv[1], sys.argv[2]
text = sys.stdin.buffer.read().decode("utf-8", "replace").strip()
if len(text) > 4000:  # Telegram takes 4096 characters
    text = text[:600] + "\n…\n" + text[-3300:]
env = dict(l.split("=", 1) for l in open(os.path.join(state, ".env")).read().splitlines() if "=" in l)
token = env.get("TELEGRAM_BOT_TOKEN", "").strip().strip("\"\x27")
chats = json.load(open(os.path.join(state, "access.json"))).get("allowFrom", [])
try:
    topics = json.load(open(os.path.join(state, "topics.json")))
except FileNotFoundError:
    topics = {}
api = os.environ.get("DEVBOX_TG_API") or "https://api.telegram.org"
def send(chat, thread):
    body = {"chat_id": chat, "text": text, "disable_web_page_preview": True}
    if thread is not None:
        body["message_thread_id"] = thread
    req = urllib.request.Request(f"{api}/bot{token}/sendMessage", json.dumps(body).encode(),
                                 {"content-type": "application/json"})
    urllib.request.urlopen(req, timeout=20).read()
rc = 0
for chat in chats:
    thread = topics.get(str(chat), {}).get(key)
    for t in ([thread, None] if thread is not None else [None]):
        try:
            send(chat, t)
            break
        except OSError as e:
            err = e
    else:
        rc = 1
        print(f"devbox: telegram {chat}: {err}", file=sys.stderr)
sys.exit(rc)
' "$TG_STATE" "$(readlink -f "$PROJECT")"
}

job_notify() {
  local code; code="$(docker wait "$1")" || return 1
  job_end "$1"
  tg_notify_wanted && command -v python3 >/dev/null || return 0
  job_report "$1" | tg_post && echo "$(date -Is) $1: exit $code, posted to Telegram"
}
