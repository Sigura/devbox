# Network allowlist
`FIREWALL` in the machine or project settings (`devbox init` asks):
- **`1`** (default): the allowlist's hosts are resolved to IPs when a container starts, and
  iptables allows only those. It's simple, but DNS stays open, CDN hosts change IPs (long sessions
  start failing until `devbox restart`), and an allowed IP also serves other sites on the same CDN.
- **`proxy`**: one `devbox-proxy` container per machine, on the `devbox-net` network. Containers
  can reach nothing but the proxy, not even DNS. Each container gets its own proxy credentials
  (`HTTPS_PROXY`), and the proxy checks each request's hostname against that container's list,
  so allowing `ml2datasets.s3.eu-west-1.amazonaws.com` doesn't open other buckets. HTTPS is
  tunnelled, not decrypted. Every request is logged (`devbox net log`), and `devbox net allow`
  takes effect without a restart. Tools that ignore `HTTPS_PROXY` can't get out at all. The
  Telegram daemon keeps the IP allowlist.
- **`0`**: no limits.

Model servers are let through beside the allowlist, by address and port: the endpoint of `LLM_URL`
and the servers of `LLM_PROVIDER` ([llm.md](llm.md), [opencode.md](opencode.md)).

Every container may reach the hosts in [allowlist.txt](../allowlist.txt): Claude, Telegram, GitHub,
GitLab, Bitbucket, PyPI, PyTorch, NVIDIA wheels, conda, npm/Yarn, Cargo, Go modules, Ubuntu apt,
VS Code/Open VSX and Hugging Face. Anything else goes in the project's `ALLOW_DOMAINS`
(`devbox net allow HOST…`).
