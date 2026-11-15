# shellcheck shell=bash
# The egress proxy (FIREWALL=proxy) and devbox net. Sourced by devbox.

# --- egress proxy (FIREWALL=proxy) ------------------------------------------------------------
# One proxy container per machine on the devbox-net network (proxy/devbox-proxy.mjs). A container
# in proxy mode can reach only the proxy (firewall.sh); the proxy checks each request's hostname
# against allowlist.txt + that container's ALLOW_DOMAINS and logs it. Each container proves who
# it is with a token in its proxy URL; the tokens and lists are in ~/.devbox/proxy/clients/<name>,
# which only the proxy container mounts.
PROXY_NAME=devbox-proxy PROXY_NET=devbox-net PROXY_DIR="$HOME/.devbox/proxy"
proxy_running() { [ "$(docker inspect -f '{{.State.Running}}' "$PROXY_NAME" 2>/dev/null)" = true ]; }

proxy_net() {
  docker network inspect "$PROXY_NET" >/dev/null 2>&1 \
    || docker network create --label devbox.net=1 "$PROXY_NET" >/dev/null
}
proxy_up() {
  proxy_net
  mkdir -p "$PROXY_DIR/clients"; chmod 700 "$PROXY_DIR"
  if docker inspect "$PROXY_NAME" >/dev/null 2>&1; then
    proxy_running || docker start "$PROXY_NAME" >/dev/null; return 0
  fi
  need_image
  docker run -d --init --name "$PROXY_NAME" --hostname "$PROXY_NAME" --restart unless-stopped \
    --network "$PROXY_NET" --label devbox.proxy=1 \
    --security-opt no-new-privileges --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add CHOWN --cap-add KILL \
    --memory 256m --pids-limit 256 \
    -e HOME="$HOME" -e DEVBOX_USER="$(id -un)" -e DEVBOX_UID="$(id -u)" -e DEVBOX_GID="$(id -g)" \
    -e DEVBOX_PROXY_DIR="$PROXY_DIR" -v "$PROXY_DIR:$PROXY_DIR" \
    "$IMAGE" node /usr/local/share/devbox/devbox-proxy.mjs >/dev/null
  echo "devbox: started $PROXY_NAME (egress proxy, log: devbox net log)" >&2
}

# A fresh token and the project's extra domains for container $1; appends its network and proxy env to a.
proxy_client() {
  local tok url net
  tok="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  # shellcheck disable=SC2086  # one domain per line
  (umask 077; { echo "$tok"; printf '%s\n' $ALLOW_DOMAINS; } > "$PROXY_DIR/clients/$1")
  net="$(docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' "$PROXY_NET" | awk '{print $1}')"
  url="http://$1:$tok@$PROXY_NAME:3128"
  # Docker's DNS still answers container names (devbox-proxy), but forwards other names to the
  # host's resolver from outside the container's firewall. A dead upstream (TEST-NET-1, never
  # routed) leaves names only to the proxy, so DNS can't carry data out.
  a+=(--network "$PROXY_NET" --dns 192.0.2.1 -e DEVBOX_PROXY_NET="$net"
    -e HTTPS_PROXY="$url" -e HTTP_PROXY="$url" -e https_proxy="$url" -e http_proxy="$url"
    -e NO_PROXY="localhost,127.0.0.1" -e no_proxy="localhost,127.0.0.1")
}

# The project's containers known to the proxy: this one, its setup, its jobs and services.
proxy_clients() {
  local f; for f in "$PROXY_DIR/clients/$NAME" "$PROXY_DIR/clients/$NAME-setup" "$PROXY_DIR/clients/$NAME-job-"* "$PROXY_DIR/clients/$NAME-serve-"*; do
    [ -f "$f" ] && echo "$f"; done; return 0
}

net_allow() {
  [ $# -gt 0 ] || die "net allow HOST..."
  local h f conf="$PROJECT/.devbox.conf" added=0
  for h in "$@"; do
    [[ $h =~ ^\.?[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || die "net allow: '$h' is not a host name"
    [[ " $ALLOW_DOMAINS " == *" $h "* ]] && continue
    echo "ALLOW_DOMAINS+=\" $h\"" >> "$conf"; ALLOW_DOMAINS+=" $h"; added=1
    while read -r f; do echo "$h" >> "$f"; done < <(proxy_clients)
  done
  case "$FIREWALL" in
    proxy) echo "devbox: allowed $*: in effect now, kept in $conf" ;;
    1)     # the IP allowlist is resolved when a container starts: a running one is remade
           if [ $added = 1 ] && running; then
             echo "devbox: added $* to $conf; restarting $NAME so its allowlist has them (Claude continues)"
             "$SELF" ${SESSION:+-s "$SESSION"} restart
           else echo "devbox: added $* to $conf; in effect from the next devbox up"; fi ;;
    0)     echo "devbox: added $* to $conf (FIREWALL=0: nothing is blocked anyway)" ;;
  esac
}
