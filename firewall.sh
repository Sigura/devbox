#!/usr/bin/env bash
# Default-deny egress, run as root at container start (entrypoint.sh), before dropping to the user.
#   DEVBOX_FIREWALL=1      allowlist (/etc/devbox/allowlist.txt + DEVBOX_ALLOW_DOMAINS) resolved to
#                          IPs now. DNS stays open; CDN hosts rotate IPs, so `devbox restart` re-resolves.
#   DEVBOX_FIREWALL=proxy  only the devbox proxy (port 3128 on DEVBOX_PROXY_NET) is reachable, no DNS
#                          out; the proxy checks every request's hostname and logs it (proxy/).
set -euo pipefail

reject_rest() {
  iptables -A OUTPUT -j REJECT --reject-with icmp-admin-prohibited
  ip6tables -P OUTPUT DROP 2>/dev/null || true
  ip6tables -A OUTPUT -o lo -j ACCEPT 2>/dev/null || true
}
iptables -F OUTPUT
iptables -A OUTPUT -o lo -j ACCEPT    # also Docker's DNS at 127.0.0.11 (container names)
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
# LLM_URL, LLM_PROVIDER: the model endpoints, each by address and port (devbox resolved them on the host)
for e in ${DEVBOX_LLM_ALLOW:-}; do
  iptables -A OUTPUT -d "${e%:*}" -p tcp --dport "${e##*:}" -j ACCEPT
done

if [ "${DEVBOX_FIREWALL:-}" = proxy ]; then
  : "${DEVBOX_PROXY_NET:?}"
  iptables -A OUTPUT -d "$DEVBOX_PROXY_NET" -p tcp --dport 3128 -j ACCEPT
  reject_rest
  echo "devbox firewall: egress only through the proxy on $DEVBOX_PROXY_NET:3128"
  exit 0
fi

# shellcheck disable=SC2206,SC2207
domains=($(sed 's/#.*//' /etc/devbox/allowlist.txt) ${DEVBOX_ALLOW_DOMAINS:-})
ipset create devbox-allow hash:net -exist
ipset flush devbox-allow
# Offline the resolver can't answer: one quick try instead of a timeout per domain.
if dig +short +time=2 +tries=1 A api.github.com | grep -qE '^[0-9.]+$'; then
  for d in "${domains[@]}"; do
    for ip in $(dig +short +time=2 +tries=1 A "${d#.}" | grep -E '^[0-9.]+$' || true); do ipset add devbox-allow "$ip" -exist; done
  done
  # GitHub publishes its ranges (git over https/ssh)
  curl -fsS --max-time 10 https://api.github.com/meta \
    | jq -r '(.git + .web + .api)[]' 2>/dev/null | grep -v : \
    | while read -r net; do ipset add devbox-allow "$net" -exist; done || true
else
  echo "devbox firewall: no DNS answer (offline?): the allowlist stays empty until the container starts again with the network"
fi

iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
iptables -A OUTPUT -p tcp --dport 53 -j ACCEPT
iptables -A OUTPUT -m set --match-set devbox-allow dst -j ACCEPT
reject_rest
echo "devbox firewall: $(ipset list devbox-allow | grep -c '^[0-9]') allowed networks"
