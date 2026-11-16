#!/usr/bin/env bash
# /po's engine in the Telegram daemon's container (devbox tg up with TG_POLISH_MODELS): its conda env
# is made once in TG_POLISH_HOME, a folder of the host, and used from there on every later start.
# A changed polish/environment.yml doesn't remake it: devbox doctor says so, and how.
set -euo pipefail
home="${TG_POLISH_HOME:?not the Telegram container of devbox}"
here="$(cd "$(dirname "$0")" && pwd)"
[ -f "$home/environment.yml" ] || cp "$here/polish/environment.yml" "$home/environment.yml"
echo "tg-polish: the engine's env in $home (the first time: a download of about 1 GB)"
DEVBOX_CONDA_ROOT="$home/conda" DEVBOX_CONDA_ENV="$home/env" DEVBOX_PROJECT="$home" devbox-conda install
cd "$here"
exec "$home/env/bin/python" -m polish.server
