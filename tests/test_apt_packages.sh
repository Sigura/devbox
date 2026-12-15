#!/usr/bin/env bash
# APT_PACKAGES and .devbox/Dockerfile.extra: the project's thin image FROM the base, its tag, when it is
# built, what runs on it, and ls/images/prune on it. Against a stub docker; no daemon needed.
. "$(dirname "$0")/lib.sh"
echo "test_apt_packages"

mkdir -p "$T/bin" "$T/images" "$T/proj"; (cd "$T/proj" && git init -q && touch README.md)
# The base's ID, the derived tags built so far (a file per tag holding its devbox.base), one container.
export STUB_LOG="$T/docker.log" STUB_IMAGES="$T/images" STUB_BASE_ID=sha:base1 STUB_BOX_IMAGE=""
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "$STUB_LOG"
last="${*: -1}"
case "$1" in
  version) echo 27.0 ;;
  context) [ "$2" != inspect ] || echo unix:///var/run/docker.sock ;;
  image)
    [ "$2" = inspect ] || exit 0
    case "$last" in
      devbox-claude:*)
        case "$*" in *'{{.Id}}'*) echo "$STUB_BASE_ID" ;; *devbox.inputs*) echo '<no value>' ;; esac ;;
      devbox-claude-*:*|id:*)
        f="$STUB_IMAGES/${last#id:}"; [ -f "$f" ] || exit 1
        case "$*" in *'{{.Id}}'*) echo "id:${last#id:}" ;; *devbox.base*) cat "$f" ;; esac ;;
      *) exit 1 ;;
    esac ;;
  build)
    t=""; base=""; prev=""
    for x in "$@"; do [ "$prev" != -t ] || t="$x"; [[ $x != devbox.base=* ]] || base="${x#devbox.base=}"; prev="$x"; done
    cat > "$STUB_IMAGES.dockerfile"; [ -z "$t" ] || echo "$base" > "$STUB_IMAGES/$t" ;;
  inspect)
    [ "$last" = boxed ] && [ -n "$STUB_BOX_IMAGE" ] || exit 1
    case "$*" in
      *'{{.Image}}'*) echo "id:$STUB_BOX_IMAGE" ;;
      *State.Status*) echo running ;;
      *devbox.project*) echo /elsewhere ;;
    esac ;;
  ps) [[ $* != *label=devbox=1* ]] || [ -z "$STUB_BOX_IMAGE" ] || echo boxed ;;
  images)
    case "$*" in
      *devbox.derived=1*'{{.Repository}}'*) [ -z "${STUB_DERIVED:-}" ] || echo devbox-claude-proj ;;
      *'devbox-claude-proj --format'*) [ -z "${STUB_DERIVED:-}" ] || printf '%s\n' \
        "aaa 2026-11-01 10:00:00 +0000 UTC" "ccc 2026-11-05 10:00:00 +0000 UTC" "bbb 2026-11-03 10:00:00 +0000 UTC" ;;
    esac ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"; export PATH="$T/bin:$PATH"
cd "$T/proj" || exit 1
up() { : > "$STUB_LOG"; "$DEVBOX" up 2>&1 </dev/null || true; }
run_image() { grep '^docker run -d --name proj ' "$STUB_LOG" | awk '{print $NF}'; }
builds() { grep -c '^docker build' "$STUB_LOG" || true; }

echo 'ROLE=none' > .devbox.conf
up >/dev/null
eq "none set: nothing built" "$(builds)" 0
eq "none set: runs the base" "$(run_image)" devbox-claude:latest

printf 'ROLE=none\nAPT_PACKAGES=( default-jre-headless )\nAPT_PACKAGES+=( cuda-nvcc-12-8 )\n' > .devbox.conf
mkdir -p .devbox; echo 'RUN dpkg -i /tmp/cuda-keyring.deb' > .devbox/Dockerfile.extra
out="$(up)"
eq "set: built once" "$(builds)" 1
has "set: says what it builds" "$out" "building devbox-claude-proj:"
first="$(run_image)"
[[ $first =~ ^devbox-claude-proj:[0-9a-f]{12}$ ]] && ok "set: runs the project's image, tag from a hash" || fail "set: project image name [$first]"
df="$(cat "$T/images.dockerfile")"
eq "Dockerfile: FROM the base" "$(head -1 <<<"$df")" "FROM devbox-claude:latest"
eq "Dockerfile: extra lines before the packages" "$(sed -n 2p <<<"$df")" "RUN dpkg -i /tmp/cuda-keyring.deb"
has "Dockerfile: the packages" "$(sed -n 3p <<<"$df")" "apt-get install -y --no-install-recommends default-jre-headless cuda-nvcc-12-8"
b="$(grep '^docker build' "$STUB_LOG")"
has "build: labelled derived" "$b" "--label devbox.derived=1 --label devbox.base=sha:base1 --label devbox.project=$T/proj"

up >/dev/null
eq "same spec, same base: not built again" "$(builds)" 0
eq "same spec, same base: same tag" "$(run_image)" "$first"

echo 'RUN true' >> .devbox/Dockerfile.extra
up >/dev/null
eq "Dockerfile.extra changed: built" "$(builds)" 1
second="$(run_image)"
[ "$second" != "$first" ] && ok "Dockerfile.extra changed: new tag" || fail "Dockerfile.extra changed: new tag"
echo 'APT_PACKAGES+=( sox )' >> .devbox.conf
up >/dev/null
eq "APT_PACKAGES changed: built" "$(builds)" 1
third="$(run_image)"
STUB_BASE_ID=sha:base2 up >/dev/null
eq "new base: built" "$(builds)" 1
[ "$(run_image)" != "$third" ] && ok "new base: new tag" || fail "new base: new tag"

has "bad package name refused" "$(printf 'APT_PACKAGES=( "x;rm" )\n' >> .devbox.conf; "$DEVBOX" config 2>&1 || true)" "x;rm isn't an apt package name"
sed -i '$d' .devbox.conf

echo 'IMAGE=devbox-claude:20261001-0800' >> .devbox.conf
up >/dev/null
eq "own IMAGE: nothing built" "$(builds)" 0
has "own IMAGE: doctor says the packages are ignored" "$("$DEVBOX" doctor 2>&1 || true)" "APT_PACKAGES/.devbox/Dockerfile.extra are ignored: IMAGE=devbox-claude:20261001-0800 is your own"
sed -i '$d' .devbox.conf

# ROLE=android: a JDK in the project's image, unless the project names one.
printf 'ROLE=android\nANDROID_SDK=""\nGRADLE_CACHE=""\n' > .devbox.conf; rm -f .devbox/Dockerfile.extra
up >/dev/null
has "android: JDK 17 built in" "$(cat "$T/images.dockerfile")" "--no-install-recommends openjdk-17-jdk-headless "
printf 'ROLE=android\nANDROID_SDK=""\nGRADLE_CACHE=""\nAPT_PACKAGES=( openjdk-21-jdk-headless espeak-ng )\n' > .devbox.conf
up >/dev/null
has "android: the project's JDK instead" "$(cat "$T/images.dockerfile")" "--no-install-recommends openjdk-21-jdk-headless espeak-ng &&"

# A running container on the derived image: current while its base is the current one.
eq "ls: derived on the current base is current" "$(STUB_BOX_IMAGE="$third" "$DEVBOX" ls | grep boxed | awk '{print $3}')" current
eq "ls: derived on an older base is OUTDATED" "$(STUB_BOX_IMAGE="$third" STUB_BASE_ID=sha:base9 "$DEVBOX" ls | grep boxed | awk '{print $3}')" OUTDATED

: > "$STUB_LOG"; STUB_DERIVED=1 "$DEVBOX" prune --all -y >/dev/null 2>&1
eq "prune --all: project images beyond KEEP_IMAGES, oldest first" "$(grep '^docker rmi' "$STUB_LOG")" "docker rmi devbox-claude-proj:aaa"
done_
