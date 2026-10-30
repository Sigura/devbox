# Claude Code devbox: one image for all projects and users. The user (uid/gid/home of whoever
# runs `devbox up`) is created by entrypoint.sh at start, so paths and ownership match the host.
# Project dependencies live in the mounted conda env, not here.
# BASE should match the host OS: the host conda env is mounted as-is and needs the same glibc.
ARG BASE=ubuntu:22.04
FROM ${BASE}

ARG CLAUDE_VERSION=latest
ARG NODE_MAJOR=22
# uv for venv-based projects (uv venv / uv pip); pinned like Claude Code, rebuild to upgrade.
ARG UV_VERSION=0.12.24
# Prompt and fuzzy finder that shell configs (DOTFILES) init with `starship init` / `fzf --zsh`;
# the distro's fzf is too old for that.
ARG STARSHIP_VERSION=1.27.0
ARG FZF_VERSION=0.74.5

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 LC_ALL=C.UTF-8

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg git git-lfs openssh-client tmux less vim jq zip unzip \
        procps iproute2 iptables ipset dnsutils util-linux \
        build-essential ffmpeg libgl1 libegl1 libglib2.0-0 python3 \
        zsh zsh-autosuggestions zsh-syntax-highlighting bash-completion \
        zoxide direnv bat ripgrep fd-find \
    && ln -s /usr/bin/batcat /usr/local/bin/bat && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

# Claude Code (node) + Bun (the Telegram channel plugin runs on Bun)
RUN curl -fsSL https://deb.nodesource.com/setup_${NODE_MAJOR}.x | bash - \
    && apt-get install -y --no-install-recommends nodejs && rm -rf /var/lib/apt/lists/* \
    && npm install -g @anthropic-ai/claude-code@${CLAUDE_VERSION} \
    && curl -fsSL https://bun.sh/install | BUN_INSTALL=/usr/local bash

# uv from its GitHub release (hosts already on the allowlist), checked against the release's sha256
RUN url="https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-$(uname -m)-unknown-linux-gnu.tar.gz" \
    && curl -fsSL "$url" -o /tmp/uv.tgz \
    && echo "$(curl -fsSL "$url.sha256" | cut -d' ' -f1)  /tmp/uv.tgz" | sha256sum -c - \
    && tar -xzf /tmp/uv.tgz -C /usr/local/bin --strip-components=1 && rm /tmp/uv.tgz && uv --version

# starship and fzf from their GitHub releases, checked against the published sha256
RUN arch="$(uname -m)"; case "$arch" in x86_64) go=amd64 ;; aarch64) go=arm64 ;; *) echo "no $arch build" >&2; exit 1 ;; esac \
    && url="https://github.com/starship/starship/releases/download/v${STARSHIP_VERSION}/starship-$arch-unknown-linux-musl.tar.gz" \
    && curl -fsSL "$url" -o /tmp/starship.tgz \
    && echo "$(curl -fsSL "$url.sha256")  /tmp/starship.tgz" | sha256sum -c - \
    && tar -xzf /tmp/starship.tgz -C /usr/local/bin starship && rm /tmp/starship.tgz && starship --version \
    && base="https://github.com/junegunn/fzf/releases/download/v${FZF_VERSION}" f="fzf-${FZF_VERSION}-linux_$go.tar.gz" \
    && curl -fsSL "$base/$f" -o "/tmp/$f" \
    && (cd /tmp && curl -fsSL "$base/fzf_${FZF_VERSION}_checksums.txt" | grep " $f\$" | sha256sum -c -) \
    && tar -xzf "/tmp/$f" -C /usr/local/bin fzf && rm "/tmp/$f" && fzf --version

# ubuntu:24.04 ships "ubuntu" with uid 1000, which would shadow the host user
RUN if id -u ubuntu >/dev/null 2>&1; then userdel -r ubuntu || true; fi

COPY entrypoint.sh session.sh firewall.sh telegram/scripts/tg-claude.sh /usr/local/bin/
COPY devbox-rules.md /etc/devbox/CLAUDE.md
COPY allowlist.txt /etc/devbox/allowlist.txt
COPY ide-sync.sh /usr/local/bin/devbox-ide-sync
COPY devbox-approve.py /usr/local/bin/devbox-approve
COPY proxy/devbox-proxy.mjs /usr/local/share/devbox/
COPY telegram/tg-setup.sh /usr/local/bin/
COPY telegram/settings.telegram.json /usr/local/share/devbox/
COPY profile.sh /etc/profile.d/devbox.sh
# VS Code terminals are non-login shells: they read bash.bashrc, not profile.d. zsh (LOGIN_SHELL=zsh)
# reads zprofile in login shells (Claude's Bash tool) and zshrc in interactive ones.
RUN echo '. /etc/profile.d/devbox.sh' >> /etc/bash.bashrc \
    && for f in /etc/zsh/zprofile /etc/zsh/zshrc; do echo '. /etc/profile.d/devbox.sh' >> "$f"; done

# Managed settings (APPROVALS): entrypoint.sh writes them as root, so Claude can't change them.
RUN mkdir -p /etc/claude-code

# Version is pinned by the image; rebuild to upgrade.
ENV DISABLE_AUTOUPDATER=1
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
