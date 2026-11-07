# shellcheck shell=bash
# Full-size runs in their own containers (devbox job), and their notice in Telegram. Sourced by devbox.

# Full-size run in its own container: same image, env, mounts and GPU as Claude's, but no Claude,
# conda read-only, output only to the project and RW_MOUNTS. Listed by `devbox jobs` and `devbox ls`.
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
  local ts jname log n=1; ts="$(date +%Y%m%d-%H%M%S)"; jname="$NAME-job-$ts"
  # Two jobs in the same second: -2, -3, …
  while docker inspect "$jname" >/dev/null 2>&1 || [ -e "$PROJECT/.devbox/logs/$jname.log" ]; do
    n=$((n + 1)); jname="$NAME-job-$ts-$n"
  done
  log="$PROJECT/.devbox/logs/$jname.log"; mkdir -p "$(dirname "$log")"
  local a=(run -d --name "$jname" --hostname "$jname" --label devbox.job=1
    --label devbox.job.cmd="$*" --label devbox.job.gpus="$GPUS")
  box_args job "$jname"
  run_box "$jname" "${a[@]}" "$BOX_IMAGE" bash -lc "set -o pipefail; $(printf '%q ' "$@") 2>&1 | tee $(printf '%q' "$log")"
  echo "devbox: $jname started${gpus:+ (GPUs $GPUS)}, log: $log (devbox jobs; devbox job logs -f ${jname##*-job-})"
  job_watch "$jname"
}

# This project's jobs, oldest first: their containers, and the logs of those `devbox prune` removed.
job_names() {
  { docker ps -a --filter label=devbox.job=1 --filter "label=devbox.project=$PROJECT" --format '{{.Names}}'
    find "$PROJECT/.devbox/logs" -maxdepth 1 -name '*-job-*.log' -printf '%f\n' 2>/dev/null | sed 's/\.log$//' || true
  } | awk 'NF && !seen[$0]++ {n = split($0, p, "-job-"); print p[n], $0}' | sort | cut -d' ' -f2
}

# A job by its name or a suffix of its timestamp (20261029-101500, 101500); no ID: the newest.
job_find() {
  local id="${1:-}" j all=() m=()
  mapfile -t all < <(job_names)
  [ ${#all[@]} -gt 0 ] || die "no jobs in $PROJECT yet (devbox job -- CMD)"
  [ -n "$id" ] || { echo "${all[-1]}"; return 0; }
  for j in "${all[@]}"; do
    [ "$j" = "$id" ] && { echo "$j"; return 0; }
    [[ $j == *-job-*"$id" ]] && m+=("$j")
  done
  [ ${#m[@]} -gt 0 ] || die "no job '$id' in $PROJECT (devbox jobs)"
  [ ${#m[@]} -eq 1 ] || die "'$id' matches ${m[*]}; give more of it"
  echo "${m[0]}"
}

dur() {
  local s="$1"
  if [ "$s" -lt 60 ]; then echo "${s}s"; elif [ "$s" -lt 3600 ]; then printf '%dm%02ds\n' $((s / 60)) $((s % 60))
  elif [ "$s" -lt 86400 ]; then printf '%dh%02dm\n' $((s / 3600)) $((s % 3600 / 60))
  else printf '%dd%02dh\n' $((s / 86400)) $((s % 86400 / 3600)); fi
}

# Sets J_STATE (running, exit N, removed…), J_RAN (how long it ran or has been running) and J_GPUS for job $1.
job_info() {
  local code oom start end
  J_RAN="" J_GPUS=""
  read -r J_STATE code oom start end < <(docker inspect -f \
    '{{.State.Status}} {{.State.ExitCode}} {{.State.OOMKilled}} {{.State.StartedAt}} {{.State.FinishedAt}}' "$1" 2>/dev/null) \
    || { J_STATE=removed; return 0; }
  J_GPUS="$(label "$1" devbox.job.gpus)"; [ "$J_GPUS" != "<no value>" ] || J_GPUS=""
  case "$J_STATE" in
    running) end="$(date +%s)" ;;
    exited)  end="$(date -d "$end" +%s)"; J_STATE="exit $code"
             # The exit code of a stopped job is the command's (143, 1, …); `job stop` leaves a mark.
             [ -f "$PROJECT/.devbox/logs/$1.stopped" ] && code=143
             case "$code" in
               143) J_STATE+=" (stopped)" ;;
               137) if [ "$oom" = true ]; then J_STATE+=" (out of memory)"; else J_STATE+=" (killed)"; fi ;;
             esac ;;
    *)       return 0 ;;
  esac
  J_RAN="$(dur $((end - $(date -d "$start" +%s))))"
}

jobs_ls() {
  local j ts all; all="$(job_names)"
  [ -n "$all" ] || { echo "devbox: no jobs in $PROJECT yet (devbox job -- CMD)"; return 0; }
  printf '%-40s %-18s %-12s %-8s %-12s %s\n' JOB STATE STARTED RAN GPUS LOG
  for j in $all; do
    job_info "$j"; ts="${j##*-job-}"
    printf '%-40s %-18s %-12s %-8s %-12s %s\n' "$j" "$J_STATE" "${ts:4:2}-${ts:6:2} ${ts:9:2}:${ts:11:2}" \
      "${J_RAN:--}" "${J_GPUS:--}" "$([ -f "$PROJECT/.devbox/logs/$j.log" ] && echo ".devbox/logs/$j.log" || echo -)"
  done
}

# The job's log (it sits in the project, same path as inside); -f follows it until the job ends.
job_logs() {
  local follow="" j log t w
  [ "${1:-}" = -f ] && { follow=1; shift; }
  j="$(job_find "${1:-}")"; log="$PROJECT/.devbox/logs/$j.log"
  [ -f "$log" ] || { if [ -n "$follow" ]; then follow_logs "$j"; else docker logs "$j"; fi; return; }
  if [ -n "$follow" ] && [ "$(docker inspect -f '{{.State.Running}}' "$j" 2>/dev/null)" = true ]; then
    tail -n 50 -F "$log" & t=$!
    docker wait "$j" >/dev/null 2>&1 & w=$!
    trap 'kill -9 "$t" "$w" 2>/dev/null; exit 130' INT TERM
    wait "$w" || true
    sleep 1; kill "$t" 2>/dev/null; wait "$t" 2>/dev/null || true
    job_info "$j"; echo "devbox: $j ended: $J_STATE after $J_RAN"
  else
    cat "$log"
  fi
}

job_stop() {
  [ -n "${1:-}" ] || die "job stop ID (devbox jobs lists them)"
  local j; j="$(job_find "$1")"
  if [ "$(docker inspect -f '{{.State.Running}}' "$j" 2>/dev/null)" != true ]; then
    job_info "$j"; echo "devbox: $j is not running ($J_STATE)"; return 0
  fi
  touch "$PROJECT/.devbox/logs/$j.stopped"
  docker stop -t 30 "$j" >/dev/null
  job_info "$j"; echo "devbox: stopped $j ($J_STATE after $J_RAN)"
}

# --- job end notice in Telegram ---------------------------------------------------------------
# The daemon's socket only registers Claude sessions (a hello opens a topic), and the hook bridge is
# each Claude's own loopback port, so neither carries a message from outside Claude. sendMessage
# doesn't compete with the daemon's getUpdates poller, so the notice goes straight to the Bot API,
# into the thread topics.json keeps for the project folder (its Claude session's topic). It is sent
# from the host: the token never enters the job container.
tg_notify_wanted() { [ "$JOB_NOTIFY" != off ] && [ -f "$TG_STATE/.env" ] && [ -f "$TG_STATE/access.json" ]; }

# A detached host process waits for job $1 and posts how it ended. It survives the terminal
# closing; after a reboot there is nothing to report (the job is gone too).
job_watch() {
  tg_notify_wanted || return 0
  command -v python3 >/dev/null || { echo "devbox: no python3 on the host: no Telegram message when $1 ends" >&2; return 0; }
  (cd "$PROJECT" || exit; setsid "$SELF" _job-notify "$1" </dev/null >>"$PROJECT/.devbox/logs/notify.log" 2>&1 &)
}

# The notice for finished job $1: how it ended, how long it ran, the command, the log's last lines.
job_report() {
  local log="$PROJECT/.devbox/logs/$1.log" cmd
  job_info "$1"; cmd="$(label "$1" devbox.job.cmd 2>/dev/null || true)"
  printf '%s %s: %s after %s\n' "$([ "$J_STATE" = "exit 0" ] && echo ✅ || echo ❌)" "$1" "$J_STATE" "${J_RAN:-?}"
  [ -z "$cmd" ] || [ "$cmd" = "<no value>" ] || printf '$ %.300s\n' "$cmd"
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
  job_report "$1" | tg_post && echo "$(date -Is) $1: exit $code, posted to Telegram"
}
