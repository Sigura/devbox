#!/usr/bin/env bash
# devbox-conda install|update: ROLE=ml's conda, run as you inside Claude's container. Miniforge goes
# into the project's conda volume (DEVBOX_CONDA_ROOT, writable here, read-only in jobs and services)
# and the project env (DEVBOX_CONDA_ENV) is made from its files. install does what is missing and
# is quick once done; update brings the env in line with changed files. The files' hashes go to
# .devbox/conda-env.sha256 in the project, which devbox doctor checks on the host.
set -euo pipefail
root="${DEVBOX_CONDA_ROOT:?not a devbox ML container}" env="${DEVBOX_CONDA_ENV:?}" proj="${DEVBOX_PROJECT:?}"
stamp="$proj/.devbox/conda-env.sha256"
cd "$proj"

envfile() { local f; for f in environment.yml environment.yaml; do [ ! -f "$f" ] || { echo "$f"; return 0; }; done; }
reqfile() { local f; for f in requirements-dev.txt requirements.txt; do [ ! -f "$f" ] || { echo "$f"; return 0; }; done; }
deps() { local f; envfile; reqfile; for f in pyproject.toml setup.py; do [ ! -f "$f" ] || echo "$f"; done; }
pip_deps() {
  local r; r="$(reqfile)"
  [ -z "$r" ] || "$env/bin/pip" install -r "$r"
  if [ -f pyproject.toml ] || [ -f setup.py ]; then "$env/bin/pip" install -e .; fi
}
save_stamp() {
  local f=(); mapfile -t f < <(deps)
  mkdir -p "$(dirname "$stamp")"
  if [ ${#f[@]} -gt 0 ]; then sha256sum "${f[@]}" > "$stamp"; else : > "$stamp"; fi
}

miniforge() {
  [ ! -x "$root/bin/conda" ] || return 0
  local a rel tag url sum f
  a="$(uname -m)"
  echo "devbox-conda: installing Miniforge into $root (the project's conda volume)"
  # The latest release's tag from github.com's redirect, not api.github.com: the API's anonymous
  # limit (60 an hour per IP) runs out on shared addresses, and no token belongs in the container.
  rel=https://github.com/conda-forge/miniforge/releases
  tag="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$rel/latest")"; tag="${tag##*/}"
  url="$rel/download/$tag/Miniforge3-$tag-Linux-$a.sh"
  sum="$(curl -fsSL "$url.sha256" | cut -d' ' -f1)"
  [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || { echo "devbox-conda: no sha256 for Miniforge3-$tag-Linux-$a.sh in the latest release" >&2; return 1; }
  f="$(mktemp --suffix=.sh)"
  curl -fsSL "$url" -o "$f"
  echo "$sum  $f" | sha256sum -c -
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
  if [ -n "$e" ]; then "$root/bin/conda" env create -p "$env" -f "$e"
  else "$root/bin/conda" create -y -p "$env" python pip; fi
  pip_deps
  save_stamp
}

update_env() {
  [ -x "$env/bin/python" ] || { create_env; return; }
  local e; e="$(envfile)"
  echo "devbox-conda: updating $env from: $(deps | paste -sd' ' - | grep . || echo nothing)"
  [ -z "$e" ] || "$root/bin/conda" env update -p "$env" -f "$e" --prune
  pip_deps
  save_stamp
}

case "${1:-install}" in
  install) miniforge; create_env ;;
  update)  miniforge; update_env ;;
  *) echo "usage: devbox-conda install|update" >&2; exit 2 ;;
esac
echo "devbox-conda: ready: $env"
