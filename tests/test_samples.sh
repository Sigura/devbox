#!/usr/bin/env bash
# devbox samples: all entries by default, random pick, reproducible seed, keep/refresh, copy mode, git exclude, guards.
. "$(dirname "$0")/lib.sh"
echo "test_samples"

mkdir -p "$T/ds" "$T/proj/inputs"
for i in $(seq -w 1 500); do touch "$T/ds/case_$i.txp"; done
mkdir "$T/ds/case dir 7"; touch "$T/ds/.hidden" "$T/ds/notes.md"
cd "$T/proj" || exit 1; git init -q
picked() { grep -v '^#' inputs/samples/ds/SAMPLES.txt; }

"$DEVBOX" samples "$T/ds:5" --samples-glob '*.txp' --samples-seed 42 >/dev/null
first="$(picked)"
eq "picks N" "$(wc -l <<<"$first")" 5
eq "symlinks" "$(find inputs/samples/ds -type l | wc -l)" 5
eq "glob filters" "$(grep -vc '\.txp$' <<<"$first")" 0

has "keeps pick" "$("$DEVBOX" samples "$T/ds:5")" "keeping 5"
"$DEVBOX" samples "$T/ds:5" --samples-glob '*.txp' --samples-seed 42 --samples-refresh >/dev/null
eq "seed reproduces" "$(picked)" "$first"

"$DEVBOX" samples "$T/ds" --samples-refresh >/dev/null
eq "no N takes all (no dotfiles)" "$(picked | wc -l)" 502
eq "no N: no seed" "$(grep -c '^# seed: -  mode: symlink' inputs/samples/ds/SAMPLES.txt)" 1
"$DEVBOX" samples "$T/ds" --samples-n 7 --samples-refresh >/dev/null
eq "--samples-n reduces" "$(picked | wc -l)" 7

"$DEVBOX" samples "$T/ds:1000" --samples-refresh >/dev/null
eq "N > total takes all (no dotfiles)" "$(picked | wc -l)" 502
[ -L "inputs/samples/ds/case dir 7" ] && ok "names with spaces" || fail "names with spaces"

"$DEVBOX" samples "$T/ds:3" --samples-refresh --samples-copy >/dev/null
eq "copy mode" "$(find inputs/samples/ds -type l | wc -l)" 0

eq "git exclude" "$(tail -1 .git/info/exclude)" "/inputs/samples/"
eq "git status clean" "$(git status --porcelain)" ""

# Anonymise hook: runs per sample with IN OUT; only OUT lands in the project; no dataset mount.
cat > "$T/anon.sh" <<'EOF'
#!/usr/bin/env bash
mkdir -p "$(dirname "$2")"; echo "anonymised $(basename "$1")" > "$2"
EOF
chmod +x "$T/anon.sh"
printf 'SAMPLES_ANONYMIZE=%q\n' "$T/anon.sh \"\$1\" \"\$2\"" > .devbox.conf
out="$("$DEVBOX" samples "$T/ds:4" --samples-glob '*.txp' --samples-refresh 2>&1)"
has "anonymised mode" "$out" "anonymized"
eq "anonymised files" "$(cat inputs/samples/ds/"$(picked | head -1)")" "anonymised $(picked | head -1)"
eq "no links into the dataset" "$(find inputs/samples/ds -type l | wc -l)" 0
cfg="$("$DEVBOX" config)"
eq "dataset not mounted" "$(grep -c "$T/ds" <<<"$(grep RO_MOUNTS <<<"$cfg")" || true)" 0
echo 'SAMPLES_ANONYMIZE=false' > .devbox.conf
out="$("$DEVBOX" samples "$T/ds:2" --samples-refresh 2>&1 || true)"
has "anonymiser failure stops" "$out" "SAMPLES_ANONYMIZE failed"
[ ! -e inputs/samples/ds ] && ok "half-made samples removed" || fail "half-made samples removed"

# A dataset inside the project (e.g. an anonymised folder) is already mounted: no extra ro mount.
mkdir -p anonymised; touch anonymised/a.txp anonymised/b.txp
printf 'SAMPLES=( %q )\n' "$T/proj/anonymised:2" > .devbox.conf
cfg="$("$DEVBOX" config)"
eq "in-project source not mounted again" "$(grep RO_MOUNTS <<<"$cfg")" "declare -a RO_MOUNTS=()"
rm .devbox.conf

mkdir -p inputs/samples/mine "$T/mine"; touch inputs/samples/mine/x "$T/mine/a"
has "refuses foreign dir" "$("$DEVBOX" samples "$T/mine" 2>&1 || true)" "refusing to overwrite"
has "bad N" "$("$DEVBOX" samples "$T/ds" --samples-n abc 2>&1 || true)" "needs a number"
has "empty match" "$("$DEVBOX" samples "$T/ds:3" --samples-glob '*.zip' --samples-refresh 2>&1 || true)" "nothing matches"
done_
