#!/usr/bin/env bash
# FIREWALL=proxy wiring against a stub docker: network + proxy container, per-container proxy
# identity and allowlist, Telegram keeping the IP allowlist, net allow/denied, prune, down.
. "$(dirname "$0")/lib.sh"
echo "test_proxy_cli"

mkdir -p "$T/bin" "$T/proj" "$T/conda"; (cd "$T/proj" && git init -q && touch README.md)   # not empty: no role template
export STUB_LOG="$T/docker.log" STUB_STATE="$T/state" STUB_PROJ="$T/proj"; mkdir -p "$STUB_STATE"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
last="${*: -1}"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "network inspect")
    [ -f "$STUB_STATE/net" ] || exit 1
    [ "$3" = -f ] && echo "172.30.0.0/16 "; exit 0 ;;
  "network create") touch "$STUB_STATE/net" ;;
  "inspect "*) [ -f "$STUB_STATE/c-$last" ] || exit 1
    case "$*" in *State.Running*) echo true ;; *devbox.project*) echo "$STUB_PROJ" ;; esac ;;
  "run "*) for a in "$@"; do case "$a" in --name) n=1 ;; *) [ -n "${n:-}" ] && { touch "$STUB_STATE/c-$a"; n=""; } ;; esac; done ;;
  "rm -f") rm -f "$STUB_STATE/c-$last" ;;
  "ps "*) exit 0 ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
printf 'GPUS=none\nCONDA_ROOT=%s\nCONDA_ENV=base\nFIREWALL=proxy\nALLOW_DOMAINS="api.example.com .hf.co"\n' "$T/conda" > .devbox.conf

"$DEVBOX" up >/dev/null 2>&1 || fail "up"
log="$(cat "$STUB_LOG")"; prj="$(grep -- '--name proj ' <<<"$log" || true)"; px="$(grep -- '--name devbox-proxy ' <<<"$log" || true)"
has "network created" "$log" "network create --label devbox.net=1 devbox-net"
has "proxy container" "$px" "--network devbox-net --label devbox.proxy=1"
has "proxy runs the script" "$px" "node /usr/local/share/devbox/devbox-proxy.mjs"
has "proxy sees its dir" "$px" "-v $HOME/.devbox/proxy:$HOME/.devbox/proxy "
eq "proxy is not firewalled" "$(grep -c 'DEVBOX_FIREWALL' <<<"$px" || true)" 0
eq "proxy before project" "$(grep -n -- '--name devbox-proxy \|--name proj ' <<<"$log" | cut -d: -f1 | paste -sd' ')" \
  "$(grep -n -- '--name devbox-proxy ' <<<"$log" | cut -d: -f1) $(grep -n -- '--name proj ' <<<"$log" | cut -d: -f1)"
has "project on the proxy network" "$prj" "--network devbox-net"
has "no DNS but container names" "$prj" "--dns 192.0.2.1"
has "project firewall: proxy only" "$prj" "DEVBOX_FIREWALL=proxy"
has "firewall knows the proxy subnet" "$prj" "DEVBOX_PROXY_NET=172.30.0.0/16"
tok="$(head -1 "$HOME/.devbox/proxy/clients/proj")"
[ ${#tok} -eq 32 ] && ok "token made" || fail "token made: [$tok]"
has "proxy URL carries name and token" "$prj" "HTTPS_PROXY=http://proj:$tok@devbox-proxy:3128"
has "lower-case too (git, curl)" "$prj" "https_proxy=http://proj:$tok@devbox-proxy:3128"
eq "client allowlist" "$(tail -n +2 "$HOME/.devbox/proxy/clients/proj" | paste -sd' ')" "api.example.com .hf.co"
eq "client file private" "$(stat -c %a "$HOME/.devbox/proxy/clients/proj")" 600
eq "no IP allowlist env in proxy mode" "$(grep -c 'DEVBOX_ALLOW_DOMAINS' <<<"$prj" || true)" 0

# Second container start: proxy and network reused.
: > "$STUB_LOG"; rm -f "$STUB_STATE/c-proj"; "$DEVBOX" up >/dev/null 2>&1
eq "proxy reused" "$(grep -c -- '--name devbox-proxy \|network create' "$STUB_LOG" || true)" 0
[ "$(head -1 "$HOME/.devbox/proxy/clients/proj")" != "$tok" ] && ok "new token per container" || fail "new token per container"

# net allow: kept in .devbox.conf, applied to the running containers' lists at once.
touch "$HOME/.devbox/proxy/clients/proj-job-20261029-120000"
out="$("$DEVBOX" net allow cdn-lfs.huggingface.co 2>&1)"
has "net allow: in effect now" "$out" "in effect now"
has "net allow: kept in conf" "$(cat .devbox.conf)" 'ALLOW_DOMAINS+=" cdn-lfs.huggingface.co"'
has "net allow: live for the container" "$(cat "$HOME/.devbox/proxy/clients/proj")" "cdn-lfs.huggingface.co"
has "net allow: live for its jobs" "$(cat "$HOME/.devbox/proxy/clients/proj-job-20261029-120000")" "cdn-lfs.huggingface.co"
eq "net allow: once" "$("$DEVBOX" net allow cdn-lfs.huggingface.co >/dev/null; grep -c cdn-lfs .devbox.conf)" 1
has "net allow: names only" "$("$DEVBOX" net allow 'a b;rm' 2>&1 || true)" "not a host name"
has "devbox reads it" "$("$DEVBOX" config)" "cdn-lfs.huggingface.co"

# net denied: this project's denials, counted.
printf '%s\n' "2026-10-29T10:00:00Z DENY proj GET evil.test:80" "2026-10-29T10:00:01Z DENY proj-job-20261029-120000 CONNECT evil.test:443" \
  "2026-10-29T10:00:02Z DENY proj CONNECT cdn.example.org:443" "2026-10-29T10:00:03Z DENY other CONNECT x.test:443" \
  "2026-10-29T10:00:04Z ALLOW proj CONNECT api.example.com:443" > "$HOME/.devbox/proxy/proxy.log"
out="$("$DEVBOX" net denied)"
has "denied: counted" "$out" "2  evil.test"
has "denied: other host" "$out" "1  cdn.example.org"
eq "denied: other projects not shown" "$(grep -c x.test <<<"$out" || true)" 0

# Telegram keeps the IP allowlist (it only needs api.telegram.org).
mkdir -p "$HOME/.claude/scripts" "$HOME/.claude/channels/telegram"; touch "$HOME/.claude/scripts/tg-daemon.ts"
echo 'TELEGRAM_BOT_TOKEN=1:x' > "$HOME/.claude/channels/telegram/.env"
: > "$STUB_LOG"; "$DEVBOX" tg up >/dev/null 2>&1
has "telegram: IP allowlist" "$(grep -- '--name devbox-tg ' "$STUB_LOG")" "DEVBOX_FIREWALL=1"

# down forgets the token; prune drops clients of containers that are gone.
"$DEVBOX" down >/dev/null 2>&1
[ ! -f "$HOME/.devbox/proxy/clients/proj" ] && ok "down removes the token" || fail "down removes the token"
"$DEVBOX" prune >/dev/null 2>&1
[ ! -f "$HOME/.devbox/proxy/clients/proj-job-20261029-120000" ] && ok "prune: stale client" || fail "prune: stale client"
sed -i 's/^FIREWALL=.*/FIREWALL=yes/' .devbox.conf
has "bad FIREWALL value" "$("$DEVBOX" config 2>&1 || true)" "FIREWALL must be 0, 1 or proxy"
done_
