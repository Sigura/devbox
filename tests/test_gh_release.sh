#!/usr/bin/env bash
# gh-release.sh (Dockerfile, devbox build): picks the asset by name, checks GitHub's sha256 digest, refuses
# assets without one. Against a stub curl.
. "$(dirname "$0")/lib.sh"
echo "test_gh_release"

G="$ROOT/gh-release.sh"
mkdir -p "$T/bin" "$T/srv"; printf 'tool' > "$T/srv/tool-x86_64.tgz"
sum="$(sha256sum "$T/srv/tool-x86_64.tgz" | cut -d' ' -f1)"
asset() { printf '{"name":"%s","browser_download_url":"https://dl/%s"%s}' "$1" "$1" "${2:+,\"digest\":\"sha256:$2\"}"; }
release() { printf '{"tag_name":"%s","assets":[%s,%s]}' "$1" "$(asset tool-aarch64.tgz 00)" "$2" > "$T/srv/release.json"; }
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$T/curl.log"
url="" out=""; while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift ;; -*) ;; *) url="$1" ;; esac; shift; done
case "$url" in
  */releases/latest|*/releases/tags/*) cat "$T/srv/release.json" ;;
  https://dl/*) cp "$T/srv/${url#https://dl/}" "$out" ;;
  *) exit 22 ;;
esac
STUB
chmod +x "$T/bin/curl"; export PATH="$T/bin:$PATH" T

release v1.2.3 "$(asset tool-x86_64.tgz "$sum")"
eq "latest: prints the URL" "$(bash "$G" o/tool latest '^tool-x86_64\.tgz$' "$T/out.tgz" 2>/dev/null)" https://dl/tool-x86_64.tgz
eq "asset downloaded" "$(cat "$T/out.tgz")" tool
has "latest release asked" "$(cat "$T/curl.log")" "/repos/o/tool/releases/latest"
bash "$G" o/tool v1.2.3 '^tool-x86_64\.tgz$' "$T/out.tgz" >/dev/null 2>&1 || fail "pinned tag"
has "pinned tag asked" "$(cat "$T/curl.log")" "/repos/o/tool/releases/tags/v1.2.3"

rc=0; out="$(bash "$G" o/tool latest '^tool-riscv\.tgz$' "$T/out.tgz" 2>&1)" || rc=$?
has "no matching asset" "$out" "no asset of o/tool latest matches"; eq "no asset fails" "$rc" 1
release v1 "$(asset tool-x86_64.tgz "")"
rc=0; out="$(bash "$G" o/tool latest '^tool-x86_64\.tgz$' "$T/out.tgz" 2>&1)" || rc=$?
has "no digest refused" "$out" "no sha256 digest"; eq "no digest fails" "$rc" 1
release v1 "$(asset tool-x86_64.tgz "$(printf 0%.0s {1..64})")"
rc=0; bash "$G" o/tool latest '^tool-x86_64\.tgz$' "$T/out.tgz" >/dev/null 2>&1 || rc=$?
[ "$rc" != 0 ] && ok "wrong digest fails" || fail "wrong digest fails"

# A token goes to the API lookup; without one, no header.
grep -q Authorization "$T/curl.log" && fail "no token: no header" || ok "no token: no header"
: > "$T/curl.log"; release v1.2.3 "$(asset tool-x86_64.tgz "$sum")"
GITHUB_TOKEN=tok1 bash "$G" o/tool latest '^tool-x86_64\.tgz$' "$T/out.tgz" >/dev/null 2>&1 || fail "with GITHUB_TOKEN"
has "GITHUB_TOKEN: API lookup authenticated" "$(grep releases/latest "$T/curl.log")" "Authorization: Bearer tok1"

# --resolve (devbox build, on the host): "URL SHA256", nothing downloaded. Given those, the download
# (Dockerfile) asks no API and still checks the digest.
: > "$T/curl.log"; rm -f "$T/out.tgz"
eq "resolve: URL and digest" "$(bash "$G" --resolve o/tool latest '^tool-x86_64\.tgz$')" "https://dl/tool-x86_64.tgz $sum"
eq "resolve: nothing downloaded" "$(grep -c 'https://dl/' "$T/curl.log" || true)" 0
: > "$T/curl.log"
bash "$G" o/tool latest '^tool-x86_64\.tgz$' "$T/out.tgz" https://dl/tool-x86_64.tgz "$sum" >/dev/null 2>&1 || fail "given URL"
eq "given URL: downloaded" "$(cat "$T/out.tgz")" tool
eq "given URL: no API lookup" "$(grep -c api.github.com "$T/curl.log" || true)" 0
rc=0; bash "$G" o/tool latest '^tool-x86_64\.tgz$' "$T/out.tgz" https://dl/tool-x86_64.tgz "$(printf 0%.0s {1..64})" >/dev/null 2>&1 || rc=$?
[ "$rc" != 0 ] && ok "given URL: wrong digest fails" || fail "given URL: wrong digest fails"
done_
