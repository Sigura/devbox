# shellcheck shell=bash
# Dataset samples in inputs/samples: links or copies, a seeded random pick, anonymised copies. Sourced by devbox.

# Fills $SAMPLES_DEST/<DIR name>/ with the top-level entries of DIR (N random ones when N is set) and writes SAMPLES.txt
# (source, seed, picked names) so the pick can be reproduced and the full run can find the dataset.
# Deterministic byte stream for shuf, so a seed reproduces the same pick (mawk's srand ignores seeds).
seeded() { openssl enc -aes-256-ctr -pass pass:"$1" -nosalt </dev/zero 2>/dev/null || yes "$1"; }

sample() {
  local spec="$1" src n="$SAMPLES_N" dest seed total p
  if [[ $spec =~ ^(.+):([0-9]+)$ ]]; then src="${BASH_REMATCH[1]}" n="${BASH_REMATCH[2]}"; else src="$spec"; fi
  src="$(readlink -f "$src")"; [ -d "$src" ] || die "samples: $src is not a directory"
  dest="$PROJECT/$SAMPLES_DEST/$(basename "$src")"

  if [ -f "$dest/SAMPLES.txt" ] && [ "$SAMPLES_REFRESH" != 1 ]; then
    echo "devbox: samples: keeping $(grep -vc '^#' "$dest/SAMPLES.txt") in ${dest#"$PROJECT"/} (--samples-refresh to re-pick)"
  else
    [ -e "$dest" ] && [ ! -f "$dest/SAMPLES.txt" ] && [ -n "$(ls -A "$dest")" ] \
      && die "samples: $dest exists and was not made by devbox; refusing to overwrite"
    local all=(); mapfile -t all < <(find "$src" -mindepth 1 -maxdepth 1 -name "$SAMPLES_GLOB" ! -name '.*' -printf '%f\n' | LC_ALL=C sort)
    total=${#all[@]}; [ "$total" -gt 0 ] || die "samples: nothing matches '$SAMPLES_GLOB' in $src"
    local picks=("${all[@]}")
    if [ -n "$n" ]; then
      seed="${SAMPLES_SEED:-$((RANDOM * 32768 + RANDOM))}"
      mapfile -t picks < <(printf '%s\n' "${all[@]}" | shuf -n "$n" --random-source=<(seeded "$seed"))
    else seed=-; fi
    local mode=symlink
    if [ -n "$SAMPLES_ANONYMIZE" ]; then mode=anonymized; elif [ "$SAMPLES_COPY" = 1 ]; then mode=copy; fi
    rm -rf "$dest"; mkdir -p "$dest"
    for p in "${picks[@]}"; do
      case "$mode" in
        # Runs on the host, outside the sandbox: Claude only ever sees what the command writes.
        anonymized) bash -c "$SAMPLES_ANONYMIZE" devbox-anonymize "$src/$p" "$dest/$p" \
                      || { rm -rf "$dest"; die "samples: SAMPLES_ANONYMIZE failed on $src/$p"; } ;;
        copy)       cp -a --reflink=auto "$src/$p" "$dest/" ;;
        symlink)    ln -s "$src/$p" "$dest/$p" ;;
      esac
    done
    { echo "# source: $src"; echo "# picked: ${#picks[@]} of $total matching '$SAMPLES_GLOB'"
      echo "# seed: $seed  mode: $mode  date: $(date -Is)"
      printf '%s\n' "${picks[@]}"; } > "$dest/SAMPLES.txt"
    echo "devbox: samples: ${#picks[@]} of $total from $src -> ${dest#"$PROJECT"/} ($mode, seed $seed$([ "$mode" = symlink ] || echo ", $(du -sh "$dest" | cut -f1)"))"
  fi

  local excl="$PROJECT/.git/info/exclude"
  if [ -d "$PROJECT/.git" ] && ! grep -qxF "/$SAMPLES_DEST/" "$excl" 2>/dev/null; then
    mkdir -p "$(dirname "$excl")"; echo "/$SAMPLES_DEST/" >> "$excl"
  fi
  # Symlinks resolve inside only if the source is mounted at the same path. Copies and anonymized
  # samples need no mount, so the dataset itself never enters the container.
  src="$(sed -n 's/^# source: //p' "$dest/SAMPLES.txt")"
  if grep -q '^# seed: .*mode: symlink' "$dest/SAMPLES.txt"; then
    [[ $src/ == "$PROJECT"/* ]] && return 0
    for m in "${RO_MOUNTS[@]}" "${RW_MOUNTS[@]}"; do [[ $src/ == "$(readlink -f "$m")"/* ]] && return 0; done
    RO_MOUNTS+=("$src")
    # The container gets it when it is made: one made without it needs remaking (up does that).
    exists && ! docker inspect -f '{{range .Mounts}}{{println .Destination}}{{end}}' "$NAME" | grep -qxF "$src" \
      && REMOUNT+=("$src")
  fi
  return 0
}
