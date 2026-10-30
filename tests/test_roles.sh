#!/usr/bin/env bash
# Roles: `devbox up` in an empty folder copies the role's agent template into .claude/ (default ml);
# another role, none, or a folder with files gets nothing. Stub docker, local template repos.
. "$(dirname "$0")/lib.sh"
echo "test_roles"

mkdir -p "$T/bin"
export STUB_LOG="$T/docker.log" STUB_EXISTS=""
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "inspect -f") [ -n "$STUB_EXISTS" ] || exit 1
    case "$3" in *devbox.project*) pwd ;; *) echo true ;; esac ;;
  "inspect "*) [ -n "$STUB_EXISTS" ] || exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
unset CONDA_DEFAULT_ENV
mkdir -p "$HOME/.config/devbox"
printf 'GPUS=none\nFIREWALL=0\nTG_DAEMON=off\n' > "$HOME/.config/devbox/default.conf"

# Template repos laid out like ml2danlapko-agent-template: claude/ + templates/settings.json + VERSION.
tpl() {  # tpl DIR MARKER
  mkdir -p "$1/claude/hooks" "$1/claude/skills/s" "$1/templates"
  echo "# $2" > "$1/claude/hooks/guard.py"; echo "$2" > "$1/claude/skills/s/SKILL.md"
  echo "{\"role\": \"$2\"}" > "$1/templates/settings.json"; echo 3 > "$1/VERSION"
  git -C "$1" init -q; git -C "$1" add -A; git -C "$1" -c user.name=t -c user.email=t@t commit -qm t
}
tpl "$T/ml-tpl" ml; tpl "$T/be-tpl" backend

proj() {  # proj NAME → a fresh git repo with only .devbox.conf, cd'd into
  mkdir -p "$T/$1"; cd "$T/$1" || exit 1; git init -q
  printf 'ROLE_TEMPLATES=( "ml=%s" "backend=%s" )\n' "$T/ml-tpl" "$T/be-tpl" > .devbox.conf
}

# Empty folder, no --role: the ml template.
proj p1; out="$("$DEVBOX" up 2>&1 </dev/null)" || fail "up: $out"
has "ml: hooks copied" "$(cat .claude/hooks/guard.py 2>&1)" "# ml"
has "ml: skills copied" "$(cat .claude/skills/s/SKILL.md 2>&1)" "ml"
has "ml: settings.json from templates/" "$(cat .claude/settings.json 2>&1)" '"role": "ml"'
has "ml: template version" "$(cat .claude/template-version 2>&1)" "ml-tpl v3 @ "
has "ml: said so" "$out" "role ml: agent template ml-tpl copied into .claude/"
has "container started" "$(cat "$STUB_LOG")" "--name p1 "

# Another role with no template: nothing from ml.
proj p2; out="$("$DEVBOX" up --role data 2>&1 </dev/null)" || fail "up --role data: $out"
[ ! -e .claude ] && ok "role without template: no .claude" || fail "role without template: no .claude"
has "role without template: said so" "$out" "role data has no template"

# --role none, and ROLE=none in the config: nothing.
proj p3; "$DEVBOX" up --role none >/dev/null 2>&1 </dev/null || fail "up --role none"
[ ! -e .claude ] && ok "--role none: no .claude" || fail "--role none: no .claude"
proj p4; echo ROLE=none >> .devbox.conf; "$DEVBOX" up >/dev/null 2>&1 </dev/null || fail "ROLE=none"
[ ! -e .claude ] && ok "ROLE=none: no .claude" || fail "ROLE=none: no .claude"

# A role with its own template gets that one, not ml's.
proj p5; "$DEVBOX" up --role backend >/dev/null 2>&1 </dev/null || fail "up --role backend"
has "backend: its own hooks" "$(cat .claude/hooks/guard.py 2>&1)" "# backend"
has "backend: its settings" "$(cat .claude/settings.json 2>&1)" '"role": "backend"'

# A folder with files in it is never touched.
proj p6; echo hi > README.md; "$DEVBOX" up >/dev/null 2>&1 </dev/null || fail "up in a repo"
[ ! -e .claude ] && ok "folder with files: no template" || fail "folder with files: no template"

# An existing container: no template, even if the folder is empty.
proj p7; out="$(STUB_EXISTS=1 "$DEVBOX" up 2>&1 </dev/null)" || fail "up on an existing container: $out"
has "existing container: started as is" "$out" "p7 is up"
[ ! -e .claude ] && ok "existing container: no template" || fail "existing container: no template"

# A clone that fails warns and the container still starts.
proj p8; printf 'ROLE_TEMPLATES=( "ml=%s" )\n' "$T/nowhere" >> .devbox.conf; : > "$STUB_LOG"
out="$("$DEVBOX" up 2>&1 </dev/null)" || fail "up with a bad template: $out"
has "bad template: warns" "$out" "can't clone $T/nowhere"
has "bad template: container starts" "$(cat "$STUB_LOG")" "--name p8 "
[ ! -e .claude ] && ok "bad template: no .claude" || fail "bad template: no .claude"

has "--role needs a value" "$("$DEVBOX" up --role 2>&1 </dev/null)" "--role needs a role: ml none"
has "config shows ROLE" "$("$DEVBOX" config)" 'ROLE="ml"'
done_
