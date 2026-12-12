# shellcheck shell=bash
# Long-running services (devbox serve): a named container per service, like a job but with ports,
# restarted by Docker until `serve stop` (also after a reboot), and no Telegram notice. Sourced by devbox.
# A command that exits 0 is finished: a .finished mark beside its log keeps it from running again
# (its container idles, so serve ls shows it), until serve or serve restart clears the mark.

serve_name() { echo "$NAME-serve-$1"; }
serve_fin() { echo "$PROJECT/.devbox/logs/$1.finished"; }
serve_names() { docker ps -a --filter label=devbox.serve=1 --filter "label=devbox.project=$PROJECT" --format '{{.Names}}' | sort; }

serve() {
  local gpus="" ports=() svc shared="" ip p llm="" allow="" hosts=""
  [ -n "${1:-}" ] && [[ $1 != -* ]] || die "serve NAME [--port N]... [--shared] [--llm NAME] [--gpus G] -- CMD... (devbox serve --help)"
  svc="$1"; shift
  [[ $svc =~ ^[a-z0-9][a-z0-9_.-]*$ ]] || die "serve: '$svc' is not a service name (lower-case letters, digits, . _ -)"
  while [ $# -gt 0 ]; do
    case "$1" in
      --port)   val --port "${2:-}" "a port number"; [[ $2 == +([0-9]) ]] || die "--port takes a number, e.g. 8000"
                ports+=("127.0.0.1:$2:$2"); shift 2 ;;
      --shared) shared=1; shift ;;
      --llm)    val --llm "${2:-}" "a provider's name (devbox llm lists them)"; llm="$2"; shift 2 ;;
      --gpus)   val --gpus "${2:-}" "all, none, a count or device=0,1"; gpus="$2"; shift 2 ;;
      --gpus=*) gpus="${1#--gpus=}"; shift ;;
      --)       shift; break ;;
      -?*)      die "serve: unknown option $1; the command goes after --: devbox serve NAME [--port N]... -- CMD..." ;;
      *)        break ;;
    esac
  done
  [ $# -gt 0 ] || die "serve $svc [--port N]... [--shared] [--llm NAME] [--gpus G] -- CMD..."
  if [ -n "$llm" ]; then
    [ -f "$LLM_DIR/$llm.conf" ] || die "serve --llm: no $LLM_DIR/$llm.conf (devbox llm lists them)"
    # shellcheck disable=SC1090
    LLM_PROVIDER="$llm"; . "$LLM_DIR/$llm.conf"
  fi
  # --shared: other containers reach this machine at their network's gateway (llm-local), in both
  # firewall modes; never 0.0.0.0, so nothing outside the machine does.
  if [ -n "$shared" ]; then
    [ ${#ports[@]} -gt 0 ] || die "serve --shared: which port? --port N"
    proxy_net
    for ip in $(net_gateway bridge) $(net_gateway "$PROXY_NET"); do
      for p in "${ports[@]}"; do [[ $p != 127.0.0.1:* ]] || ports+=("$ip:${p#127.0.0.1:}"); done
    done
  fi
  if [ -n "$gpus" ]; then
    gpus="$(gpus_value "serve: --gpus" "$gpus")" || exit 1
    GPUS="$gpus"
  fi
  local sname log fin; sname="$(serve_name "$svc")"; log="$PROJECT/.devbox/logs/$sname.log"; fin="$(serve_fin "$sname")"
  if docker inspect "$sname" >/dev/null 2>&1; then
    [ "$(docker inspect -f '{{.State.Running}}' "$sname")" != true ] || [ -e "$fin" ] \
      || die "$svc is already running (devbox serve stop $svc, then serve it again)"
    docker rm -f "$sname" >/dev/null
  fi
  need_image; need_box_image
  conda_need
  mkdir -p "$(dirname "$log")"; rm -f "$fin"
  local a=(run -d --name "$sname" --hostname "$sname" --restart unless-stopped --label devbox.serve=1
    --label devbox.serve.name="$svc" --label devbox.serve.cmd="$*" --label devbox.serve.ports="${ports[*]}")
  [ -z "$llm" ] || llm_domains
  box_args job "$sname"
  for p in "${ports[@]}"; do a+=(-p "$p"); done
  # --llm: a service in front of the model servers (a router) reaches them at llm-local, as OpenCode does.
  [ -z "$llm" ] || { llm_servers; llm_allow; }
  # Each (re)start appends to the log under a marker line, so Docker's restarts show in it.
  local ql qf; ql="$(printf '%q' "$log")"; qf="$(printf '%q' "$fin")"
  run_box "$sname" "${a[@]}" "$BOX_IMAGE" bash -lc "set -o pipefail; [ ! -e $qf ] || exec sleep infinity; \
echo \"--- \$(date -Is) started\" >> $ql; $(printf '%q ' "$@") 2>&1 | tee -a $ql \
&& { echo \"--- \$(date -Is) finished\" >> $ql; touch $qf; exec sleep infinity; }"
  echo "devbox: $svc started as $sname${ports[*]:+ on ${ports[*]}}${gpus:+ (GPUs $GPUS)}, log: $log (devbox serve logs -f $svc)"
}

serve_find() {
  [ -n "${1:-}" ] || die "serve $2 NAME (devbox serve ls lists them)"
  local sname; sname="$(serve_name "$1")"
  docker inspect "$sname" >/dev/null 2>&1 || [ -f "$PROJECT/.devbox/logs/$sname.log" ] || die "no service '$1' in $PROJECT (devbox serve ls)"
  echo "$sname"
}

serve_ls() {
  local s all state restarts ports; all="$(serve_names)"
  [ -n "$all" ] || { echo "devbox: no services in $PROJECT (devbox serve NAME -- CMD)"; return 0; }
  printf '%-16s %-11s %-8s %-24s %s\n' SERVICE STATE RESTARTS PORTS COMMAND
  for s in $all; do
    read -r state restarts < <(docker inspect -f '{{.State.Status}} {{.RestartCount}}' "$s")
    [ "$state" != running ] || [ ! -e "$(serve_fin "$s")" ] || state=finished
    ports="$(label "$s" devbox.serve.ports)"; [ "$ports" != "<no value>" ] || ports=""
    printf '%-16s %-11s %-8s %-24s %s\n' "$(label "$s" devbox.serve.name)" "$state" "$restarts" "${ports:--}" "$(label "$s" devbox.serve.cmd)"
  done
}

serve_logs() {
  local follow="" n=200 s log
  while :; do
    case "${1:-}" in
      -f) follow=1; shift ;;
      -n) [[ ${2:-} == +([0-9]) ]] || die "serve logs -n takes a number of lines"; n="$2"; shift 2 ;;
      *)  break ;;
    esac
  done
  s="$(serve_find "${1:-}" logs)"; log="$PROJECT/.devbox/logs/$s.log"
  [ -f "$log" ] || { if [ -n "$follow" ]; then follow_logs "$s"; else docker logs --tail "$n" "$s"; fi; return; }
  if [ -n "$follow" ]; then exec tail -n 50 -F "$log"; else tail -n "$n" "$log"; fi
}

# The same container again: its command, ports and GPUs, with the project's files as they are now.
# A changed setting, image or port needs serve stop and serve again.
serve_restart() {
  local s; s="$(serve_find "${1:-}" restart)"
  docker inspect "$s" >/dev/null 2>&1 || die "$1 was stopped and removed: serve it again (devbox serve $1 [--port N]... -- CMD...)"
  rm -f "$(serve_fin "$s")"; docker restart -t 30 "$s" >/dev/null
  echo "devbox: restarted $1 (devbox serve logs -f $1)"
}

serve_stop() {
  local s; s="$(serve_find "${1:-}" stop)"
  docker inspect "$s" >/dev/null 2>&1 || { echo "devbox: $1 is not running"; return 0; }
  docker stop -t 30 "$s" >/dev/null
  docker rm "$s" >/dev/null
  rm -f "$PROXY_DIR/clients/$s" "$(serve_fin "$s")"
  echo "devbox: stopped $1 (log kept: .devbox/logs/$s.log)"
}
