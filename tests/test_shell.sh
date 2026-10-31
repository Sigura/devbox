#!/usr/bin/env bash
# LOGIN_SHELL and DOTFILES: your shell and config in Claude's container, read-only, credentials and
# history refused; `devbox sh` opens that shell. Against a stub docker.
. "$(dirname "$0")/lib.sh"
echo "test_shell"

mkdir -p "$T/bin" "$T/proj"; (cd "$T/proj" && git init -q && touch README.md)   # not empty: no role template
export STUB_LOG="$T/docker.log" STUB_RUNNING=""
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "ps "*) exit 0 ;;
  "inspect -f")
    case "$3" in *State.Running*) [ -n "$STUB_RUNNING" ] && echo true ;; *devbox.project*) echo "$STUB_RUNNING" ;; *) echo 1 ;; esac; exit 0 ;;
  "inspect "*) [ -n "$STUB_RUNNING" ] || exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1

# A stow-style setup: ~/.zshrc links into ~/dotfiles; ~/.oh-my-zsh is a folder.
mkdir -p "$HOME/dotfiles/zsh" "$HOME/.oh-my-zsh/custom" "$T/elsewhere"
printf '%s\n' 'source ~/.oh-my-zsh/oh-my-zsh.sh' 'source ~/powerlevel10k/powerlevel10k.zsh-theme' \
  '[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh' '. "$HOME/nope/env"' 'source $HOME/.secrets.sh' > "$HOME/dotfiles/zsh/.zshrc"
mkdir -p "$HOME/powerlevel10k"; touch "$HOME/powerlevel10k/powerlevel10k.zsh-theme" "$HOME/.p10k.zsh"
echo 'export OPENAI_API_KEY=x' > "$HOME/.secrets.sh"; ln -s "$HOME/dotfiles/zsh/.zshrc" "$HOME/.zshrc"
touch "$HOME/.inputrc" "$T/elsewhere/prompt.toml"
mkdir -p "$HOME/.config/git"; touch "$HOME/.gitconfig" "$HOME/.config/git/config"
cat > .devbox.conf <<EOF
GPUS=none
FIREWALL=0
LOGIN_SHELL=zsh
DOTFILES=( .zshrc .oh-my-zsh/ .inputrc .tmux.conf dotfiles $T/elsewhere/prompt.toml )
EOF

out="$("$DEVBOX" up 2>&1)" || fail "up: $out"
run="$(grep -- '^docker run -d --name proj ' "$STUB_LOG" || true)"
has "shell passed to the container" "$run" "-e DEVBOX_SHELL=zsh "
has "rc file read-only at its path" "$run" "-v $HOME/.zshrc:$HOME/.zshrc:ro"
has "folder, trailing slash dropped" "$run" "-v $HOME/.oh-my-zsh:$HOME/.oh-my-zsh:ro"
has "dotfiles repo" "$run" "-v $HOME/dotfiles:$HOME/dotfiles:ro"
has "absolute path" "$run" "-v $T/elsewhere/prompt.toml:$T/elsewhere/prompt.toml:ro"
has "git identity: ~/.gitconfig" "$run" "-v $HOME/.gitconfig:$HOME/.gitconfig:ro"
has "git identity: XDG config" "$run" "-v $HOME/.config/git/config:$HOME/.config/git/config:ro"
eq "missing one skipped" "$(grep -c tmux.conf <<<"$run" || true)" 0
eq "no dotfiles writable" "$(grep -oE -- "-v $HOME/[^ ]*" <<<"$run" | grep -E 'zshrc|inputrc|oh-my-zsh|dotfiles' | grep -vc ':ro$' || true)" 0
# What the rc file sources from ~ comes too, read-only; not what DOTFILES has, is missing, or sets a secret.
has "sourced: theme folder mounted" "$run" "-v $HOME/powerlevel10k:$HOME/powerlevel10k:ro"
has "sourced: file mounted" "$run" "-v $HOME/.p10k.zsh:$HOME/.p10k.zsh:ro"
has "sourced: said" "$out" "devbox: ~/powerlevel10k read-only too: .zshrc sources it"
eq "sourced: listed one mounted once" "$(grep -o -- "-v $HOME/.oh-my-zsh:" <<<"$run" | wc -l)" 1
eq "sourced: missing one skipped" "$(grep -c "$HOME/nope" <<<"$run" || true)" 0
eq "sourced: secret file not mounted" "$(grep -c "secrets.sh" <<<"$run" || true)" 0
has "sourced: secret file said" "$out" "sources ~/.secrets.sh, which seems to set a secret: not mounted"
has "config shows them" "$("$DEVBOX" config)" "declare -- LOGIN_SHELL=\"zsh\""

# Credentials and history never go in, also through a symlink.
for bad in .ssh .ssh/config .aws .bash_history .zsh_history .config .config/gh "$HOME/.netrc" .config/devbox .claude ""; do
  printf 'GPUS=none\nFIREWALL=0\nDOTFILES=( %q )\n' "$bad" > .devbox.conf
  : > "$STUB_LOG"; out="$("$DEVBOX" up 2>&1 || true)"
  has "refused: ${bad:-\$HOME}" "$out" "stays out of the container"
  eq "nothing started: ${bad:-\$HOME}" "$(grep -c '^docker run' "$STUB_LOG" || true)" 0
done
mkdir -p "$HOME/.ssh"; touch "$HOME/.ssh/id_ed25519"; ln -s "$HOME/.ssh/id_ed25519" "$HOME/.vimrc"
printf 'GPUS=none\nFIREWALL=0\nDOTFILES=( .vimrc )\n' > .devbox.conf
has "refused: symlink to a key" "$("$DEVBOX" up 2>&1 || true)" "stays out of the container"

printf 'LOGIN_SHELL=nu\n' > .devbox.conf
has "unknown shell refused" "$("$DEVBOX" config 2>&1 || true)" "LOGIN_SHELL must be bash, zsh or fish"
printf 'GPUS=none\nFIREWALL=0\nLOGIN_SHELL=fish\n' > .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 || fail "up with fish"
has "fish passed to the container" "$(grep -- '^docker run -d --name proj ' "$STUB_LOG" || true)" "-e DEVBOX_SHELL=fish "

# Defaults: bash, nothing of yours mounted.
printf 'GPUS=none\nFIREWALL=0\n' > .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 || fail "up with defaults"
run="$(grep -- '^docker run -d --name proj ' "$STUB_LOG" || true)"
has "default shell bash" "$run" "-e DEVBOX_SHELL=bash "
eq "default: no dotfiles" "$(grep -cE -- "-v $HOME/\.(zshrc|inputrc|oh-my-zsh)" <<<"$run" || true)" 0

# devbox run: bash runs the job whatever the login shell (tmux execs the args, no pane shell).
export STUB_RUNNING="$T/proj"; : > "$STUB_LOG"
"$DEVBOX" run -- python train.py --msg "a b" >/dev/null 2>&1 || fail "run"
has "run: bash, not the pane shell" "$(cat "$STUB_LOG")" "tmux new-window -d -n job-"
has "run: command for bash -c" "$(cat "$STUB_LOG")" " -c $T/proj bash -c bash -lc "

# devbox sh: the container's login shell, extra args passed on.
export STUB_RUNNING="$T/proj"; : > "$STUB_LOG"
"$DEVBOX" sh -c true >/dev/null 2>&1 || true
has "sh runs the login shell" "$(cat "$STUB_LOG")" "docker exec -u $(id -u):$(id -g) -it -w $T/proj proj sh -c s=\"\${DEVBOX_SHELL:-bash}\"; command -v \"\$s\" >/dev/null || s=bash; exec \"\$s\" -l \"\$@\" sh -c true"
# devbox code: the attached-container URI; over SSH only from VS Code's own terminal (its CLI socket).
printf '#!/bin/sh\necho "code $*" >> "$STUB_LOG"\n' > "$T/bin/code"; chmod +x "$T/bin/code"
: > "$STUB_LOG"; out="$(SSH_CONNECTION="" "$DEVBOX" code 2>&1 || true)"
has "code: says what it opens" "$out" "devbox: opening proj:$T/proj in a new VS Code window"
has "code: attached-container URI" "$(cat "$STUB_LOG")" "code --folder-uri vscode-remote://attached-container+"
: > "$STUB_LOG"; out="$(SSH_CONNECTION="1 2 3 22" VSCODE_IPC_HOOK_CLI="" "$DEVBOX" code 2>&1 || true)"
has "code over plain ssh: explained" "$out" "needs the integrated terminal of a VS Code Remote-SSH window"
eq "code over plain ssh: not run" "$(grep -c '^code ' "$STUB_LOG" || true)" 0
# In a Remote-SSH window the new window is the laptop's: the container goes through the same SSH
# host (attached-container+HEX@ssh-remote+NAME), not the laptop's own Docker. NAME is the laptop's
# ~/.ssh/config Host for this machine: SSH_NAME, default this host's short name.
sock="$T/vscode-ipc.sock"; python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$sock"
hex="$(printf '{"containerName":"/proj"}' | od -An -tx1 | tr -d ' \n')"
: > "$STUB_LOG"; out="$(SSH_CONNECTION="1 2 3 22" VSCODE_IPC_HOOK_CLI="$sock" "$DEVBOX" code 2>&1 || true)"
eq "code over Remote-SSH: through the SSH host" "$(grep "^code " "$STUB_LOG")" \
  "code --folder-uri vscode-remote://attached-container+$hex@ssh-remote+$(hostname -s)$T/proj"
has "code over Remote-SSH: names SSH_NAME" "$out" "Remote-SSH host $(hostname -s) (SSH_NAME)"
echo SSH_NAME=anton >> .devbox.conf
: > "$STUB_LOG"; SSH_CONNECTION="1 2 3 22" VSCODE_IPC_HOOK_CLI="$sock" "$DEVBOX" code >/dev/null 2>&1 || true
has "code: SSH_NAME used" "$(cat "$STUB_LOG")" "@ssh-remote+anton$T/proj"
: > "$STUB_LOG"; out="$(SSH_CONNECTION="" "$DEVBOX" code 2>&1 || true)"
eq "code here: no SSH host" "$(grep -c 'ssh-remote' "$STUB_LOG" || true)" 0
sed -i 's/^SSH_NAME=anton$/SSH_NAME=Anton/' .devbox.conf
: > "$STUB_LOG"; out="$(SSH_CONNECTION="1 2 3 22" VSCODE_IPC_HOOK_CLI="$sock" "$DEVBOX" code 2>&1 || true)"
has "code: SSH_NAME with capitals refused" "$out" "SSH_NAME=Anton"
eq "code: SSH_NAME with capitals: not run" "$(grep -c '^code ' "$STUB_LOG" || true)" 0
sed -i '/^SSH_NAME=/d' .devbox.conf
done_
