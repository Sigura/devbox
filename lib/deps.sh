# shellcheck shell=bash
# devbox deps: what this machine and the settings need outside the image; deps install gets it. Sourced by devbox.

# "TOOL APT_PACKAGE WHAT_FOR", one line per host tool the settings use.
deps_tools() {
  echo "curl curl the voice and /po weights, devbox llm ls, devbox tg check"
  echo "git git devbox version, GIT_SIGNING=host"
  echo "python3 python3 devbox-jobs, devbox-gh, devbox-projects, the Telegram patch"
  echo "jq jq reading Claude's JSON (without it: a container per read)"
  [ "$GH_PR" != on ] || echo "gh gh GH_PR=on: pushes and PRs through the host"
}
deps_missing_apt() { local t p _; while read -r t p _; do command -v "$t" >/dev/null || echo "$p"; done < <(deps_tools); }

# deps_weight KIND MB → "NAME MISSING_BYTES TOTAL_BYTES" for the weights tg_weights picks.
deps_weight() {
  local name kind n file bytes f total=0 miss=0
  name="$(tg_weights_name "$1" "$2")"; [ -n "$name" ] || return 1
  while read -r kind n _ _ _ file _ bytes; do
    [ "$kind" = "$1" ] && [ "$n" = "$name" ] || continue
    total=$((total + bytes)); f="$TG_MODELS_HOME/$name/$file"
    [ -f "$f" ] && [ "$(stat -c %s "$f")" = "$bytes" ] || miss=$((miss + bytes))
  done < "$(tg_manifest)"
  echo "$name $miss $total"
}
deps_mb() { echo "$(( ($1 + 1048575) / 1048576 )) MB"; }
# The weights and the engine only count where tg_up would start them: a bot set up, the daemon not off.
deps_tg_on() { [ "$TG_DAEMON" != off ] && [ -f "$TG_STATE/.env" ]; }
deps_voice() { deps_tg_on && [ "$TG_VOICE" = on ]; }
deps_engine() { deps_tg_on && { [ "$TG_VOICE" = on ] || [ -n "$(tg_polish_dir || true)" ]; }; }
deps_engine_made() { [ -f "$TG_POLISH_HOME/.devbox/conda-env.sha256" ]; }
deps_card_mb() { local g; g="$(gpus_value TG_POLISH_GPUS "$TG_POLISH_GPUS")" || exit 1; tg_card_mb "$g"; }
deps_desktop() { [[ "$(docker info -f '{{.OperatingSystem}}' 2>/dev/null)" == *"Docker Desktop"* ]]; }

deps_ls() {
  local docker=1 t p why have want mb kind name miss total
  echo "${D_BOLD}devbox deps${D_OFF}: what this machine and the settings need outside the image (devbox deps install gets what is missing)"
  if docker_check; then d_ok "docker $DOCKER_V"; else docker=0; d_fail "$DOCKER_ERR"; fi
  while read -r t p why; do
    if command -v "$t" >/dev/null; then d_ok "$t ($why)"
    else d_fail "$t: missing, for $why: devbox deps install (apt package $p)"; fi
  done < <(deps_tools)
  if [ "$GH_PR" = on ] && command -v gh >/dev/null && ! gh auth status >/dev/null 2>&1; then
    d_fail "gh isn't logged in, so GH_PR=on's PR tools fail: gh auth login (or GH_PR=off)"
  fi
  if [ "$GPUS" != none ]; then
    if ! command -v nvidia-smi >/dev/null; then d_fail "GPUs: GPUS=$GPUS but no NVIDIA driver (nvidia-smi): install it, or GPUS=none"
    elif ! command -v nvidia-ctk >/dev/null && ! command -v nvidia-container-cli >/dev/null \
         && ! { [ $docker = 1 ] && { deps_desktop || docker info -f '{{json .Runtimes}}' 2>/dev/null | grep -q nvidia; }; }; then
      d_fail "GPUs: no nvidia-container-toolkit for docker: README: Requirements (or GPUS=none)"
    else d_ok "GPUs: NVIDIA driver and container toolkit"; fi
  fi
  if [ $docker = 1 ]; then
    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then d_fail "image $IMAGE: not built: devbox deps install builds it (a few minutes)"
    else
      have="$(docker image inspect -f '{{index .Config.Labels "devbox.inputs"}}' "$IMAGE")"; want="$(image_inputs)"
      if [ "$IMAGE" = "$IMAGE_REPO:latest" ] && [ -n "$have" ] && [ "$have" != "<no value>" ] && [ "$have" != "$want" ]; then
        if cache_on; then d_note "image $IMAGE: built from older files than $DEVBOX_DIR has, and the package cache keeps it: devbox up --no-cache builds it again"
        else d_fail "image $IMAGE: built from older files than $DEVBOX_DIR has: devbox deps install builds it again"; fi
      else d_ok "image $IMAGE"; fi
    fi
  fi
  d_info "Claude login: devbox doctor checks it; devbox login (or /login in devbox attach) makes one"

  if deps_voice; then
    mb="$(deps_card_mb)"
    for kind in voice polish; do
      [ "$kind" = voice ] || tg_own_polish || continue
      read -r name miss total < <(deps_weight "$kind" "$mb") || { d_fail "$kind weights: none in $(tg_manifest) for a card of $mb MB"; continue; }
      if [ "$miss" = 0 ]; then d_ok "$kind weights: $name ($(deps_mb "$total")) in $TG_MODELS_HOME"
      else d_fail "$kind weights: $name, $(deps_mb "$miss") of $(deps_mb "$total") to download into $TG_MODELS_HOME: devbox deps install"; fi
    done
  fi
  if deps_engine; then
    if deps_engine_made; then d_ok "voice and /po engine: its env in $TG_POLISH_HOME"
    else d_fail "voice and /po engine: no env in $TG_POLISH_HOME yet (3.4 GB): devbox deps install (or the Telegram container's first start)"; fi
    [ ! -f "$TG_POLISH_HOME/environment.yml" ] || cmp -s "$DEVBOX_DIR/telegram/scripts/polish/environment.yml" "$TG_POLISH_HOME/environment.yml" \
      || d_note "voice and /po engine: its env was made from an older environment.yml: rm -rf $TG_POLISH_HOME, then devbox deps install makes it again"
  fi
  if [ "$TG_DAEMON" = off ]; then d_info "Telegram: off (TG_DAEMON=off)"
  elif [ -f "$TG_STATE/.env" ]; then
    if [ ! -f "$HOME/.claude/scripts/tg-patch.sh" ]; then d_fail "Telegram: scripts not in ~/.claude: devbox tg setup"
    elif tg_behind; then d_fail "Telegram: the patch or scripts in ~/.claude are behind this checkout: devbox deps install"
    else d_ok "Telegram: plugin patched, scripts and hooks current in ~/.claude"; fi
  else
    d_info "Telegram: optional, no bot yet: devbox tg setup (asks for the bot's token and pairs your account)"
  fi
  [ "$D_RC" = 0 ] && echo "${D_OK}Everything the settings need is here.${D_OFF}"
  return "$D_RC"
}

deps_install() {
  local pkgs=() mb
  mapfile -t pkgs < <(deps_missing_apt)
  if [ ${#pkgs[@]} -gt 0 ]; then
    echo "devbox: deps: missing on this machine: ${pkgs[*]}"
    if ! command -v apt-get >/dev/null; then die "deps: no apt-get here: install ${pkgs[*]} with your package manager, then devbox deps install again"; fi
    echo "  sudo apt-get update && sudo apt-get install -y ${pkgs[*]}"
    # Without a terminal to answer, only -y runs sudo.
    if [ "$YES" = 1 ] || w_yn "Run it now?" "$([ -t 0 ] && echo Y || echo N)"; then
      { sudo apt-get update && sudo apt-get install -y "${pkgs[@]}"; } || die "deps: apt-get failed"
    else echo "devbox: deps: skipped; the rest goes on without them"; fi
  fi
  need_docker
  need_image
  if deps_voice; then
    command -v curl >/dev/null || die "deps: the weights need curl"
    mb="$(deps_card_mb)"
    tg_weights voice "$mb"
    ! tg_own_polish || tg_weights polish "$mb"
  fi
  if deps_engine && ! deps_engine_made; then
    echo "devbox: deps: the voice and /po engine's env into $TG_POLISH_HOME (3.4 GB, several minutes)"
    tg_engine_env || die "deps: the engine's env didn't install; devbox deps install tries again"
  fi
  if deps_tg_on && tg_behind; then tg_update; fi
  echo
  deps_ls
}
