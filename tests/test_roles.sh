#!/usr/bin/env bash
# Roles: no template by default; `devbox up` in an empty folder copies the template ROLE_TEMPLATES gives
# its role into .claude/; another role, none, or a folder with files gets nothing. `devbox template`
# adds one to any project, keeping what is there. Stub docker, local template repos.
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

# Nothing configured: an empty folder gets no template and no word about it.
mkdir -p "$T/p9"; cd "$T/p9" || exit 1; git init -q
out="$("$DEVBOX" up 2>&1 </dev/null)" || fail "up with no templates: $out"
[ ! -e .claude ] && ok "default: no template" || fail "default: no template"
eq "default: no word about templates" "$(grep -ci 'template' <<<"$out" || true)" 0

# devbox template: from a repo, a plain folder, a name; existing files kept.
tpl "$T/url-tpl" url
out="$("$DEVBOX" template "file://$T/url-tpl" 2>&1)" || fail "template from a repo: $out"
has "template from a repo: copied" "$(cat .claude/hooks/guard.py 2>&1)" "# url"
has "template from a repo: version" "$(cat .claude/template-version 2>&1)" "url-tpl v3 @ "
has "template from a repo: said so" "$out" "agent template url-tpl copied into .claude/"

mkdir -p "$T/p10"; cd "$T/p10" || exit 1; git init -q; echo hi > README.md
mkdir -p .claude/hooks; echo mine > .claude/hooks/guard.py; echo '{"mine": 1}' > .claude/settings.json
mkdir -p "$T/plain/claude/agents"; echo agent > "$T/plain/claude/agents/a.md"
out="$("$DEVBOX" template "$T/plain" 2>&1)" || fail "template from a folder: $out"
has "template from a folder: copied" "$(cat .claude/agents/a.md 2>&1)" "agent"
has "template from a folder: version" "$(cat .claude/template-version 2>&1)" "plain"
out="$("$DEVBOX" template "$T/ml-tpl" 2>&1)" || fail "template over existing files: $out"
eq "existing file kept" "$(cat .claude/hooks/guard.py)" mine
eq "existing settings kept" "$(cat .claude/settings.json)" '{"mine": 1}'
has "new file added" "$(cat .claude/skills/s/SKILL.md 2>&1)" "ml"
has "kept files counted" "$out" "(files already there kept: 1)"
printf 'ROLE_TEMPLATES=( "be=%s" )\n' "$T/be-tpl" > .devbox.conf
out="$("$DEVBOX" template be 2>&1)" || fail "template by name: $out"
has "template by name" "$out" "agent template be-tpl copied"
has "running container: told to restart" "$(STUB_EXISTS=1 "$DEVBOX" template be 2>&1)" "devbox restart"

! "$DEVBOX" template "$T/nowhere" >/dev/null 2>&1 && ok "bad source: fails" || fail "bad source: fails"
has "bad source: says why" "$("$DEVBOX" template "$T/nowhere" 2>&1 || true)" "can't clone $T/nowhere"
mkdir -p "$T/noclaude"
has "no claude/: says so" "$("$DEVBOX" template "$T/noclaude" 2>&1 || true)" "has no claude/ folder"
has "template needs a source" "$("$DEVBOX" template 2>&1 || true)" "template NAME|DIR|GIT_URL"

# No role in the settings: a Node project (package.json, no Python env files) is web, with no conda and
# devbox's rules for it; Python's files beside it keep ml. --role=NAME is --role NAME, and attach
# takes up's options for the up it does first.
web() { mkdir -p "$T/$1"; cd "$T/$1" || exit 1; git init -q; echo '{}' > package.json; }
web w1; : > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 </dev/null || fail "up w1"
has "package.json: role web" "$(grep -- '--name w1 ' "$STUB_LOG")" "--label devbox.role=web "
has "web: the container is told its role" "$(grep -- '--name w1 ' "$STUB_LOG")" "-e DEVBOX_ROLE=web "
eq "web: no conda" "$(grep -- '--name w1 ' "$STUB_LOG" | grep -c DEVBOX_CONDA || true)" 0
has "web: shown in the settings" "$("$DEVBOX" config)" 'ROLE="web"'
grep -q 'COPY roles/ /etc/devbox/roles/' "$ROOT/Dockerfile" && grep -qF '/etc/devbox/roles/$role.md' "$ROOT/session.sh" && [ -s "$ROOT/roles/web.md" ] \
  && ok "web: its rules are in the image and appended to Claude's" || fail "web: its rules are in the image and appended to Claude's"
web w2; touch requirements.txt; : > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 </dev/null || fail "up w2"
has "package.json beside requirements.txt: ml" "$(grep -- '--name w2 ' "$STUB_LOG")" "--label devbox.role=ml "
web w3; : > "$STUB_LOG"; "$DEVBOX" up --role=ml >/dev/null 2>&1 </dev/null || fail "up w3 --role=ml"
has "--role=ml: the flag wins, in one word too" "$(grep -- '--name w3 ' "$STUB_LOG")" "--label devbox.role=ml "
proj w4; : > "$STUB_LOG"; "$DEVBOX" attach --role=web >/dev/null 2>&1 </dev/null || true
has "attach --role=web: the up behind it takes the role" "$(grep -- '--name w4 ' "$STUB_LOG")" "--label devbox.role=web "
has "attach: an unknown option is refused, as by up" "$("$DEVBOX" attach --rolle web 2>&1 </dev/null || true)" "unknown option --rolle"

# A Gradle project is android: the host's SDK read-only with ANDROID_HOME, ~/.gradle read-write,
# Gradle's and AGP's hosts; detected like web, only without package.json or Python's files.
droid() { mkdir -p "$T/$1"; cd "$T/$1" || exit 1; git init -q; touch gradlew settings.gradle.kts; }
mkdir -p "$T/sdk"
run_of() { grep -- "--name $1 " "$STUB_LOG"; }
droid a1; printf 'ANDROID_SDK=%s\nFIREWALL=1\n' "$T/sdk" > .devbox.conf; : > "$STUB_LOG"
"$DEVBOX" up >/dev/null 2>&1 </dev/null || fail "up a1"
r="$(run_of a1)"
has "gradlew + settings.gradle.kts: role android" "$r" "--label devbox.role=android "
eq "android: no conda" "$(grep -c DEVBOX_CONDA <<<"$r" || true)" 0
has "android: the SDK read-only" "$r" "-v $T/sdk:$T/sdk:ro "
has "android: ANDROID_HOME" "$r" "-e ANDROID_HOME=$T/sdk -e ANDROID_SDK_ROOT=$T/sdk "
has "android: ~/.gradle read-write" "$r" "-v $HOME/.gradle:$HOME/.gradle "
[ -d "$HOME/.gradle" ] && ok "android: ~/.gradle made when missing" || fail "android: ~/.gradle made when missing"
eq "android: no GRADLE_USER_HOME for ~/.gradle" "$(grep -c GRADLE_USER_HOME <<<"$r" || true)" 0
has "android: Gradle's and AGP's hosts allowed" "$r" "services.gradle.org downloads.gradle.org plugins.gradle.org dl.google.com maven.google.com repo.maven.apache.org repo1.maven.org"
eq "android: defaults not written to .devbox.conf" "$(cat .devbox.conf)" "$(printf 'ANDROID_SDK=%s\nFIREWALL=1' "$T/sdk")"
[ -s "$ROOT/roles/android.md" ] && ok "android: its rules exist" || fail "android: its rules exist"
grep -qF 'ANDROID_HOME/platform-tools' "$ROOT/profile.sh" && ok "android: adb on PATH in shells" || fail "android: adb on PATH in shells"

# media_viewer's own settings: the same folders, once each, in the mode it gives; its domains kept.
droid a2; printf 'ANDROID_SDK=%s\nFIREWALL=1\nRO_MOUNTS=( %s )\nRW_MOUNTS=( %s )\nALLOW_DOMAINS="example.org dl.google.com"\n' "$T/sdk" "$T/sdk" "$HOME/.gradle" > .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 </dev/null || fail "up a2"
r="$(run_of a2)"
eq "explicit mounts: the SDK once" "$(grep -o -- "-v $T/sdk:" <<<"$r" | wc -l)" 1
eq "explicit mounts: ~/.gradle once" "$(grep -o -- "-v $HOME/.gradle:" <<<"$r" | wc -l)" 1
has "explicit domains kept, defaults added once" "$r" "DEVBOX_ALLOW_DOMAINS=example.org dl.google.com services.gradle.org"
eq "dl.google.com once" "$(grep -o 'dl.google.com' <<<"$r" | wc -l)" 1

# Overrides: another cache path gets GRADLE_USER_HOME; empty ones turn the SDK and the cache off;
# a missing SDK starts without it and says so.
droid a3; printf 'ANDROID_SDK=""\nGRADLE_CACHE=%s\n' "$T/gc" > .devbox.conf
: > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 </dev/null || fail "up a3"
r="$(run_of a3)"
has "GRADLE_CACHE elsewhere: GRADLE_USER_HOME" "$r" "-v $T/gc:$T/gc -e GRADLE_USER_HOME=$T/gc "
eq "ANDROID_SDK empty: no SDK" "$(grep -c ANDROID_HOME <<<"$r" || true)" 0
droid a4; printf 'ANDROID_SDK=%s\nGRADLE_CACHE=""\n' "$T/nosdk" > .devbox.conf
: > "$STUB_LOG"; out="$("$DEVBOX" up 2>&1 </dev/null)" || fail "up a4: $out"
has "missing SDK: says so" "$out" "no Android SDK at $T/nosdk"
eq "missing SDK, GRADLE_CACHE empty: neither mounted" "$(run_of a4 | grep -c -e ANDROID_HOME -e '\.gradle' || true)" 0

droid a5; rm gradlew; mkdir -p app/src/main; touch app/src/main/AndroidManifest.xml; : > "$STUB_LOG"
"$DEVBOX" up >/dev/null 2>&1 </dev/null || true
has "AndroidManifest.xml: role android" "$(run_of a5)" "--label devbox.role=android "
droid a6; echo '{}' > package.json; : > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 </dev/null || true
has "gradlew beside package.json: web" "$(run_of a6)" "--label devbox.role=web "
droid a7; touch requirements.txt; : > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 </dev/null || true
has "gradlew beside requirements.txt: ml" "$(run_of a7)" "--label devbox.role=ml "
web w5; : > "$STUB_LOG"; "$DEVBOX" up >/dev/null 2>&1 </dev/null || true
eq "web: none of android's" "$(run_of w5 | grep -c -e ANDROID_HOME -e '\.gradle' || true)" 0

cd "$T/p8" || exit 1
has "--role needs a value" "$("$DEVBOX" up --role 2>&1 </dev/null)" "--role needs a role: ml none"
has "config shows ROLE" "$("$DEVBOX" config)" 'ROLE="ml"'
done_
