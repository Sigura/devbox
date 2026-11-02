#!/usr/bin/env bash
# Setup flags after the first run: `devbox up|restart --gpus …` saves the answer where its menu
# question writes it (or in .devbox.conf when the project sets it), restart applies it; words only.
# shellcheck disable=SC1090  # sources the written config files
. "$(dirname "$0")/lib.sh"
echo "test_setup_flags"

mkdir -p "$T/bin" "$T/ws/proj" "$T/ws/sib" "$T/data/diseases/case1"
(cd "$T/ws/proj" && git init -q); (cd "$T/ws/sib" && git init -q)
export STUB_LOG="$T/docker.log" STUB_EXISTS="" STUB_MOUNTS=""
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "inspect -f") [ -n "$STUB_EXISTS" ] || exit 1
    case "$3" in *devbox.project*) pwd ;; *.Mounts*) printf '%s\n' $STUB_MOUNTS ;; *) echo true ;; esac ;;
  "inspect "*) [ -n "$STUB_EXISTS" ] || exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
unset CONDA_DEFAULT_ENV
cd "$T/ws/proj" || exit 1
g="$HOME/.config/devbox/default.conf"
run() { : > "$STUB_LOG"; "$DEVBOX" "$@" </dev/null 2>&1; }

# No machine settings and no terminal: the flags are the settings.
echo ROLE=none > .devbox.conf   # an empty folder: no agent template (no network in tests)
out="$(run up --gpus none --network open --data "$T/data/diseases/")" || fail "up with flags: $out"
has "machine answer → machine file" "$(cat "$g" 2>&1)" "GPUS='none'"
has "network word" "$(cat "$g" 2>&1)" "FIREWALL=0"
has "data → project file" "$(cat .devbox.conf 2>&1)" "RO_MOUNTS=( $T/data/diseases )"
has "data mounted read-only" "$(grep -- '--name proj ' "$STUB_LOG")" "-v $T/data/diseases:$T/data/diseases:ro"
eq "no GPU" "$(grep -c -- '--gpus' "$STUB_LOG" || true)" 0
has "config kept out of git" "$(cat .git/info/exclude)" "/.devbox.conf"

# Same flags again: nothing to save.
out="$(run up --gpus none --data "$T/data/diseases")"
eq "unchanged: nothing saved" "$(grep -c saved <<<"$out" || true)" 0

# A running container keeps its settings until restart; restart applies them.
out="$(STUB_EXISTS=1 run up --claude-home container)"
has "saved Claude home" "$(cat "$g")" "CLAUDE_HOME=container"
has "up: restarts to apply it" "$out" "exists already, so restarting it to apply the new settings"
has "up: the container is remade" "$(cat "$STUB_LOG")" "docker rm -f proj"
out="$(run restart --gpus device=1)" || fail "restart --gpus: $out"
has "restart: saved" "$out" "saved GPUS='device=1'"
has "restart: recreated with the GPU" "$(grep -- '--name proj ' "$STUB_LOG")" "--gpus device=1"
has "restart: continues" "$(grep -- '--name proj ' "$STUB_LOG")" "DEVBOX_RESUME=--continue"

# The laptop's name for this machine (devbox code in a Remote-SSH window): a machine setting.
out="$(run up --ssh-name anton)" || fail "up --ssh-name: $out"
has "ssh name → machine file" "$(cat "$g")" "SSH_NAME=anton"
out="$(run up --ssh-name 'An ton' 2>&1 || true)"
has "ssh name: not a host name refused" "$out" "--ssh-name"
eq "ssh name: kept" "$(grep -c '^SSH_NAME=anton$' "$g")" 1

# A project that sets a machine key keeps it there.
echo "GPUS=all" >> .devbox.conf
run restart --gpus none >/dev/null
has "project override changed in place" "$(cat .devbox.conf)" "GPUS='none'"
has "machine file untouched" "$(cat "$g")" "GPUS='device=1'"

# Lists grow; other project answers.
run up --siblings sib --port 6006 --allow-domains "a.example.com" --ask never --approvals refuse --conda-env new \
  --env-setup 'uv venv "$DEVBOX_ENV"' >/dev/null || true   # saved first; the stub builds no env
( f0=$FAILS; . "$g"; . .devbox.conf
  eq "siblings added" "${RO_MOUNTS[*]}" "$T/data/diseases $T/ws/sib"
  eq "port" "${PORTS[*]}" "127.0.0.1:6006:6006"
  eq "domains" "$ALLOW_DOMAINS" a.example.com
  eq "ask never" "$CLAUDE_ARGS" --dangerously-skip-permissions
  eq "approvals word" "$APPROVALS" deny
  eq "new env path" "$CONDA_ENV" "$HOME/.devbox/envs/proj/env"
  eq "env setup" "$ENV_SETUP" 'uv venv "$DEVBOX_ENV"'
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))

# Words, not numbers; checked before anything runs.
has "bad word: the choices" "$(run up --network 1)" "--network takes ip|proxy|open"
has "bad gpus" "$(run up --gpus lots)" "--gpus takes all, none, a count or device=0,1"
has "missing data folder" "$(run up --data "$T/nope")" "--data: no folder"
has "port number" "$(run up --port tb)" "--port takes a number"
printf '#!/bin/sh\necho ms-python.python\n' > "$T/bin/code"; chmod +x "$T/bin/code"   # your editor
run up --ide all >/dev/null || true
has "--ide all: from your editor" "$(cat .devbox.conf)" "IDE_EXTENSIONS=ms-python.python"
has "samples takes no setup flags" "$(run samples "$T/data/diseases" --gpus all)" "setup options go with up, restart or init"
has "--login token: logs in" "$(run up --login token || true)" "claude setup-token opens a login link"
has "up --help lists them" "$("$DEVBOX" up --help)" "--claude-home shared|container|host"
has "init --help too" "$("$DEVBOX" init --help)" "SETUP OPTS"

# init: a changed answer restarts an existing container with it; the same answers leave it alone.
out="$(STUB_EXISTS=1 run init -y --port 7007 || true)"
has "init: changed settings applied" "$out" "settings changed, so restarting proj to apply them"
has "init: container remade" "$(cat "$STUB_LOG")" "docker rm -f proj"
out="$(STUB_EXISTS=1 run init -y --port 7007 || true)"
eq "init: nothing changed, no restart" "$(grep -c 'docker rm' "$STUB_LOG" || true)" 0
has "init: the project's role kept" "$(cat .devbox.conf)" "ROLE=none"
out="$(run init -y --port 7008 || true)"
eq "init: no container, nothing to restart" "$(grep -c 'restarting' <<<"$out" || true)" 0

# up --samples from a dataset the container has no mount for: remade with it; mounted already: as is.
mkdir -p "$T/ds2/a" "$T/ds2/b"
out="$(STUB_EXISTS=1 run up --samples "$T/ds2" || true)"
has "samples, no mount: restarts" "$out" "has no mount for the samples in $T/ds2: restarting it"
has "samples, no mount: remade" "$(cat "$STUB_LOG")" "docker rm -f proj"
out="$(STUB_EXISTS=1 STUB_MOUNTS="$T/ds2" run up --samples "$T/ds2" || true)"
eq "samples, mounted: no restart" "$(grep -c 'docker rm' "$STUB_LOG" || true)" 0

# net allow with the IP allowlist: a running container is remade so its list has the host; a host
# already allowed changes nothing.
echo FIREWALL=1 >> .devbox.conf
out="$(STUB_EXISTS=1 run net allow x.example.org)"
has "net allow, running: restarts" "$out" "restarting proj so its allowlist has them"
has "net allow, running: remade" "$(cat "$STUB_LOG")" "docker rm -f proj"
STUB_EXISTS=1 run net allow x.example.org >/dev/null
eq "net allow, known host: no restart" "$(grep -c 'docker rm' "$STUB_LOG" || true)" 0
# ide import while running: remade with the extensions.
echo "ms-toolsai.jupyter" > "$T/exts.txt"
out="$(STUB_EXISTS=1 run ide import "$T/exts.txt")"
has "ide import, running: restarts" "$out" "restarting proj so it gets them"
has "ide import, running: remade" "$(cat "$STUB_LOG")" "docker rm -f proj"
done_
