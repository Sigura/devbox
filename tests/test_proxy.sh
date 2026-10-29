#!/usr/bin/env bash
# The egress proxy (proxy/devbox-proxy.mjs) under node with curl as the client: per-container
# token and allowlist, CONNECT tunnels and plain HTTP, denials, live allowlist changes, the log.
. "$(dirname "$0")/lib.sh"
echo "test_proxy"
command -v node >/dev/null && command -v curl >/dev/null || { echo "  skip (needs node and curl)"; exit 0; }

d="$T/proxy"; mkdir -p "$d/clients"
up_port="$(node -e 's=require("net").createServer().listen(0,()=>{console.log(s.address().port);s.close()})')"
px_port="$(node -e 's=require("net").createServer().listen(0,()=>{console.log(s.address().port);s.close()})')"
node -e 'require("http").createServer((q,r)=>r.end("upstream "+q.url)).listen(+process.argv[1],"127.0.0.1")' "$up_port" &
up_pid=$!
printf 'github.com\n' > "$T/allowlist.txt"
DEVBOX_PROXY_DIR="$d" DEVBOX_PROXY_PORT="$px_port" DEVBOX_PROXY_PORTS="443 80 $up_port" \
  DEVBOX_PROXY_ALLOW_LOOPBACK=1 DEVBOX_ALLOWLIST="$T/allowlist.txt" node "$ROOT/proxy/devbox-proxy.mjs" >/dev/null &
px_pid=$!
trap 'kill $up_pid $px_pid 2>/dev/null; rm -rf "$T"' EXIT
for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$px_port" 2>/dev/null && break; sleep 0.1; done

printf 'tok1\nlocalhost\n' > "$d/clients/box-a"
printf 'tok2\n' > "$d/clients/box-b"
px() { local who="$1"; shift; curl -sS -m 5 --noproxy '' -x "http://$who@127.0.0.1:$px_port" "$@" 2>&1; }

eq "plain HTTP allowed" "$(px box-a:tok1 "http://localhost:$up_port/x?y=1")" "upstream /x?y=1"
eq "CONNECT tunnel allowed" "$(px box-a:tok1 -p "http://localhost:$up_port/t")" "upstream /t"
has "other container's list doesn't apply" "$(px box-b:tok2 -i "http://localhost:$up_port/")" "403 Forbidden"
has "denial says how to allow" "$(px box-b:tok2 "http://localhost:$up_port/")" "devbox net allow localhost"
has "wrong token" "$(px box-a:nope -i "http://localhost:$up_port/")" "407"
has "no credentials" "$(curl -sS -m 5 -i --noproxy '' -x "http://127.0.0.1:$px_port" "http://localhost:$up_port/" 2>&1)" "407"
has "path in the name refused" "$(curl -sS -m 5 -i --noproxy "" -x "http://127.0.0.1:$px_port" -U "../clients/box-a:tok1" "http://localhost:$up_port/" 2>&1)" "407"
has "port not allowed" "$(px box-a:tok1 -i -p "http://github.com:22/")" "403"
has "lookalike host denied" "$(px box-a:tok1 -i "http://localhost.evil.test:$up_port/")" "403"
echo 'localhost' >> "$d/clients/box-b"
eq "allow applies without restart" "$(px box-b:tok2 "http://localhost:$up_port/now")" "upstream /now"
log="$(cat "$d/proxy.log")"
has "log: allowed" "$log" "ALLOW box-a GET localhost:$up_port"
has "log: tunnel" "$log" "ALLOW box-a CONNECT localhost:$up_port"
has "log: denied" "$log" "DENY box-b GET localhost:$up_port"
has "log: bad auth" "$log" "AUTH -"
done_
