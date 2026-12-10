# shellcheck shell=bash
# devbox doctor: what a first run needs, one line each, with the fix. Sourced by devbox.

# --- doctor: what a first run needs, one line each, with the fix ---------------------------------
D_RC=0
# Colours on a terminal only, and not with NO_COLOR (no-color.org): piped output stays plain text.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  D_OK=$'\e[32m' D_BAD=$'\e[1;31m' D_WARN=$'\e[33m' D_DIM=$'\e[2m' D_BOLD=$'\e[1m' D_OFF=$'\e[0m'
else
  D_OK="" D_BAD="" D_WARN="" D_DIM="" D_BOLD="" D_OFF=""
fi
d_ok()   { echo "  ${D_OK}ok${D_OFF}   $*"; }
# D_COUNT, when set, names a file each FAIL and -- line is recorded in: tg_check runs in a subshell.
D_COUNT=""
d_fail() { echo "  ${D_BAD}FAIL $*${D_OFF}"; D_RC=1; [ -z "$D_COUNT" ] || echo fail >> "$D_COUNT"; }
d_note() { echo "  ${D_WARN}--${D_OFF}   $*"; [ -z "$D_COUNT" ] || echo note >> "$D_COUNT"; }
d_info() { echo "  ${D_DIM}info${D_OFF} $*"; }
# d_issue fail|note MSG [FIX]: a known issue, and the shell command devbox doctor --fix runs for it (none:
# only reported). Recorded in the file D_ISSUES names, when set: tg_check runs in a subshell.
D_ISSUES=""
d_issue() {
  if [ "$1" = fail ]; then d_fail "$2"; else d_note "$2"; fi
  [ -z "$D_ISSUES" ] || printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$D_ISSUES"
}
d_self() { printf '%q ' "$SELF" ${SESSION:+-s "$SESSION"} "$@"; }   # d_self ARGS: devbox ARGS, as a fix runs it

# Remote VS Code reaches the containers through the host's sshd (Remote-SSH, then attach): its port,
# from sshd_config (DEVBOX_SSHD_CONFIG: tests), and whether anything listens there.
d_ssh() {
  local cfg="${DEVBOX_SSHD_CONFIG:-/etc/ssh/sshd_config}" ports p on=() host
  ports="$(cat "$cfg" "${cfg%/*}"/sshd_config.d/*.conf 2>/dev/null | awk 'tolower($1) == "port" {print $2}' | sort -un | paste -sd' ' - || true)"
  ports="${ports:-22}"
  command -v ss >/dev/null || { d_info "SSH: port ${ports// /, } in sshd_config; can't tell whether sshd listens (no ss)"; return 0; }
  for p in $ports; do [ -z "$(ss -Hltn "( sport = :$p )" 2>/dev/null)" ] || on+=("$p"); done
  host="$(hostname -f 2>/dev/null || hostname)"
  if [ ${#on[@]} -gt 0 ]; then
    d_ok "SSH for VS Code: sshd listens on port ${on[*]}: from another machine, Remote-SSH to $(id -un)@$host$([ "${on[0]}" = 22 ] || echo " -p ${on[0]}"), then Dev Containers: Attach to Running Container → $NAME (the containers have no sshd of their own)"
    # ssh HOST 'CMD' runs a non-interactive shell: no ~/.zshrc, so ~/.local/bin may be off PATH.
    # A Docker context over SSH: the laptop's Docker CLI drives this host's docker, VS Code attaches in one step.
    d_info "VS Code on another machine (one step): docker context create $(hostname -s) --docker host=ssh://$(id -un)@$host$([ "${on[0]}" = 22 ] || echo ":${on[0]}"), docker context use $(hostname -s), then Dev Containers: Attach to Running Container → $NAME (back: docker context use default)"
    d_info "terminal from another machine: ssh -t $(id -un)@$host$([ "${on[0]}" = 22 ] || echo " -p ${on[0]}") 'cd $PROJECT && $(command -v devbox 2>/dev/null || readlink -f "$0") attach'"
  else
    d_note "SSH: nothing listens on port ${ports// /, } (sshd_config): VS Code on another machine needs sshd here (Remote-SSH to this host, then Dev Containers: Attach to Running Container)"
  fi
}

# CPU, memory, and the disk Docker keeps images and devbox's volumes on.
# Docker versions: clients newer than the daemon here (a laptop's, through a docker context) stop at
# "client version X is too new. Maximum supported API version is Y". Docker 29.0-29.2 clients don't
# step down below API 1.44 (Docker 25), 29.3+ not below 1.40 (Docker 19.03): MinAPIVersion in
# moby's client/client.go, release notes 29.0.0 and 29.3.0. And docker-ce built for another release
# than this OS means Docker's apt repository was left behind by an OS upgrade, so apt never upgrades Docker.
# DEVBOX_OS_RELEASE: tests.
DOCKER_MIN_API=1.40 DOCKER_MIN_API_29_0=1.44
api_lt() { [ "$1" != "$2" ] && [ "$(printf '%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]; }
d_docker_versions() {
  local api pkg built os ctx
  api="$(docker version -f '{{.Server.APIVersion}}' 2>/dev/null || true)"
  if [ -n "$api" ] && api_lt "$api" "$DOCKER_MIN_API"; then
    d_note "docker API $api here: Docker 29 clients refuse it (e.g. a laptop's through a docker context: \"client version … is too new\"): upgrade Docker here (docs/docker-versions.md)"
  elif [ -n "$api" ] && api_lt "$api" "$DOCKER_MIN_API_29_0"; then
    d_note "docker API $api here: Docker 29.0-29.2 clients refuse it (29.3+ go down to $DOCKER_MIN_API), e.g. a laptop's through a docker context (\"client version … is too new\"): upgrade Docker here, or the laptop's to 29.3+ (docs/docker-versions.md)"
  elif [ -n "$api" ]; then
    ctx="$(hostname -s)"
    d_info "docker API $api here (a laptop's client against it: docker --context $ctx version there; docs/docker-versions.md)"
  fi
  pkg="$(dpkg-query -W -f '${Version}' docker-ce 2>/dev/null || true)"
  os="$(sed -n 's/^VERSION_CODENAME=//p' "${DEVBOX_OS_RELEASE:-/etc/os-release}" 2>/dev/null | tr -d '"' || true)"
  built="${pkg##*[-~]}"
  if [ -n "$pkg" ] && [ -n "$os" ] && [[ $pkg == *ubuntu* || $pkg == *debian* ]] && [ "$built" != "$os" ]; then
    d_note "docker-ce $pkg is built for $built, this is $os: Docker's apt repository still points at $built (an OS upgrade?), so apt never upgrades Docker: point it at $os (docs/docker-versions.md)"
  fi
}

d_resources() {
  local mt ma load root free size
  mt="$(awk '/^MemTotal:/ {printf "%.0f", $2 / 1048576}' /proc/meminfo 2>/dev/null)"
  ma="$(awk '/^MemAvailable:/ {printf "%.0f", $2 / 1048576}' /proc/meminfo 2>/dev/null)"
  load="$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"
  d_info "host: $(nproc) CPUs, load ${load:-?} (1/5/15 min), memory ${ma:-?} GiB free of ${mt:-?} GiB"
  [ "${1:-1}" = 1 ] || return 0
  root="$(docker info -f '{{.DockerRootDir}}' 2>/dev/null || true)"
  [ -d "$root" ] && read -r free size < <(df -BG --output=avail,size "$root" 2>/dev/null | awk 'NR == 2 {print $1 + 0, $2 + 0}') || return 0
  if [ "${free:-0}" -lt 20 ]; then
    d_note "disk: only $free GiB free of $size GiB where Docker keeps images and the projects' conda volumes ($root): devbox prune, docker volume ls --filter label=devbox.volume=1"
  else d_info "disk: $free GiB free of $size GiB where Docker keeps images and the projects' conda volumes ($root)"; fi
}

# What GPUS gives the project's containers, in CUDA's numbering there: docker passes only those
# GPUs, renumbered from 0 (CUDA_VISIBLE_DEVICES isn't set).
gpus_meaning() {
  local ids i n=0 out=""
  case "$GPUS" in
    none) echo "no GPU for the containers" ;;
    all) echo "every GPU; cuda:N in the containers is host GPU N" ;;
    +([0-9])) echo "the first $GPUS GPU(s), cuda:0 and up" ;;
    *) ids="${GPUS//\"/}"; ids="${ids#device=}"
       for i in ${ids//,/ }; do out+="${out:+, }host GPU $i = cuda:$n"; n=$((n + 1)); done
       echo "$out in the containers (they see only these; CUDA_VISIBLE_DEVICES isn't set)" ;;
  esac
}
# What gpus_meaning promises, in d_gpus's "cuda:N = host GPU M" form; $1: nvidia-smi's GPU lines
# (index, ..., uuid), to number GPUS given by UUID.
gpus_expected() {
  local ids i n=0 out=""
  case "$GPUS" in
    all) ids="$(awk -F', *' '{printf "%s ", $1}' <<<"$1")" ;;
    +([0-9])) ids="$(seq -s ' ' 0 $((GPUS - 1)))" ;;
    *) ids="${GPUS//\"/}"; ids="${ids#device=}"; ids="${ids//,/ }" ;;
  esac
  for i in $ids; do
    [[ $i == +([0-9]) ]] || i="$(awk -F', *' -v u="$i" '$6 == u {print $1}' <<<"$1")"
    out+="${out:+, }cuda:$n = host GPU $i"; n=$((n + 1))
  done
  echo "$out"
}
# Each GPU's load, which devbox containers have it, and for a running project container the GPUs
# it actually sees, matched to the host's by UUID.
d_gpus() {
  local q c reqs uses="" i name used total util uuid inside line
  q="$(nvidia-smi --query-gpu=index,name,memory.used,memory.total,utilization.gpu,uuid --format=csv,noheader,nounits 2>/dev/null)" || return 0
  d_info "GPUS=$GPUS: $(gpus_meaning)"
  # Containers that see /dev/nvidia* but can't open them: nvidia-smi says "Failed to initialize NVML:
  # Unknown Error". no-cgroups = true (meant for rootless Docker) makes NVIDIA's hook leave the device
  # cgroup closed for every container. And GPUs given with --gpus go when runc updates a container
  # behind the hook's back: with Docker's systemd cgroup driver a systemctl daemon-reload (apt upgrades
  # run one) is enough (NVIDIA Container Toolkit docs, troubleshooting). DEVBOX_NVIDIA_CONFIG: tests.
  local nvcfg="${DEVBOX_NVIDIA_CONFIG:-/etc/nvidia-container-runtime/config.toml}" nocg=0
  if [ "$GPUS" != none ]; then
    if grep -qE '^[[:space:]]*no-cgroups[[:space:]]*=[[:space:]]*true' "$nvcfg" 2>/dev/null \
       && [[ $(docker info -f '{{.SecurityOptions}}' 2>/dev/null) != *rootless* ]]; then
      nocg=1
      d_issue fail "GPUs: no-cgroups = true in $nvcfg (a rootless-Docker setting): no container can open its GPU (\"Failed to initialize NVML: Unknown Error\"): sudo sed -i -E 's/^([[:space:]]*no-cgroups[[:space:]]*=[[:space:]]*)true/\1false/' $nvcfg, then devbox restart" \
        "sudo sed -i -E 's/^([[:space:]]*no-cgroups[[:space:]]*=[[:space:]]*)true/\\1false/' $(printf %q "$nvcfg")$([ -z "$NAME" ] || ! running || echo " && $(d_self restart)")"
    fi
    [ "$(docker info -f '{{.CgroupDriver}}' 2>/dev/null)" != systemd ] \
      || d_note "GPUs: Docker uses the systemd cgroup driver, so a systemctl daemon-reload (apt upgrades run one) takes running containers' GPUs away: \"exec-opts\": [\"native.cgroupdriver=cgroupfs\"] at the top level of /etc/docker/daemon.json (not inside runtimes), then sudo systemctl restart docker (docs/faq.md)"
  fi
  if [ "${1:-1}" = 1 ]; then
    for c in $(docker ps --filter label=devbox=1 --format '{{.Names}}' 2>/dev/null) $(docker ps --filter label=devbox.job=1 --format '{{.Names}}' 2>/dev/null); do
      reqs="$(docker inspect -f '{{range .HostConfig.DeviceRequests}}{{.Count}}:{{join .DeviceIDs ","}} {{end}}' "$c" 2>/dev/null || true)"
      [ -n "${reqs// /}" ] && uses+="$c=$reqs"$'\n'
    done
  fi
  local lines=() users=() same=1
  while IFS=, read -r i name used total util uuid; do
    i="${i// /}" uuid="${uuid// /}"
    [[ $i == +([0-9]) ]] || continue
    lines+=("GPU $i:${name}, ${used// /} / ${total// /} MiB used, ${util// /}% busy")
    c="$(awk -v i="$i" -v u="$uuid" '{split($0, kv, "="); n = split(kv[2], r, " "); for (k = 1; k <= n; k++) {
           split(r[k], cd, ":"); m = split(cd[2], d, ",")
           if (cd[1] == "-1") hit = 1; else for (j = 1; j <= m; j++) if (d[j] == i || d[j] == u) hit = 1 }
         if (hit) printf "%s%s", (o++ ? ", " : ""), kv[1]; hit = 0}' <<<"$uses")"
    [ "$c" = "${users[0]-$c}" ] || same=0
    users+=("$c")
  done <<<"$q"
  if [ ${#lines[@]} -gt 1 ] && [ $same = 1 ] && [ -n "${users[0]}" ]; then
    for line in "${lines[@]}"; do d_info "$line"; done
    d_info "devbox on every GPU: ${users[0]}"
  else
    for i in "${!lines[@]}"; do d_info "${lines[i]}${users[i]:+; devbox: ${users[i]}}"; done
  fi
  [ "${1:-1}" = 1 ] && [ -n "$NAME" ] && running || return 0
  inside="$(docker exec "$NAME" nvidia-smi --query-gpu=index,uuid --format=csv,noheader 2>&1)" || {
    if [[ $inside == *"Failed to initialize NVML"* ]] && [ $nocg = 1 ]; then
      d_fail "GPUs: $NAME can't open its GPU (nvidia-smi: Failed to initialize NVML: Unknown Error): no-cgroups, above"
    elif [[ $inside == *"Failed to initialize NVML"* ]]; then
      d_issue fail "GPUs: $NAME lost its GPU (nvidia-smi: Failed to initialize NVML: Unknown Error; a systemctl daemon-reload with Docker's systemd cgroup driver does it): devbox restart gives it back (Claude continues); still failing after it: docker run --rm --gpus device=0 ubuntu:24.04 nvidia-smi -L shows whether any container gets a GPU (docs/faq.md)" "$(d_self restart)"
    else d_note "GPUs: nvidia-smi doesn't run in $NAME (no GPU given, or the driver isn't reachable)"; fi
    return 0; }
  line=""
  while IFS=, read -r i uuid; do
    uuid="${uuid// /}"
    line+="${line:+, }cuda:${i// /} = host GPU $(awk -F', *' -v u="$uuid" '$6 == u {print $1}' <<<"$q")"
  done <<<"$inside"
  c="$(docker exec "$NAME" printenv CUDA_VISIBLE_DEVICES 2>/dev/null || true)"
  if [ -z "$c" ] && [ "$line" = "$(gpus_expected "$q")" ]; then d_ok "GPUs: $NAME sees the ones GPUS gives (nvidia-smi in it)"
  else d_info "in $NAME: $line${c:+ (CUDA_VISIBLE_DEVICES=$c)}"; fi
}

# The project's running containers: CPU and memory now, ports, how to attach an editor, jobs.
d_project_usage() {
  local c p hp jobs
  jobs="$(docker ps --filter label=devbox.job=1 --filter label=devbox.project="$PROJECT" --format '{{.Names}}' 2>/dev/null || true)"
  for c in $(running && echo "$NAME") $jobs; do
    d_info "$(docker stats --no-stream --format '{{.Name}}: CPU {{.CPUPerc}}, memory {{.MemUsage}} ({{.MemPerc}}), {{.PIDs}} processes' "$c" 2>/dev/null || echo "$c: no stats")"
  done
  [ -z "$jobs" ] || d_info "jobs running: $(wc -l <<<"$jobs") (devbox jobs; devbox stats for GPU memory per process)"
  for p in "${PORTS[@]}"; do
    hp="${p%:*}"; hp="${hp##*:}"
    if running; then d_info "port: localhost:$hp → $NAME:${p##*:}"
    elif command -v ss >/dev/null && [ -n "$(ss -Hltn "( sport = :$hp )" 2>/dev/null)" ]; then
      d_fail "port $hp is taken on the host: devbox up can't forward it (PORTS in .devbox.conf, or stop what listens there)"
    fi
  done
  ! ghost || d_issue fail "$NAME: docker calls it running, but its processes are gone (docker exec: OCI runtime exec failed … /proc/PID/ns/…), so nothing can enter it: devbox up waits for docker to record that it stopped, or makes it again (Claude continues) (docs/faq.md)" "$(d_self up)"
  if running; then d_info "VS Code: here, or elsewhere through a docker context for this host (see SSH above) or Remote-SSH: Dev Containers: Attach to Running Container → $NAME"
  else
    # 130/137/143: stopped by a signal (devbox stop/down, a reboot), not a crash
    c="$(docker inspect -f '{{if eq .State.Status "exited"}}{{.State.ExitCode}}{{end}}' "$NAME" 2>/dev/null || true)"
    case "$c" in
      ""|0|130|137|143) d_info "$NAME is not running: devbox up" ;;
      *) d_fail "$NAME stopped on its own with exit code $c, so devbox attach/sh find no session; its last lines (devbox logs for more):"
         docker logs --tail 5 "$NAME" 2>&1 | sed 's/^/         /' ;;
    esac
  fi
}

# Telegram for this project: its bot, its topic, job notices.
d_tg_project() {
  local key; key="$(readlink -f "$PROJECT")"
  d_info "Telegram settings: TG_BOT=${TG_BOT:-(empty: the shared bot)}, TG_DAEMON=$TG_DAEMON, JOB_NOTIFY=$JOB_NOTIFY (state: ${TG_STATE/#"$HOME"/\~})"
  if grep -qsF "\"$key\"" "$TG_STATE/topics.json"; then d_ok "Telegram: this project has its topic (named $(basename "$key"))"
  else d_note "Telegram: no topic for this project yet: it opens when its Claude starts (devbox up)"; fi
  if [ "$JOB_NOTIFY" = off ]; then d_info "Telegram: job notices off (JOB_NOTIFY=off)"
  else d_info "Telegram: a finished devbox job posts its exit code, run time and last log lines to the topic (JOB_NOTIFY=off stops it)"; fi
}

# An image without the devbox.inputs label (built before doctor): built after the last commit to its files?
image_by_date() {
  local built made files=(); mapfile -t files < <(image_files)
  built="$(date -d "$(docker image inspect -f '{{.Created}}' "$IMAGE")" +%s)"
  made="$(git -C "$DEVBOX_DIR" log -1 --format=%ct -- "${files[@]}" 2>/dev/null || true)"
  if [ -z "$made" ]; then d_note "image $IMAGE: can't tell whether it matches $DEVBOX_DIR (not a git clone): devbox up builds it again"
  elif [ "$made" -gt "$built" ]; then
    d_note "image $IMAGE is older than the last change to its files ($(git -C "$DEVBOX_DIR" log -1 --format='%cs %h %s' -- "${files[@]}")): devbox up builds it again"
  else d_ok "image $IMAGE built after the last change to its files"; fi
}

# Every running devbox container and this project's, in bold on a terminal; other stopped ones only counted.
d_containers() {
  local c st proj b="$D_BOLD" r="$D_OFF" up=0 down=0 lines=""
  for c in $(every_container); do
    st="$(docker inspect -f '{{.State.Status}}{{if eq .State.Status "exited"}}({{.State.ExitCode}}){{end}}' "$c" 2>/dev/null || true)"
    proj="$(label "$c" devbox.project 2>/dev/null || true)"
    if [ "$st" = running ]; then up=$((up + 1)); else down=$((down + 1)); fi
    if [ -n "$proj" ] && [ "$proj" = "$PROJECT" ]; then
      lines+="$(printf '         %s%-11s %-32s %s%s' "$b" "$st" "$c" "${proj/#$HOME/\~}" "$r")"$'\n'
    elif [ "$st" = running ]; then
      lines+="$(printf '         %-11s %-32s %s' "$st" "$c" "${proj/#$HOME/\~}")"$'\n'
    fi
  done
  if [ $((up + down)) = 0 ]; then d_info "containers: none yet"; return 0; fi
  d_info "containers: $up running, $down stopped${NAME:+ (this project in ${b}bold${r})}$([ $down = 0 ] || echo "; devbox ls lists the stopped ones")"
  printf '%s' "$lines"
}

# CAP_ADD/MEMLOCK: shown where they matter (more than one NUMA node, or set), with what a failing check needs.
d_numa() {
  local nodes need=""
  nodes="$(compgen -G "${DEVBOX_SYS:-/sys}/devices/system/node/node[0-9]*" | wc -l)"
  [ "$nodes" -gt 1 ] || [ ${#CAP_ADD[@]} -gt 0 ] || [ -n "$MEMLOCK" ] || return 0
  d_info "NUMA and locked memory ($nodes NUMA nodes here), for Claude's container, jobs and services: SYS_NICE $([[ " ${CAP_ADD[*]} " == *" SYS_NICE "* ]] && echo on || echo off), IPC_LOCK $([[ " ${CAP_ADD[*]} " == *" IPC_LOCK "* ]] && echo on || echo off) (CAP_ADD), MEMLOCK=${MEMLOCK:-off}"
  [[ " ${CAP_ADD[*]} " == *" SYS_NICE "* ]] || need="numactl --interleave/--membind failing with \"set_mempolicy: Operation not permitted\" needs CAP_ADD=( SYS_NICE )"
  [ "$MEMLOCK" = unlimited ] || need+="${need:+; }ulimit -l 8192 (mlock of a model fails) needs MEMLOCK=unlimited"
  [ -z "$need" ] || d_info "$need in .devbox.conf; then devbox restart; a service: devbox serve stop NAME, and start it again (devbox serve NAME -- CMD) (docs/jobs.md)"
}

# The project's conda, settings, mounts, package cache and ENV_FILE. MODE: 1 with Docker, 0 without,
# fast: files only (no Docker, no network), for the count after devbox up/attach.
d_project_files() {
  local mode="$1" changed old f m set
  if ! conda_on; then d_ok "conda: none (ROLE=$ROLE: the image's python3 and uv)"
  elif [ "$mode" = 0 ]; then d_note "conda: can't tell without Docker"
  elif { [ "$mode" = fast ] && [ ! -f "$(conda_stamp)" ]; } || { [ "$mode" = 1 ] && ! conda_built; }; then
    d_note "conda: not installed yet: Claude's container installs it and the project env when it starts (devbox up; log .devbox/logs/conda-*.log)"
  elif changed="$(conda_changed | paste -sd' ' -)"; [ -n "$changed" ]; then
    d_issue note "conda env: $changed changed since the env was made, or didn't install; to update it: devbox sh -c 'devbox-conda update' (or ask Claude to run devbox-conda update)" \
      "$([ "$mode" != 1 ] || ! running || d_self sh -c 'devbox-conda update')"
  else d_ok "conda: the project's own in the docker volume $(conda_vol), env ${CONDA_ROOT/#"$HOME"/\~}/envs/$(basename "$PROJECT"), deps unchanged"; fi
  set="$(for f in "$GLOBAL_CONF" "$PROJECT/.devbox.conf"; do [ ! -f "$f" ] || printf '%q ' "$f"; done)"
  old="$(for f in "$GLOBAL_CONF" "$PROJECT/.devbox.conf"; do [ ! -f "$f" ] || sed -nE 's/^(CONDA_ROOT|CONDA_ENV|CONDA_MODE|ENV_SETUP|ENV_SETUP_FILES)=.*/\1/p' "$f"; done | sort -u | paste -sd' ' -)"
  [ -z "$old" ] || d_issue note "settings no longer used: $old (ROLE=ml gets conda now); remove them from .devbox.conf / default.conf" \
    "sed -i -E '/^(CONDA_ROOT|CONDA_ENV|CONDA_MODE|ENV_SETUP|ENV_SETUP_FILES)=/d' $set"
  [ "$mode" != 1 ] || old="$(docker volume ls -q --filter "name=^devbox-conda-$(id -un)\$"; docker volume ls -q --filter label=devbox.volume=1 --filter "label=devbox.project=$PROJECT" --filter name=^devbox-env-)"
  [ "$mode" != 1 ] || [ -z "$old" ] || d_issue note "volumes an earlier devbox's conda used, no longer needed: docker volume rm $(paste -sd' ' - <<<"$old")" \
    "docker volume rm $(paste -sd' ' - <<<"$old")"
  if on_wsl && [[ $PROJECT == /mnt/[a-z]/* ]]; then
    d_note "WSL2: $PROJECT is on a Windows drive: slow, and file modes (chmod 600) don't hold; clone into ~ instead"
  fi
  for m in "${RO_MOUNTS[@]}" "${RW_MOUNTS[@]}"; do
    [ -e "$m" ] || d_issue note "mount $m missing (RO_MOUNTS/RW_MOUNTS in .devbox.conf): devbox up starts without it, a job stops on it"
  done
  if [ -n "$PACKAGE_CACHE" ]; then
    if ! cache_on; then d_issue note "package cache $PACKAGE_CACHE missing (PACKAGE_CACHE): containers start without it, downloads aren't kept; mkdir it, then devbox restart" \
      "mkdir -p $(printf %q "$PACKAGE_CACHE")$([ "$mode" != 1 ] || ! exists || echo " && $(d_self restart)")"
    elif [ "$mode" = fast ]; then :
    elif offline 2>/dev/null; then d_note "package cache: $PACKAGE_CACHE; offline now (OFFLINE=$OFFLINE): nothing is built, installs come from the cache only; $(offline_fix)"
    else d_ok "package cache: $PACKAGE_CACHE ($(cache_writable && echo writable || echo read-only)), online (devbox cache: its contents)"; fi
  fi
  [ -z "$ENV_FILE" ] || [ -f "$ENV_FILE" ] || d_issue fail "ENV_FILE $ENV_FILE missing: devbox up stops on it"
}

# After devbox up/attach: the known issues with a fix that files show, counted; devbox doctor --fix runs them.
issues_note() {
  local n; D_ISSUES="$(mktemp)"
  d_project_files fast >/dev/null 2>&1 || true
  ! tg_wanted || tg_env_issues >/dev/null 2>&1 || true
  n="$(awk -F'\t' '$3 != ""' "$D_ISSUES" | wc -l)"; rm -f "$D_ISSUES"; D_ISSUES=""
  [ "$n" = 0 ] || echo "devbox: $n known issue$([ "$n" = 1 ] || echo s): devbox doctor --fix" >&2
}

# devbox doctor --fix [-y]: doctor, then each issue's fix, asked y/N (-y: all); the rest stay as doctor said them.
doctor_fix() {
  local rc=0 kind msg fix n=0 left=0 fails notes; local -A ran=()
  D_ISSUES="$(mktemp)" D_COUNT="$(mktemp)"
  doctor || rc=$?
  fails="$(grep -c fail "$D_COUNT" || true)" notes="$(grep -c note "$D_COUNT" || true)"
  rm -f "$D_COUNT"; D_COUNT=""
  . "$DEVBOX_DIR/wizard.sh"
  echo
  # A fix that ran clears every issue it was given for, so each of those lines is taken off its count.
  while IFS=$'\t' read -r kind msg fix <&3; do
    [ -n "$fix" ] || continue
    if [ -z "${ran[$fix]+x}" ]; then
      n=$((n + 1))
      echo "${D_BOLD}$msg${D_OFF}"; echo "  fix: $fix"
      if [ "$YES" = 1 ] || w_yn "run it?" N; then
        if (eval "$fix"); then ran[$fix]=ok; d_ok "done"; else ran[$fix]=failed; d_fail "the fix failed (output above)"; left=1; fi
      else ran[$fix]=no; fi
    fi
    if [ "${ran[$fix]}" = ok ]; then
      if [ "$kind" = fail ]; then fails=$((fails - 1)); else notes=$((notes - 1)); fi
    fi
  done 3< "$D_ISSUES"
  rm -f "$D_ISSUES"; D_ISSUES=""
  [ $n -gt 0 ] || [ $((fails + notes)) = 0 ] || echo "Nothing here that devbox doctor --fix can fix itself."
  local also=""; [ "$notes" = 0 ] || also="$notes note$([ "$notes" = 1 ] || echo s) (--) may be worth a look"
  if [ "$fails" -gt 0 ]; then echo "${D_BAD}Still to fix: $fails FAIL line$([ "$fails" = 1 ] || echo s) above${D_OFF}; each says what to do${also:+, and $also}. devbox doctor again shows what is left."
  elif [ -n "$also" ]; then echo "Nothing blocks devbox up. $also: each says what to do."
  else echo "${D_OK}Nothing left to fix.${D_OFF}"; fi
  # doctor's exit code stands (devbox doctor again tells what the fixes changed); a failed fix makes it 1.
  [ $left = 0 ] || rc=1
  return "$rc"
}

doctor() {
  local docker=1 have want owner m d n bi
  echo "${D_BOLD}devbox doctor${NAME:+ for $NAME} ($PROJECT):${D_OFF}"
  if [ -f "$HOME/.config/devbox/default.conf" ]; then d_ok "machine settings: ~/.config/devbox/default.conf"
  else d_note "no ~/.config/devbox/default.conf yet: the first devbox up asks (or devbox init)"; fi
  case "$PROJECT" in "$HOME"|/) d_note "not in a project folder ($PROJECT): cd ~/<project> and devbox doctor again for the project's checks" ;; esac
  if [ -n "$NAME" ]; then
    if [ -f "$PROJECT/.devbox.conf" ]; then d_ok "project settings: .devbox.conf"
    else d_note "no .devbox.conf yet: the first devbox up here asks (or devbox init)"; fi
  fi

  if docker_check; then
    d_ok "docker $DOCKER_V ($(if in_docker_group; then echo "you're in the docker group"; elif [ "$(id -u)" = 0 ]; then echo root; else echo "rootless or socket access"; fi))"
  else docker=0; d_fail "$DOCKER_ERR"; fi
  [ $docker = 0 ] || d_docker_versions

  if [ $docker = 1 ]; then
    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then d_note "image $IMAGE not built yet: devbox up builds it"
    else
      have="$(docker image inspect -f '{{index .Config.Labels "devbox.inputs"}}' "$IMAGE")"; want="$(image_inputs)"
      if [ "$have" = "$want" ]; then d_ok "image $IMAGE matches $DEVBOX_DIR"
      elif [ -z "$have" ] || [ "$have" = "<no value>" ]; then image_by_date
      elif cache_on; then d_note "image $IMAGE was built from other Dockerfile/scripts than $DEVBOX_DIR has now, and the package cache keeps it: devbox up --no-cache builds it again (devbox upgrade also restarts the running containers on it)"
      else d_note "image $IMAGE was built from other Dockerfile/scripts than $DEVBOX_DIR has now: devbox up builds it again (devbox upgrade also restarts the running containers on it)"; fi
    fi
    bi="$(box_image)"
    if [ "$IMAGE" != "$IMAGE_REPO:latest" ] && { [ ${#APT_PACKAGES[@]} -gt 0 ] || [ -s "$PROJECT/$EXTRA_DOCKERFILE" ]; }; then
      d_note "APT_PACKAGES/$EXTRA_DOCKERFILE are ignored: IMAGE=$IMAGE is your own (devbox leaves it alone); drop IMAGE to have devbox build them into an image FROM $IMAGE_REPO:latest"
    elif [ "$bi" != "$IMAGE" ] && [ -n "$bi" ]; then
      if docker image inspect "$bi" >/dev/null 2>&1; then d_ok "project image $bi (APT_PACKAGES/$EXTRA_DOCKERFILE on $IMAGE)"
      else d_note "project image $bi not built yet (new base, or APT_PACKAGES/$EXTRA_DOCKERFILE changed): devbox up builds it"; fi
    fi
    if [ -n "$NAME" ] && exists; then
      owner="$(label "$NAME" devbox.project)"
      if [ "$owner" != "$PROJECT" ]; then
        d_fail "container name $NAME is taken by ${owner:-a container that is not a devbox}: CONTAINER_NAME in .devbox.conf, or -s NAME"
      else
        [ "$(docker inspect -f '{{.Image}}' "$NAME")" = "$(docker image inspect -f '{{.Id}}' "$bi" 2>/dev/null)" ] \
          || d_issue note "$NAME runs an older image: devbox restart moves it to ${bi:-$IMAGE}" "$(d_self restart)"
        if behind="$(commits_behind "$NAME")" && [ "$behind" != 0 ]; then d_note "$NAME was made $behind commits ago: devbox upgrade brings everything up to date"; fi
        have="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$NAME" | sed -n 's/^DEVBOX_FIREWALL=//p')"
        [ "${have:-0}" = "$FIREWALL" ] || d_issue note "$NAME runs with FIREWALL=${have:-0}: devbox restart applies FIREWALL=$FIREWALL" "$(d_self restart)"
        have="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$NAME" | sed -n 's/^DEVBOX_CAPS=//p')|$(docker inspect -f '{{range .HostConfig.Ulimits}}{{.Name}}{{end}}' "$NAME")"
        want="$(IFS=,; echo "${CAP_ADD[*]+${CAP_ADD[*],,}}")|$([ "$MEMLOCK" != unlimited ] || echo memlock)"
        [ "$have" = "$want" ] || d_issue note "$NAME runs with other CAP_ADD/MEMLOCK than .devbox.conf has: devbox restart applies them" "$(d_self restart)"
      fi
    fi
  fi
  [ -z "$NAME" ] || d_numa

  [ $docker = 0 ] || d_containers

  # WSL2 (docs/wsl.md): Docker Engine in the distro, or Docker Desktop with fewer features.
  local desktop=0
  if on_wsl; then
    [ $docker = 1 ] && [[ "$(docker info -f '{{.OperatingSystem}}' 2>/dev/null)" == *"Docker Desktop"* ]] && desktop=1
    if [ $desktop = 1 ]; then d_note "WSL2 with Docker Desktop: devbox mount (live mounts) doesn't reach containers; edit .devbox.conf and devbox restart instead"
    elif [[ "$(findmnt -no PROPAGATION --target "$HOME" 2>/dev/null)" == *@(shared|slave)* ]]; then d_ok "WSL2: $HOME is on a shared mount (live mounts work)"
    else d_fail "WSL2: $HOME is on a private mount, so devbox up fails (live mounts): $PROPAGATION_FIX"; fi
    if [ "$FIREWALL" = 1 ] && [ $docker = 1 ] && docker image inspect "$IMAGE" >/dev/null 2>&1; then
      if docker run --rm --cap-drop ALL --cap-add NET_ADMIN --entrypoint ipset "$IMAGE" create devbox-probe hash:net >/dev/null 2>&1
      then d_ok "WSL2: the kernel has ipset (FIREWALL=1)"
      else d_fail "WSL2: the kernel has no ipset, so FIREWALL=1 stops every container: FIREWALL=proxy in ~/.config/devbox/default.conf"; fi
    fi
  fi

  # Claude login: containers don't see the host's login unless CLAUDE_HOME=host.
  if [ -n "$LLM_PROVIDER" ]; then d_info "agent: OpenCode on this machine's models (LLM_PROVIDER=$LLM_PROVIDER, default $LLM_MODEL); no Claude login needed"
  elif [ "$AGENT" = opencode ]; then d_info "agent: OpenCode (AGENT=opencode); log in with opencode auth login in devbox sh, or keys in ENV_FILE; no Claude login needed"
  elif [ -n "$ENV_FILE" ] && grep -qs '^ANTHROPIC_API_KEY=.' "$ENV_FILE"; then d_ok "Claude: ANTHROPIC_API_KEY in $ENV_FILE"
  elif [ "$CLAUDE_HOME" = host ]; then
    if [ -s "$HOME/.claude/.credentials.json" ]; then d_ok "Claude login: ~/.claude (CLAUDE_HOME=host)"
    else d_fail "Claude login: none in ~/.claude (CLAUDE_HOME=host): run claude on the host and /login"; fi
  elif grep -qs '^CLAUDE_CODE_OAUTH_TOKEN=.' "$CLAUDE_LOGIN_ENV"; then
    # The setup-token token can't load an organization's policy (401), so Claude keeps channels
    # off; and as an env var it wins over a /login made in the container, on every start.
    if [ -f "$TG_STATE/.env" ] && [ "$TG_DAEMON" != off ]; then
      d_issue fail "Claude login: the devbox login token keeps Telegram off (Channels are not currently available) and overrides /login: rm $CLAUDE_LOGIN_ENV, devbox restart, then /login in devbox attach" \
        "rm -f $(printf %q "$CLAUDE_LOGIN_ENV")$([ -z "$NAME" ] || ! exists || echo " && $(d_self restart)")"
    elif [ -s "$(claude_home)/.credentials.json" ]; then
      d_note "Claude login: token from devbox login, which overrides the /login made in the container ($(claude_home)): rm $CLAUDE_LOGIN_ENV and devbox restart to use that login"
    else d_ok "Claude login: token from devbox login ($CLAUDE_LOGIN_ENV)"; fi
  elif [ -s "$(claude_home)/.credentials.json" ]; then d_ok "Claude login: logged in inside a container ($(claude_home))"
  elif [ -s "$HOME/.claude/.credentials.json" ]; then d_ok "Claude login: devbox up copies the host's (~/.claude) into $(claude_home)"
  else d_fail "Claude login: none for containers (CLAUDE_HOME=$CLAUDE_HOME): devbox login"; fi
  # Which account each side uses (the host's can be personal, the containers' the company's): the
  # email /login recorded in .oauthAccount, nothing else (the credentials are in .credentials.json).
  local acct cfg
  for cfg in "$HOME/.claude.json" "$(claude_home)/.claude.json"; do
    acct="$(json_query '.oauthAccount.emailAddress // empty' 2>/dev/null < "$cfg" || true)"
    if [ "$cfg" = "$HOME/.claude.json" ]; then
      [ -z "$acct" ] || d_info "Claude account on the host: $acct (~/.claude.json)"
    elif [ -n "$acct" ]; then d_info "Claude account in containers: $acct ($cfg)"
    else d_info "Claude account in containers: no /login account in $cfg"; fi
  done

  llm_doctor
  if [ "$TG_DAEMON" = off ]; then d_note "Telegram: off (TG_DAEMON=off)"
  elif [ -f "$TG_STATE/.env" ] || [ -n "$TG_BOT" ]; then
    local tgout; tgout="$(tg_check)" || D_RC=1
    sed 's/^/  /' <<<"$tgout"
    # Telegram rides on claude --channels, which Claude Code can refuse for the account; once
    # tg_check has seen it refused, its note says what to do.
    if [ "$AGENT" != opencode ] && [[ $tgout != *"channels blocked by your organization's policy"* ]]; then
      d_info "Telegram: if Claude says \"Channels are not currently available\", try on the host: claude --channels plugin:telegram@claude-plugins-official."
      d_info "  Refused there too: a claude.ai Team/Enterprise Owner enables Organization settings → Claude Code → Channels."
    fi
  else
    d_note "Telegram: not set up (optional). In @BotFather: /newbot, copy the token, turn on topics (Bot Settings → Threaded Mode);"
    d_note "  then devbox tg setup (token, pairing your account, hooks). Each project then gets its own topic"
    d_note "  (/restart, /new, /resume there). TG_BOT=NAME in .devbox.conf: a bot of its own for a project"
  fi

  if [ "$(jobmcp_mode)" = off ]; then d_info "devbox-jobs: off (JOB_MCP=$JOB_MCP): Claude has no tools for devbox jobs"
  elif ! command -v python3 >/dev/null; then d_note "devbox-jobs: needs python3 on the host, so Claude has no tools for devbox jobs: install it, or JOB_MCP=off"
  elif jobmcp_running "$NAME"; then d_ok "devbox-jobs: running for $NAME, JOB_MCP=$(jobmcp_mode) (log: .devbox/logs/jobs-mcp.log)"
  else d_note "devbox-jobs: not running for $NAME: devbox up starts it"; fi
  if [ "$GH_PR" = on ]; then
    if ! command -v gh >/dev/null || ! command -v python3 >/dev/null; then d_note "devbox-gh: GH_PR=on needs gh and python3 on the host, so the containers have no PR tools: install them, or GH_PR=off"
    elif ! gh auth status >/dev/null 2>&1; then d_note "devbox-gh: gh isn't logged in on the host, so the PR tools fail: gh auth login, or GH_PR=off"
    elif ! gh_origin | grep -q 'github\.com'; then d_note "devbox-gh: the project's origin isn't on GitHub, so its tools refuse"
    elif gh_running "$NAME"; then d_ok "devbox-gh: running for $NAME, pushes to $GH_PUSH_BRANCHES (log: .devbox/logs/gh.log)"
    else d_note "devbox-gh: not running for $NAME: devbox up starts it"; fi
  fi
  if [ "$PROJECTS_MCP" = on ] && ! projmcp_on; then d_info "devbox-projects: off here: PROJECTS_MCP=on, but PROJECTS_MCP_PROJECTS doesn't list $PROJECT"
  elif [ "$PROJECTS_MCP" = on ]; then
    if projects_running "$NAME"; then d_ok "devbox-projects: running for $NAME, PROJECTS_MCP=on: Claude starts, restarts and stops the projects in $PROJECTS_ROOT (log: ~/.devbox/projects/$NAME.log)"
    else d_note "devbox-projects: not running for $NAME (PROJECTS_MCP=on): devbox up starts it"; fi
  fi
  if tg_wanted; then
    if projects_running "$TG_NAME"; then d_ok "devbox-projects: running for $TG_NAME: /projects and /devbox NAME for the admin (${TG_ADMIN:-the first paired account})"
    else d_note "devbox-projects: not running for $TG_NAME, so /projects and /devbox fail: devbox tg up starts it"; fi
  fi

  case "$FIREWALL" in
    0)     if bypass; then d_note "network: FIREWALL=0 and Claude never asks: it can send anything it reads anywhere. devbox up --network ip limits egress to the allowlist"
           else d_note "network: FIREWALL=0, egress open; Claude runs with ${CLAUDE_ARGS:-default permissions}"; fi ;;
    1)     d_ok "network: FIREWALL=1, IP allowlist (allowlist.txt${ALLOW_DOMAINS:+ + ALLOW_DOMAINS}), resolved at container start" ;;
    proxy) if [ $docker = 1 ] && proxy_running; then d_ok "network: FIREWALL=proxy, $PROXY_NAME running (devbox net denied: what it refused)"
           else d_note "network: FIREWALL=proxy, $PROXY_NAME not running: devbox up starts it"; fi ;;
  esac
  if [ "$FIREWALL" != 0 ]; then
    for d in $ALLOW_DOMAINS; do
      [ "$FIREWALL" = proxy ] && [[ $d == .* ]] && continue   # a suffix for the proxy, not a host
      timeout 5 getent hosts "${d#.}" >/dev/null 2>&1 || d_note "ALLOW_DOMAINS: ${d#.} doesn't resolve here (a typo?)"
    done
  fi

  d_ssh
  local df dt dr; while read -r df dt dr; do
    if [ -f "$HOME/$dr" ] && grep -qsIE "$SECRET_RE" "$HOME/$dr"; then
      d_note "DOTFILES: $df sources ~/$dr, which seems to set a secret, so it stays out: the shell in the container fails there (move the secret to ENV_FILE)"
    else d_info "DOTFILES: $df sources ~/$dt: mounted read-only too"; fi
  done < <(dotfile_unmounted)
  d_resources "$docker"

  [ -n "$NAME" ] || { d_gpus "$docker"; [ $D_RC = 0 ] && echo "${D_OK}Machine checks pass${D_OFF}; run devbox doctor in a project for the rest."; return $D_RC; }
  { [ -f "$TG_STATE/.env" ] && [ "$TG_DAEMON" != off ]; } && d_tg_project
  d_project_files "$docker"
  if [ "$GPUS" != none ]; then
    if gpu_broken; then
      d_note "GPUs: $(gpu_mismatch "so containers start without GPUs")"
    elif ! n="$(nvidia-smi -L 2>/dev/null | grep -c '^GPU')"; then d_fail "GPUs: GPUS=$GPUS but nvidia-smi finds none: GPUS=none in ~/.config/devbox/default.conf (this machine) or .devbox.conf, or install the driver"
    elif [ $docker = 1 ] && [ $desktop = 0 ] && ! command -v nvidia-ctk >/dev/null && ! command -v nvidia-container-cli >/dev/null \
         && ! docker info -f '{{json .Runtimes}}' 2>/dev/null | grep -q nvidia; then
      d_fail "GPUs: $n, but no nvidia-container-toolkit for docker (README: Requirements)"
    else d_ok "GPUs: $n (GPUS=$GPUS)"; d_gpus "$docker"; fi
    if on_wsl; then d_note "WSL2 GPUs: CUDA works; EGL rendering and NVENC (NVIDIA_CAPS graphics, video) may not, and devbox stats can't map GPU memory to containers"; fi
  fi

  [ $docker = 0 ] || d_project_usage

  if [ $D_RC = 0 ]; then echo "${D_OK}Nothing blocks devbox up.${D_OFF}"
  else echo "${D_BAD}Fix the FAIL lines${D_OFF}, then run devbox doctor again (why each happens: docs/faq.md)."; fi
  return $D_RC
}
