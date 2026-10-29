#!/usr/bin/env bash
# devbox samples: random pick, reproducible seed, keep/refresh, copy mode, git exclude, guards.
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

"$DEVBOX" samples "$T/ds:1000" --samples-refresh >/dev/null
eq "N > total takes all (no dotfiles)" "$(picked | wc -l)" 502
[ -L "inputs/samples/ds/case dir 7" ] && ok "names with spaces" || fail "names with spaces"

"$DEVBOX" samples "$T/ds:3" --samples-refresh --samples-copy >/dev/null
eq "copy mode" "$(find inputs/samples/ds -type l | wc -l)" 0

eq "git exclude" "$(tail -1 .git/info/exclude)" "/inputs/samples/"
eq "git status clean" "$(git status --porcelain)" ""

mkdir -p inputs/samples/mine "$T/mine"; touch inputs/samples/mine/x "$T/mine/a"
has "refuses foreign dir" "$("$DEVBOX" samples "$T/mine" 2>&1 || true)" "refusing to overwrite"
has "bad N" "$("$DEVBOX" samples "$T/ds" --samples-n abc 2>&1 || true)" "needs a number"
has "empty match" "$("$DEVBOX" samples "$T/ds:3" --samples-glob '*.zip' --samples-refresh 2>&1 || true)" "nothing matches"
done_
