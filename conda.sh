#!/usr/bin/env bash
# devbox-conda install|update: ROLE=ml's conda, run as you inside Claude's container. Miniforge goes
# into the project's conda volume (DEVBOX_CONDA_ROOT, writable here, read-only in jobs and services)
# and the project env (DEVBOX_CONDA_ENV) is made from its files. install does what is missing and
# is quick once done; update brings the env in line with changed files. The files' hashes go to
# .devbox/conda-env.sha256 in the project, which devbox doctor checks on the host.
# With a package cache (DEVBOX_PACKAGE_CACHE, docs/package-cache.md) the Miniforge installer and the wheels
# of what pip installs are kept there, and offline (DEVBOX_OFFLINE) both come from it; conda's packages and
# its offline mode are devbox's env vars (CONDA_PKGS_DIRS, CONDA_OFFLINE).
set -euo pipefail
root="${DEVBOX_CONDA_ROOT:?not a devbox ML container}" env="${DEVBOX_CONDA_ENV:?}" proj="${DEVBOX_PROJECT:?}"
stamp="$proj/.devbox/conda-env.sha256"
cache="${DEVBOX_PACKAGE_CACHE:-}" offline="${DEVBOX_OFFLINE:-}"
keep=""; [ -z "$cache" ] || [ -n "$offline" ] || [ ! -w "$cache" ] || keep=1   # downloads are added to the cache
cd "$proj"

envfile() { local f; for f in environment.yml environment.yaml; do [ ! -f "$f" ] || { echo "$f"; return 0; }; done; }
reqfiles() { local f; for f in requirements.txt requirements-dev.txt; do [ ! -f "$f" ] || echo "$f"; done; }
deps() { local f; envfile; reqfiles; for f in pyproject.toml setup.py; do [ ! -f "$f" ] || echo "$f"; done; }
# A step that fails is a warning and the install goes on; its file is in failed, which keeps the stamp
# from vouching for it (doctor then calls it changed) and makes the end say so.
failed=()
step() {   # step WHAT CMD...
  "${@:2}" && return 0
  echo "devbox-conda: warning: $1 failed (output above); going on" >&2
  return 1
}
clog() { [ -z "$keep" ] || echo "$(date -Is) $(id -un) $proj: $*" >> "$cache/installs.log"; }
# pip's own cache needs the index, so without a network it installs nothing. What `pip install ARGS` takes
# from the index or a URL is kept as wheels instead (not the project itself: another project would get it
# by name); offline, devbox's PIP_NO_INDEX and PIP_FIND_LINKS make pip install from them.
wheels() {   # wheels ARGS...
  [ -n "$keep" ] || return 0
  local reqs
  reqs="$("$env/bin/pip" install --quiet --dry-run --ignore-installed --report - "$@" | "$env/bin/python" -c '
import json, sys
for i in json.load(sys.stdin)["install"]:
    d, m = i["download_info"], i["metadata"]
    if "dir_info" in d:
        continue
    if "vcs_info" in d:
        v = d["vcs_info"]
        print("{} @ {}+{}@{}".format(m["name"], v["vcs"], d["url"], v["commit_id"]))
    elif i.get("is_direct"):
        print("{} @ {}".format(m["name"], d["url"]))
    else:
        print("{}=={}".format(m["name"], m["version"]))')" || return 1
  mkdir -p "$cache/pip/wheels"
  [ -z "$reqs" ] || xargs -d '\n' "$env/bin/pip" wheel --quiet --no-deps -w "$cache/pip/wheels" <<<"$reqs"
}
# The project's build requirements ([build-system] requires): pip installs them for `pip install -e .`.
build_wheels() {
  [ -n "$keep" ] || return 0
  local reqs
  reqs="$("$env/bin/python" -c '
import os
try:
    import tomllib
except ImportError:
    from pip._vendor import tomli as tomllib
reqs = ["setuptools>=40.8.0"]   # what pip takes when pyproject.toml names none
if os.path.exists("pyproject.toml"):
    with open("pyproject.toml", "rb") as f:
        reqs = tomllib.load(f).get("build-system", {}).get("requires", reqs)
print("\n".join(reqs))')" || return 1
  mkdir -p "$cache/pip/wheels"
  [ -z "$reqs" ] || xargs -d '\n' "$env/bin/pip" wheel --quiet -w "$cache/pip/wheels" <<<"$reqs"
}
pip_deps() {
  local r f
  for r in $(reqfiles); do
    if step "pip install -r $r" "$env/bin/pip" install -r "$r"; then
      step "keeping the wheels of $r in $cache" wheels -r "$r" || true
    else failed+=("$r"); fi
  done
  if [ -f pyproject.toml ] || [ -f setup.py ]; then
    if step "pip install -e ." "$env/bin/pip" install -e .; then
      { step "keeping the build requirements' wheels in $cache" build_wheels && step "keeping the wheels of . in $cache" wheels -e .; } || true
    else for f in pyproject.toml setup.py; do [ ! -f "$f" ] || failed+=("$f"); done; fi
  fi
}
save_stamp() {
  local f
  mkdir -p "$(dirname "$stamp")"
  : > "$stamp"
  for f in $(deps); do
    if [[ " ${failed[*]} " == *" $f "* ]]; then printf '%064d  %s\n' 0 "$f" >> "$stamp"; else sha256sum "$f" >> "$stamp"; fi
  done
}

miniforge() {
  [ ! -x "$root/bin/conda" ] || return 0
  local a rel tag url sum f name kept="$cache/conda/installers"
  a="$(uname -m)"
  echo "devbox-conda: installing Miniforge into $root (the project's conda volume)"
  # The cache's installer first, online too; --no-cache (DEVBOX_NO_CACHE) fetches the latest.
  f=""; [ -z "$cache" ] || [ -n "${DEVBOX_NO_CACHE:-}" ] \
    || f="$(find "$kept" -maxdepth 1 -name "Miniforge3-*-Linux-$a.sh" -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2-)"
  if [ -n "$offline" ] || [ -n "$f" ]; then
    [ -n "$f" ] || { echo "devbox-conda: offline, and no Miniforge installer$([ -z "$cache" ] || echo " in $kept"): the first install needs the network once" >&2; return 1; }
    if [ -n "$offline" ]; then echo "devbox-conda: offline: $f"; else echo "devbox-conda: ${f##*/} from $kept"; fi
    (cd "$kept" && sha256sum -c "${f##*/}.sha256")
    bash "$f" -b -u -p "$root"
    return
  fi
  # The latest release's tag from github.com's redirect, not api.github.com: the API's anonymous
  # limit (60 an hour per IP) runs out on shared addresses, and no token belongs in the container.
  [ -n "$keep" ] || echo "devbox-conda: warning: no writable package cache (PACKAGE_CACHE on the host): the Miniforge installer and pip's wheels aren't kept for offline installs" >&2
  rel=https://github.com/conda-forge/miniforge/releases
  tag="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$rel/latest")"; tag="${tag##*/}"
  url="$rel/download/$tag/Miniforge3-$tag-Linux-$a.sh"
  sum="$(curl -fsSL "$url.sha256" | cut -d' ' -f1)"
  [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || { echo "devbox-conda: no sha256 for Miniforge3-$tag-Linux-$a.sh in the latest release" >&2; return 1; }
  name="Miniforge3-$tag-Linux-$a.sh"
  f="$(mktemp --suffix=.sh)"
  if [ -n "$cache" ] && echo "$sum  $kept/$name" | sha256sum -c --status - 2>/dev/null; then
    echo "devbox-conda: $name from $kept"; cp "$kept/$name" "$f"
  else
    curl -fsSL "$url" -o "$f"
  fi
  echo "$sum  $f" | sha256sum -c -
  if [ -n "$keep" ] && [ ! -f "$kept/$name" ]; then
    mkdir -p "$kept"; cp "$f" "$kept/$name.part-$$"; mv "$kept/$name.part-$$" "$kept/$name"
    echo "$sum  $name" > "$kept/$name.sha256"; clog "Miniforge installer $name"
  fi
  # -u: a failed earlier try may have left a partial install behind
  bash "$f" -b -u -p "$root"
  rm -f "$f"
}

create_env() {
  # No stamp: never made, or a run that failed half-way, which starts over.
  [ ! -x "$env/bin/python" ] || [ ! -f "$stamp" ] || return 0
  local e; e="$(envfile)"
  echo "devbox-conda: creating $env from: $(deps | paste -sd' ' - | grep . || echo python + pip)"
  rm -rf "$env"
  [ -z "$e" ] || step "conda env create -f $e" "$root/bin/conda" env create -p "$env" -f "$e" || failed+=("$e")
  if [ ! -x "$env/bin/python" ]; then
    [ -z "$e" ] || echo "devbox-conda: a plain python + pip env instead, for the rest" >&2
    rm -rf "$env"; "$root/bin/conda" create -y -p "$env" python pip
  fi
  pip_deps
  save_stamp
  clog "conda env $(basename "$env") created from: $(deps | paste -sd' ' - | grep . || echo python + pip)"
}

update_env() {
  [ -x "$env/bin/python" ] || { create_env; return; }
  local e; e="$(envfile)"
  echo "devbox-conda: updating $env from: $(deps | paste -sd' ' - | grep . || echo nothing)"
  [ -z "$e" ] || step "conda env update -f $e" "$root/bin/conda" env update -p "$env" -f "$e" --prune || failed+=("$e")
  pip_deps
  save_stamp
  clog "conda env $(basename "$env") updated from: $(deps | paste -sd' ' - | grep . || echo nothing)"
}

case "${1:-install}" in
  install) miniforge; create_env ;;
  update)  miniforge; update_env ;;
  *) echo "usage: devbox-conda install|update" >&2; exit 2 ;;
esac
if [ ${#failed[@]} -gt 0 ]; then
  echo "devbox-conda: $env is there, but not all of ${failed[*]} installed (warnings above): fix it, then devbox-conda update" >&2
  exit 1
fi
echo "devbox-conda: ready: $env"
