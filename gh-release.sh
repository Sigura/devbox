#!/usr/bin/env bash
# Build-time helper (Dockerfile): downloads one asset of a GitHub release, checked against the
# sha256 digest GitHub publishes for it (assets without one are refused), and prints the tag.
#   gh-release.sh OWNER/REPO TAG|latest NAME-REGEX OUT
# A GitHub token ($GITHUB_TOKEN, or the build secret github_token) raises the API's rate limit
# for unauthenticated callers (60 an hour per IP, often spent on shared CI runners).
set -euo pipefail
repo="$1" tag="$2" re="$3" out="$4"
api="${GH_API:-https://api.github.com}/repos/$repo/releases"
if [ "$tag" = latest ]; then api+=/latest; else api+="/tags/$tag"; fi
tok="${GITHUB_TOKEN:-}" secret="${GH_TOKEN_FILE:-/run/secrets/github_token}" auth=()
[ -n "$tok" ] || [ ! -r "$secret" ] || tok="$(cat "$secret")"
[ -z "$tok" ] || auth=(-H "Authorization: Bearer $tok")
json="$(curl -fsSL ${auth[@]+"${auth[@]}"} "$api")"
asset="$(jq -c --arg re "$re" '[.assets[] | select(.name | test($re))][0] // empty' <<<"$json")"
[ -n "$asset" ] || { echo "gh-release: no asset of $repo $tag matches $re" >&2; exit 1; }
sum="$(jq -r '.digest // "" | ltrimstr("sha256:")' <<<"$asset")"
[ -n "$sum" ] || { echo "gh-release: $repo $tag: no sha256 digest for $(jq -r .name <<<"$asset")" >&2; exit 1; }
curl -fsSL "$(jq -r .browser_download_url <<<"$asset")" -o "$out"
echo "$sum  $out" | sha256sum -c - >&2
jq -r .tag_name <<<"$json"
