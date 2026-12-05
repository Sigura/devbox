# Claude Code devbox: one image for all projects and users. The user (uid/gid/home of whoever
# runs `devbox up`) is created by entrypoint.sh at start, so paths and ownership match the host.
# Project dependencies live in the project's env, not here: ROLE=ml projects get conda installed
# by devbox-conda into a docker volume of their own on the first start. BASE matches the host OS.
ARG BASE=ubuntu:22.04
FROM ${BASE}

ARG CLAUDE_VERSION=latest
# AGENT=opencode (docs/opencode.md): pinned, its server API changes between releases
ARG OPENCODE_VERSION=1.19.5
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
        zsh zsh-autosuggestions zsh-syntax-highlighting bash-completion fish \
        zoxide direnv bat ripgrep fd-find \
    && ln -s /usr/bin/batcat /usr/local/bin/bat && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

# Claude Code (node) + Bun (the Telegram channel plugin runs on Bun)
RUN curl -fsSL https://deb.nodesource.com/setup_${NODE_MAJOR}.x | bash - \
    && apt-get install -y --no-install-recommends nodejs && rm -rf /var/lib/apt/lists/* \
    && npm install -g @anthropic-ai/claude-code@${CLAUDE_VERSION} opencode-ai@${OPENCODE_VERSION} \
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

# neovim, eza and atuin, which rc files and editor configs (DOTFILES) often call; the distro's are
# too old or missing. From their GitHub releases, checked against GitHub's sha256 digest of each
# asset. latest when built; pin with e.g. --build-arg NVIM_VERSION=v0.11.4.
ARG NVIM_VERSION=latest
ARG EZA_VERSION=latest
ARG ATUIN_VERSION=latest
# "URL SHA256" of each asset, when devbox build looked them up on the host (with $GITHUB_TOKEN, which
# so never enters the build); empty: looked up here, anonymously. No build secret, so no BuildKit needed.
ARG NVIM_ASSET=""
ARG EZA_ASSET=""
ARG ATUIN_ASSET=""
COPY gh-release.sh /usr/local/share/devbox/
RUN arch="$(uname -m)" gr=/usr/local/share/devbox/gh-release.sh; nvarch="$arch"; [ "$arch" != aarch64 ] || nvarch=arm64; \
    $gr neovim/neovim "$NVIM_VERSION" "^nvim-linux-$nvarch\\.tar\\.gz\$" /tmp/nvim.tgz $NVIM_ASSET \
    && mkdir -p /opt/nvim && tar -xzf /tmp/nvim.tgz -C /opt/nvim --strip-components=1 \
    && ln -s /opt/nvim/bin/nvim /usr/local/bin/nvim && nvim --version \
    && $gr eza-community/eza "$EZA_VERSION" "^eza_$arch-unknown-linux-gnu\\.tar\\.gz\$" /tmp/eza.tgz $EZA_ASSET \
    && $gr atuinsh/atuin "$ATUIN_VERSION" "^atuin-$arch-unknown-linux-gnu\\.tar\\.gz\$" /tmp/atuin.tgz $ATUIN_ASSET \
    && for t in eza atuin; do mkdir "/tmp/$t" && tar -xzf "/tmp/$t.tgz" -C "/tmp/$t" \
         && install -m 755 "$(find "/tmp/$t" -type f -name "$t" | head -1)" "/usr/local/bin/$t" && "$t" --version || exit 1; done \
    && rm -rf /tmp/nvim.tgz /tmp/eza /tmp/eza.tgz /tmp/atuin /tmp/atuin.tgz

# ubuntu:24.04 ships "ubuntu" with uid 1000, which would shadow the host user
RUN if id -u ubuntu >/dev/null 2>&1; then userdel -r ubuntu || true; fi

COPY entrypoint.sh session.sh firewall.sh telegram/scripts/tg-claude.sh /usr/local/bin/
COPY devbox-rules.md /etc/devbox/CLAUDE.md
COPY roles/ /etc/devbox/roles/
# The host CLI's help text and docs, so Claude can name the devbox command the user should run.
COPY docs/ /usr/local/share/devbox/docs/
COPY devbox /tmp/devbox
RUN awk 'NR > 1 && !/^#/ {exit} NR > 1 {sub(/^# ?/, ""); print}' /tmp/devbox > /usr/local/share/devbox/help.txt && rm /tmp/devbox
COPY allowlist.txt /etc/devbox/allowlist.txt
COPY ide-sync.sh /usr/local/bin/devbox-ide-sync
COPY ide-agent.sh /usr/local/bin/devbox-ide-agent
COPY conda.sh /usr/local/bin/devbox-conda
COPY opencode-config.sh /usr/local/bin/devbox-opencode-config
COPY opencode-gate.js /usr/local/share/devbox/opencode-gate.js
COPY devbox-approve.py /usr/local/bin/devbox-approve
COPY gh-mcp.py /usr/local/bin/devbox-gh-mcp
COPY proxy/devbox-proxy.mjs /usr/local/share/devbox/
COPY telegram/tg-setup.sh /usr/local/bin/
COPY telegram/settings.telegram.json /usr/local/share/devbox/
COPY profile.sh /etc/profile.d/devbox.sh
COPY profile.fish /etc/fish/conf.d/devbox.fish
# VS Code terminals are non-login shells: they read bash.bashrc, not profile.d. zsh (LOGIN_SHELL=zsh)
# reads zprofile in login shells (Claude's Bash tool) and zshrc in interactive ones; fish (LOGIN_SHELL=fish)
# reads profile.fish from conf.d.
RUN echo '. /etc/profile.d/devbox.sh' >> /etc/bash.bashrc \
    && for f in /etc/zsh/zprofile /etc/zsh/zshrc; do echo '. /etc/profile.d/devbox.sh' >> "$f"; done

# Managed settings (APPROVALS): entrypoint.sh writes them as root, so Claude can't change them.
RUN mkdir -p /etc/claude-code

# Version is pinned by the image; rebuild to upgrade. OpenCode's update check reads only the global
# config (~/.config/opencode), not OPENCODE_CONFIG_CONTENT, so autoupdate: false there doesn't stop it.
ENV DISABLE_AUTOUPDATER=1 OPENCODE_DISABLE_AUTOUPDATE=1
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
