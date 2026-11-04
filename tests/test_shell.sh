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
h="$HOME/.devbox/history/proj"
has "history: the project's own, same path" "$run" "-e DEVBOX_HISTORY=$h -v $h:$h "
eq "history: only you can read it" "$(stat -c %a "$h")" 700

# session.sh's links: bash and zsh history files, fish and atuin folders; zsh writes in place.
c="$T/ctr"; mkdir -p "$c/hist"
sed -n '/^if \[ -n "${DEVBOX_HISTORY:-}" \]/,/^fi$/p' "$ROOT/session.sh" > "$T/hist.sh"
HOME="$c" DEVBOX_HISTORY="$c/hist" bash -u "$T/hist.sh"
eq "history: links" "$(cd "$c" && readlink .bash_history .zsh_history .local/share/fish .local/share/atuin | paste -sd' ' -)" \
  "$c/hist/bash_history $c/hist/zsh_history $c/hist/fish $c/hist/atuin"
if command -v zsh >/dev/null; then
  HOME="$c" DEVBOX_HISTORY="$c/hist" zsh -f -i -c ". $ROOT/profile.sh; HISTFILE=\$HOME/.zsh_history SAVEHIST=10; print -s one; fc -W" </dev/null >/dev/null 2>&1
  eq "history: zsh keeps the link" "$(readlink "$c/.zsh_history"; cat "$c/hist/zsh_history")" "$c/hist/zsh_history
one"
else
  echo "  skip history: zsh keeps the link (no zsh; CI runs it)"
fi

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
done_
