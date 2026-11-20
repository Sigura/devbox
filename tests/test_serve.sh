#!/usr/bin/env bash
# devbox serve against a stub docker: the container it makes (ports, restart policy, labels, log),
# refusing a second copy, serve ls / logs / stop.
. "$(dirname "$0")/lib.sh"
echo "test_serve"

mkdir -p "$T/bin" "$T/proj" "$T/st"; (cd "$T/proj" && git init -q)
P="$(readlink -f "$T/proj")"
export STUB_LOG="$T/docker.log" STUB_ST="$T/st" STUB_PROJ="$P"
# Each container is a file in $STUB_ST holding its state; its labels sit next to it.
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
last="${*: -1}"; f="$STUB_ST/$last"
case "$1" in
  image) exit 0 ;;
  network) [[ $* != *Gateway* ]] || { [[ $* == *" bridge "* ]] && echo 172.17.0.1 || echo 172.30.0.1; }; exit 0 ;;
  ps) [[ $* == *devbox.serve=1*"devbox.project=$STUB_PROJ"* ]] && ls "$STUB_ST" | grep -v '\.' ; exit 0 ;;
  inspect)
    [ -f "$f" ] || exit 1
    case "${3:-}" in
      *State.Running*)        [ "$(cat "$f")" = running ] && echo true || echo false ;;
      *State.Status*)         echo "$(cat "$f") 2" ;;
      *devbox.serve.name*)    echo "${last##*-serve-}" ;;
      *devbox.serve.ports*)   cat "$f.ports" ;;
      *devbox.serve.cmd*)     cat "$f.cmd" ;;
    esac ;;
  run) n="$(sed -n 's/.*--name \([^ ]*\) .*--label devbox.serve=1.*/\1/p' <<<"$*")"
       [ -z "$n" ] || { echo running > "$STUB_ST/$n"; echo "127.0.0.1:8000:8000" > "$STUB_ST/$n.ports"; echo "srv" > "$STUB_ST/$n.cmd"; } ;;
  stop) echo exited > "$f" ;;
  rm) rm -f "$STUB_ST/$last"* ;;
  logs) [ "${2:-}" != -f ] || { trap '' INT; exec sleep 30; } ;;   # a CLI that doesn't exit on Ctrl+C
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
printf "GPUS=none\nROLE=none\n" > .devbox.conf

run_line() { grep -- '--label devbox.serve=1' "$STUB_LOG" | tail -1; }
: > "$STUB_LOG"; out="$("$DEVBOX" serve legacy --port 8000 --port 8888 -- ./scripts/start.sh legacy-server 2>&1)" || fail "serve: $out"
has "own container" "$(run_line)" "--name proj-serve-legacy "
has "restarted by docker" "$(run_line)" "--restart unless-stopped "
has "port 8000 on localhost" "$(run_line)" "-p 127.0.0.1:8000:8000 "
has "port 8888 on localhost" "$(run_line)" "-p 127.0.0.1:8888:8888 "
has "command label" "$(run_line)" "--label devbox.serve.cmd=./scripts/start.sh legacy-server "
has "project label" "$(run_line)" "--label devbox.project=$P "
has "appends to its log" "$(run_line)" "tee -a $P/.devbox/logs/proj-serve-legacy.log"
has "says how to follow" "$out" "devbox serve logs -f legacy"
[ ! -e .devbox/logs/notify.log ] && ok "no Telegram watcher" || fail "no Telegram watcher"

has "second copy refused" "$("$DEVBOX" serve legacy -- other 2>&1 || true)" "already running"
has "bad name refused" "$("$DEVBOX" serve 'a;b' -- x 2>&1 || true)" "not a service name"
has "needs a command" "$("$DEVBOX" serve legacy --port 1 2>&1 || true)" "serve legacy [--port N]"
has "--port takes a number" "$("$DEVBOX" serve legacy --port 80,81 -- x 2>&1 || true)" "--port takes a number"

out="$("$DEVBOX" serve 2>&1)"
has "ls: the service" "$out" "legacy"
has "ls: its ports" "$out" "127.0.0.1:8000:8000"
has "ls: its restarts" "$out" "running     2"

ctrl_c "logs -f without a log file: Ctrl+C ends it" "$DEVBOX" serve logs -f legacy
printf -- '--- start\nline 1\nline 2\n' > .devbox/logs/proj-serve-legacy.log
has "logs: from the log file" "$("$DEVBOX" serve logs legacy 2>&1)" "line 2"
has "logs: unknown name" "$("$DEVBOX" serve logs nope 2>&1 || true)" "no service 'nope'"
eq "logs -n: that many lines" "$("$DEVBOX" serve logs -n 1 legacy 2>&1)" "line 2"

: > "$STUB_LOG"; out="$("$DEVBOX" serve restart legacy 2>&1)" || fail "serve restart: $out"
has "restart: says so" "$out" "restarted legacy"
has "restart: the same container" "$(cat "$STUB_LOG")" "docker restart -t 30 proj-serve-legacy"
has "restart: unknown name" "$("$DEVBOX" serve restart nope 2>&1 || true)" "no service 'nope'"

: > "$STUB_LOG"; out="$("$DEVBOX" serve stop legacy 2>&1)"
has "stop: says so" "$out" "stopped legacy"
has "stop: docker stop" "$(cat "$STUB_LOG")" "docker stop -t 30 proj-serve-legacy"
has "stop: removed" "$(cat "$STUB_LOG")" "docker rm proj-serve-legacy"
[ -f .devbox/logs/proj-serve-legacy.log ] && ok "stop: log kept" || fail "stop: log kept"
has "ls: none left" "$("$DEVBOX" serve ls 2>&1)" "no services"
has "restart: a removed one is to serve again" "$("$DEVBOX" serve restart legacy 2>&1 || true)" "serve it again"

# --shared: also on the gateways of the containers' networks (llm-local), never on every address.
: > "$STUB_LOG"; out="$("$DEVBOX" serve llm --port 8086 --shared -- srv 2>&1)" || fail "serve --shared: $out"
has "shared: localhost" "$(run_line)" "-p 127.0.0.1:8086:8086 "
has "shared: the bridge's gateway" "$(run_line)" "-p 172.17.0.1:8086:8086 "
has "shared: devbox-net's gateway" "$(run_line)" "-p 172.30.0.1:8086:8086 "
eq "shared: not on every address" "$(run_line | grep -c -- '-p 8086\|0\.0\.0\.0' || true)" 0
mkdir -p "$HOME/.config/devbox/llm"; echo 'LLM_SERVERS=("big http://llm-local:8080/v1")' > "$HOME/.config/devbox/llm/local.conf"
printf "GPUS=none\nROLE=none\nFIREWALL=1\n" > .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" serve router --port 8090 --shared --llm local -- srv 2>&1)" || fail "serve --llm: $out"
has "llm: llm-local in the service" "$(run_line)" "--add-host llm-local:172.17.0.1 "
has "llm: the provider's ports let through" "$(run_line)" "-e DEVBOX_LLM_ALLOW=172.17.0.1:8080 "
has "llm: unknown provider" "$("$DEVBOX" serve r2 --llm nope -- srv 2>&1 || true)" "no $HOME/.config/devbox/llm/nope.conf"
printf "GPUS=none\nROLE=none\n" > .devbox.conf
has "shared: needs a port" "$("$DEVBOX" serve llm2 --shared -- srv 2>&1 || true)" "which port"

# A stopped one is replaced, not refused.
echo exited > "$T/st/proj-serve-legacy"
: > "$STUB_LOG"; out="$("$DEVBOX" serve legacy -- srv 2>&1)" || fail "serve over a stopped one: $out"
has "stopped one removed first" "$(cat "$STUB_LOG")" "docker rm -f proj-serve-legacy"
done_
