#!/usr/bin/env bash
# One asset of a GitHub release, checked against the sha256 digest GitHub publishes for it (assets
# without one are refused).
#   gh-release.sh OWNER/REPO TAG|latest NAME-REGEX OUT [URL SHA256]   download (Dockerfile); URL and
#                                                                     SHA256 given: no API lookup
#   gh-release.sh --resolve OWNER/REPO TAG|latest NAME-REGEX          print "URL SHA256" (devbox build,
#                                                                     on the host)
# $GITHUB_TOKEN, if set, authenticates the API lookup: the anonymous limit (60 an hour per IP) runs
# out on shared CI runners. devbox build resolves on the host with it, so it never enters the image.
set -euo pipefail
resolve=0; [ "${1:-}" != --resolve ] || { resolve=1; shift; }
repo="$1" tag="$2" re="$3" out="${4:-}" url="${5:-}" sum="${6:-}"
if [ -z "$url" ]; then
  api="${GH_API:-https://api.github.com}/repos/$repo/releases"
  if [ "$tag" = latest ]; then api+=/latest; else api+="/tags/$tag"; fi
  auth=(); [ -z "${GITHUB_TOKEN:-}" ] || auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  json="$(curl -fsSL ${auth[@]+"${auth[@]}"} "$api")"
  asset="$(jq -c --arg re "$re" '[.assets[] | select(.name | test($re))][0] // empty' <<<"$json")"
  [ -n "$asset" ] || { echo "gh-release: no asset of $repo $tag matches $re" >&2; exit 1; }
  sum="$(jq -r '.digest // "" | ltrimstr("sha256:")' <<<"$asset")"
  [ -n "$sum" ] || { echo "gh-release: $repo $tag: no sha256 digest for $(jq -r .name <<<"$asset")" >&2; exit 1; }
  url="$(jq -r .browser_download_url <<<"$asset")"
fi
[ "$resolve" = 0 ] || { echo "$url $sum"; exit 0; }
curl -fsSL "$url" -o "$out"
echo "$sum  $out" | sha256sum -c - >&2
echo "$url"
