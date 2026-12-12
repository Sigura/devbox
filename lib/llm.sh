# shellcheck shell=bash
# devbox llm: this machine's model providers for OpenCode (~/.config/devbox/llm/NAME.conf, read as
# LLM_PROVIDER by the settings), their health, and attaching one to a project. Sourced by devbox.

llm_names() { local f; for f in "$LLM_DIR"/*.conf; do [ -f "$f" ] && basename "$f" .conf; done; return 0; }

# The servers of provider $1, one per line: "ID URL STATE". Asked from the host, where llm-local is
# 127.0.0.1 (devbox serve publishes there too); /health is llama.cpp's and vLLM's.
llm_health() {
  local s id url rest base state key
  # shellcheck disable=SC1090
  ( LLM_SERVERS=(); . "$LLM_DIR/$1.conf"
    for s in ${LLM_SERVERS[@]+"${LLM_SERVERS[@]}"}; do
      read -r id url rest <<<"$s"
      base="$(sed -E 's#^(https?://[^/]+).*#\1#; s#//llm-local#//127.0.0.1#' <<<"$url")"
      key="$(sed -nE 's#(^| )key=([^ ]+).*#\2#p' <<<"$rest")"; key="${key/#\~/$HOME}"
      if ! command -v curl >/dev/null; then state="unknown (no curl on this machine)"
      elif llm_hosted "$url" >/dev/null; then   # a hosted API has no /health: its model list, with the key
        if curl -fsS -m 5 -o /dev/null -H @<([ -z "$key" ] || printf 'Authorization: Bearer %s\n' "$(cat "$key")") "${url%/}/models" 2>/dev/null
        then state=answers; else state="no answer from /models"; fi
      elif curl -fsS -m 3 -o /dev/null "$base/health" 2>/dev/null; then state=answers
      else state="no answer"; fi
      echo "$id $url $state"
    done )
}
# The folders of provider $1, one per line: "ok|missing TEXT". A config folder with what OpenCode
# takes from it (agent/, command/ or their plurals: NAME.md), a tools folder with its commands.
llm_folders() {
  local k d f t names
  # shellcheck disable=SC1090
  ( LLM_CONFIG_DIR="" LLM_TOOLS_DIR=""; . "$LLM_DIR/$1.conf"
    for k in LLM_CONFIG_DIR LLM_TOOLS_DIR; do
      d="${!k/#\~/$HOME}"; [ -n "$d" ] || continue
      [ -d "$d" ] || { echo "missing $k $d: no such folder"; continue; }
      if [ "$k" = LLM_TOOLS_DIR ]; then
        names=""; for f in "$d"/*; do [ -f "$f" ] && [ -x "$f" ] && names+=" ${f##*/}"; done
        echo "ok tools $d:${names:- none}"; continue
      fi
      echo "ok config $d:$(for t in agent command; do
        names=""; for f in "$d/$t"/*.md "$d/${t}s"/*.md; do [ -f "$f" ] && names+=" $(basename "$f" .md)"; done
        printf ' %ss:%s;' "$t" "${names:- none}"
      done)$([ -f "$d/opencode.json" ] || [ -f "$d/opencode.jsonc" ] && echo " opencode.json")"
    done )
}
llm_users() { docker ps --filter "label=devbox.llm=$1" --format '{{.Names}}' 2>/dev/null | sort | paste -sd' ' -; }

llm_ls() {
  local n id url state users all; all="$(llm_names)"
  [ -n "$all" ] || { echo "devbox: no model providers on this machine ($LLM_DIR/NAME.conf; docs/opencode.md shows one)"; return 0; }
  for n in $all; do
    users="$(llm_users "$n")"
    echo "$n$([ "$n" != "$LLM_PROVIDER" ] || echo " (this project)"): used by ${users:-no running container}"
    while read -r id url state; do printf '  %-28s %-32s %s\n' "$id" "$url" "$state"; done < <(llm_health "$n")
    while read -r state url; do echo "  $url"; done < <(llm_folders "$n")
  done
}

# The devbox service of any project that publishes host port $1: "STATE PROJECT SERVICE", STATE being
# docker's, or finished.
llm_serve_of() {
  local name state proj svc ports
  while IFS=$'\t' read -r name state proj svc ports; do
    [[ " $ports" == *":$1:"* ]] || continue
    [ "$state" != running ] || [ ! -e "$proj/.devbox/logs/$name.finished" ] || state=finished
    echo "$state $proj $svc"; return 0
  done < <(docker ps -a --filter label=devbox.serve=1 --format \
    '{{.Names}}	{{.State}}	{{.Label "devbox.project"}}	{{.Label "devbox.serve.name"}}	{{.Label "devbox.serve.ports"}}' 2>/dev/null)
}

# doctor's FAIL for server $1 at $2 that gave no /health answer, with the next step for the service behind
# its port: its log while it runs, a restart (doctor --fix) once it stopped, else how to serve it.
llm_no_answer() {
  local what="model $1 ($LLM_PROVIDER): no answer from its /health ($2)" port state proj svc
  port="$(sed -nE 's#^https?://[^/:]+:([0-9]+).*#\1#p' <<<"$2")"
  [ -n "$port" ] || { port=80; [[ $2 != https:* ]] || port=443; }
  read -r state proj svc < <(llm_serve_of "$port"; echo)
  case "$state" in
    running)    d_fail "$what: service $svc of $proj runs; a model still loading answers once it's up, its log says: cd $proj && devbox serve logs $svc" ;;
    restarting) d_fail "$what: service $svc of $proj keeps restarting (its command fails); why: cd $proj && devbox serve logs $svc" ;;
    "")         d_fail "$what: no devbox service publishes port $port: serve it in the model's project: devbox serve NAME --port $port --shared -- CMD; or ask Claude there: \"Serve the model $1 with devbox serve --port $port --shared, so that $2 answers on /health.\"" ;;
    *)          d_issue fail "$what: service $svc of $proj is $state: cd $proj && devbox serve restart $svc" \
                  "cd $(printf %q "$proj") && $(printf '%q ' "$SELF") serve restart $(printf %q "$svc")" ;;
  esac
}

# doctor's lines: a server that doesn't answer fails the check only for the provider this project uses.
llm_doctor() {
  local n id url state users cmds
  for n in $(llm_names); do
    users="$(llm_users "$n")"
    while read -r id url state; do
      if [ "$state" = answers ]; then d_ok "model $id ($n): $url answers; used by ${users:-no running container}"
      elif [ "$n" = "$LLM_PROVIDER" ] && [ "$state" = "no answer" ]; then llm_no_answer "$id" "$url"
      elif [ "$n" = "$LLM_PROVIDER" ] && [ "$state" = "no answer from /models" ]; then
        d_fail "model $id ($n): hosted, no answer from ${url%/}/models: check its key file, and that this machine reaches the host"
      else d_note "model $id ($n): $url: $state; used by ${users:-no running container}"; fi
    done < <(llm_health "$n")
    while read -r state url; do
      if [ "$state" = ok ] && [[ $url == "tools "* ]]; then
        if [ "${url#*: }" = none ]; then cmds=0; else cmds="$(wc -w <<<"${url#*: }")"; fi
        d_ok "model provider $n: ${url%%: *}: $cmds command(s) (devbox llm names them)"
      elif [ "$state" = ok ]; then d_ok "model provider $n: $url"
      elif [ "$n" = "$LLM_PROVIDER" ]; then d_fail "model provider $n: $url, so devbox up stops: make it or fix the path in $LLM_DIR/$n.conf"
      else d_note "model provider $n: $url"; fi
    done < <(llm_folders "$n")
  done
}

llm_use() {
  local keep=0
  [ "${1:-}" != --keep ] || { keep=1; shift; }
  [ $# -eq 1 ] || die "llm use [--keep] NAME (devbox llm lists them)"
  [ -f "$LLM_DIR/$1.conf" ] || die "llm use: no $LLM_DIR/$1.conf (devbox llm lists them; docs/opencode.md shows one)"
  in_project
  if [ $keep = 1 ]; then . "$DEVBOX_DIR/wizard.sh"; CHANGED=0; conf_put LLM_PROVIDER "LLM_PROVIDER=$1"
  else echo "devbox: OpenCode on $1 in $NAME until it is made again (restart, upgrade); lasting: devbox llm use --keep $1"; fi
  DEVBOX_LLM_USE="$1" exec "$SELF" ${SESSION:+-s "$SESSION"} restart
}

llm_off() {
  local f="$PROJECT/.devbox.conf" l
  in_project
  l="$(label "$NAME" devbox.llm 2>/dev/null || true)"
  [ -n "$LLM_PROVIDER" ] || { [ -n "$l" ] && [ "$l" != "<no value>" ]; } || { echo "devbox: $NAME uses no model provider"; llm_pinned_note; return 0; }
  if grep -qs '^LLM_PROVIDER=' "$f"; then
    grep -v '^LLM_PROVIDER=' "$f" > "$f.new" || true; mv "$f.new" "$f"
    echo "devbox: removed LLM_PROVIDER from .devbox.conf"
  fi
  llm_pinned_note
  DEVBOX_LLM_USE="" exec "$SELF" ${SESSION:+-s "$SESSION"} restart
}
llm_pinned_note() {
  local f
  for f in "$PROJECT/.devbox.conf" "$GLOBAL_CONF"; do
    grep -qs '^AGENT=opencode' "$f" || continue
    echo "devbox: AGENT=opencode in ${f/#"$HOME"/\~} keeps OpenCode; Claude Code: devbox agent claude [--keep]" >&2; return 0
  done
}

# Claude Code needs no provider, and LLM_PROVIDER means OpenCode: devbox agent claude goes without it.
agent_use() {
  local keep=0 f="$PROJECT/.devbox.conf"
  [ "${1:-}" != --keep ] || { keep=1; shift; }
  [ "${2:-}" != --keep ] || { keep=1; set -- "$1"; }
  case "${1:-}" in claude|opencode) ;; *) die "agent claude|opencode [--keep]" ;; esac
  [ $# -eq 1 ] || die "agent claude|opencode [--keep]"
  in_project
  if [ $keep = 1 ]; then
    . "$DEVBOX_DIR/wizard.sh"; CHANGED=0; conf_put AGENT "AGENT=$1"
    if [ "$1" = claude ] && grep -qs '^LLM_PROVIDER=' "$f"; then
      grep -v '^LLM_PROVIDER=' "$f" > "$f.new" || true; mv "$f.new" "$f"
      echo "devbox: removed LLM_PROVIDER from .devbox.conf"
    fi
  else echo "devbox: $1 in $NAME until it is made again (restart, upgrade); lasting: devbox agent $1 --keep"; fi
  if [ "$1" = claude ]; then DEVBOX_AGENT_USE=claude DEVBOX_LLM_USE="" exec "$SELF" ${SESSION:+-s "$SESSION"} restart; fi
  DEVBOX_AGENT_USE=opencode exec "$SELF" ${SESSION:+-s "$SESSION"} restart
}
