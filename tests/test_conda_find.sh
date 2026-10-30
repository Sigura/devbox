#!/usr/bin/env bash
# Finding the host's conda when `conda` isn't on PATH (zsh/fish `conda init` makes it a shell
# function): $CONDA_EXE, then the usual install folders; none + environment.yaml says how to fix it.
# shellcheck disable=SC1090  # sources the written config
. "$(dirname "$0")/lib.sh"
echo "test_conda_find"

mkdir -p "$T/bin" "$HOME/.config/devbox"
printf '#!/usr/bin/env bash\ncase "$1 ${2:-}" in "image inspect") exit 0 ;; "inspect "*) exit 1 ;; esac\nexit 0\n' > "$T/bin/docker"
chmod +x "$T/bin/docker"
echo "GPUS=none" > "$HOME/.config/devbox/default.conf"
export PATH="$T/bin:/usr/bin:/bin"   # no conda on PATH
unset CONDA_EXE CONDA_DEFAULT_ENV
fake_conda() {  # fake_conda ROOT: a conda that knows its base and lists base only
  mkdir -p "$1/bin"
  printf '#!/usr/bin/env bash\ncase "$1" in info) echo %s ;; env) printf "base  %s\\n" ;; esac\n' "$1" "$1" > "$1/bin/conda"
  chmod +x "$1/bin/conda"
}
proj() { mkdir -p "$T/$1"; cd "$T/$1" || exit 1; git init -q; printf 'name: x\ndependencies:\n  - python=3.10\n  - pip\n' > environment.yaml; }
init() { "$DEVBOX" init -y --role none </dev/null 2>&1; }

# conda only in ~/miniforge3 (not on PATH): found, and the project gets its own env built from environment.yaml.
fake_conda "$HOME/miniforge3"; proj p1
out="$(init)" || fail "init: $out"
has "found in ~/miniforge3" "$("$DEVBOX" config)" "CONDA_ROOT=\"$HOME/miniforge3\""
( f0=$FAILS; . .devbox.conf
  eq "new env for environment.yaml" "$CONDA_ENV" "$HOME/.devbox/envs/p1/env"
  eq "built with conda from environment.yaml" "$ENV_SETUP" 'conda env create -p "$DEVBOX_ENV" -f environment.yaml'
  exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
# environment.yaml: its own env is the default even with base active in the shell.
proj p1b; out="$(CONDA_DEFAULT_ENV=base init)" || fail "init with base active: $out"
( f0=$FAILS; . .devbox.conf; eq "base active: still a new env" "${CONDA_ENV:-}" "$HOME/.devbox/envs/p1b/env"; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
# Without environment.yaml or deps, the active env stays the default.
mkdir -p "$T/p1c"; cd "$T/p1c" || exit 1; git init -q
out="$(CONDA_DEFAULT_ENV=base init)" || fail "init no deps: $out"
( f0=$FAILS; . .devbox.conf; eq "no deps: the active env" "${CONDA_ENV:-}" base; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))
rm -rf "$HOME/miniforge3"

# $CONDA_EXE (set by `conda init`) wins over guessing.
fake_conda "$T/elsewhere/conda"; proj p2
out="$(CONDA_EXE="$T/elsewhere/conda/bin/conda" init)" || fail "init CONDA_EXE: $out"
has "found via CONDA_EXE" "$(CONDA_EXE="$T/elsewhere/conda/bin/conda" "$DEVBOX" config)" "CONDA_ROOT=\"$T/elsewhere/conda\""
( f0=$FAILS; . .devbox.conf; eq "CONDA_EXE: new env" "${CONDA_ENV:-}" "$HOME/.devbox/envs/p2/env"; exit $((FAILS - f0)) ) || FAILS=$((FAILS + $?))

# No conda at all, but an environment.yaml: say so and how to fix it (only where no /opt conda exists).
if ! ls -d /opt/conda /opt/miniforge3 /opt/miniconda3 /opt/anaconda3 >/dev/null 2>&1; then
  proj p3; out="$(init)"
  has "no conda: says environment.yaml needs it" "$out" "The project has an environment.yaml, but no conda was found"
  has "no conda: the fix" "$out" "install Miniforge"
  has "doctor: FAIL with the fix" "$("$DEVBOX" doctor 2>&1 || true)" "conda: none found, but the project has environment.yaml"
fi
done_
