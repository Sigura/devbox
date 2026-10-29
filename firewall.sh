#!/usr/bin/env bash
# Default-deny egress with a domain allowlist (resolved to IPs at container start).
# DNS stays open, so this stops accidental/injected exfiltration over HTTP, not a determined attacker.
# CDN-backed hosts rotate IPs: `devbox restart` re-resolves. For hostname-exact filtering use an
# egress proxy (see README, phase 2).
set -euo pipefail

domains=(
  api.anthropic.com statsig.anthropic.com sentry.io claude.ai console.anthropic.com
  api.telegram.org
  github.com api.github.com codeload.github.com objects.githubusercontent.com raw.githubusercontent.com
  release-assets.githubusercontent.com
  pypi.org files.pythonhosted.org download.pytorch.org
  repo.anaconda.com conda.anaconda.org
  registry.npmjs.org
  # VS Code server + extensions (Dev Containers attach)
  update.code.visualstudio.com vscode.download.prss.microsoft.com az764295.vo.msecnd.net
  marketplace.visualstudio.com vscode.gallerycdn.vsassets.io gallerycdn.vsassets.io
  vscode.blob.core.windows.net
)
# shellcheck disable=SC2206
domains+=(${DEVBOX_ALLOW_DOMAINS:-})

ipset create devbox-allow hash:net -exist
ipset flush devbox-allow
for d in "${domains[@]}"; do
  for ip in $(dig +short A "$d" | grep -E '^[0-9.]+$' || true); do ipset add devbox-allow "$ip" -exist; done
done
# GitHub publishes its ranges (git over https/ssh)
curl -fsS --max-time 10 https://api.github.com/meta \
  | jq -r '(.git + .web + .api)[]' 2>/dev/null | grep -v : \
  | while read -r net; do ipset add devbox-allow "$net" -exist; done || true

iptables -F OUTPUT
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
iptables -A OUTPUT -p tcp --dport 53 -j ACCEPT
iptables -A OUTPUT -m set --match-set devbox-allow dst -j ACCEPT
iptables -A OUTPUT -j REJECT --reject-with icmp-admin-prohibited
ip6tables -P OUTPUT DROP 2>/dev/null || true
ip6tables -A OUTPUT -o lo -j ACCEPT 2>/dev/null || true

echo "devbox firewall: $(ipset list devbox-allow | grep -c '^[0-9]') allowed networks"
