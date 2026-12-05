# shellcheck shell=bash
# VS Code / Cursor extensions for the containers, sourced by `devbox`. The list (IDE_EXTENSIONS plus
# the project's .vscode/extensions.json) goes into the container's devcontainer.metadata label, so
# VS Code installs it on attach, and to devbox-ide-sync (ide-sync.sh), which installs whatever is
# still missing into any VS Code or Cursor server in the container. Servers and extensions live on
# per-user volumes, so each extension is installed once per machine, not per container or restart.

IDE_ID_RE='^[a-z0-9][a-z0-9-]*\.[a-z0-9][a-z0-9.-]*$'

# Extension IDs from any list a developer can share: `code --list-extensions [--show-versions]`
# output, `code --install-extension X` lines, .vscode/extensions.json (recommendations), a VS Code
# profile export (.code-profile). → unique lower-case IDs, versions dropped.
ide_ids() {
  local f line
  for f in "$@"; do
    [ -f "$f" ] || continue
    if grep -q '"recommendations"' "$f"; then
      tr -d '\n' < "$f" | grep -oE '"recommendations"[[:space:]]*:[[:space:]]*\[[^]]*\]' \
        | grep -oE '"[^"]+"' | tail -n +2 | tr -d '"'
    elif grep -q 'identifier' "$f"; then   # profile: {"identifier":{"id":"pub.name"}}, often as an escaped string
      grep -oE 'id\\?"[[:space:]]*:[[:space:]]*\\?"[A-Za-z0-9][A-Za-z0-9.-]*' "$f" | grep -oE '[A-Za-z0-9][A-Za-z0-9.-]*$'
    else
      while IFS= read -r line; do
        line="${line%%#*}"; line="${line//--install-extension/}"; line="${line/#*code /}"; line="${line/#*cursor /}"
        read -r line _ <<<"$line"; printf '%s\n' "${line%%@*}"
      done < "$f"
    fi
  done | tr 'A-Z' 'a-z' | grep -E "$IDE_ID_RE" | awk '!seen[$0]++' || true
}

# Extensions that belong to the IDE on your machine, not in the container: remote tooling, Docker,
# themes, icons and keymaps (VS Code keeps those local anyway), exporters.
ide_local() {
  case "$1" in
    ms-vscode-remote.*|ms-vscode.remote-*|anysphere.remote-*|ms-azuretools.vscode-docker|ms-azuretools.vscode-containers) return 0 ;;
    *theme*|*icons*|*keymap*|aslamanver.vsc-export|shan.code-settings-sync) return 0 ;;
  esac
  return 1
}

# What an extension is for: python jupyter cpp js java dart dotnet powershell unity general, or empty.
ide_lang() {
  case "$1" in
    ms-python.*|*isort*|*black-formatter*|*pylint*|*flake8*|*mypy*|charliermarsh.ruff|*autodocstring*) echo python ;;
    ms-toolsai.*) echo jupyter ;;
    ms-vscode.cpptools*|ms-vscode.cmake-tools|ms-vscode.cpp-devtools|twxs.cmake|*cpp*|*doxdocgen*|*clangd*|nvidia.nsight*) echo cpp ;;
    dbaeumer.vscode-eslint|*prettier*|*standardjs*|*typescript*|*javascript*|*jsx*|flowtype.*) echo js ;;
    redhat.java|vscjava.*) echo java ;;
    dart-code.*) echo dart ;;
    ms-dotnettools.*) echo dotnet ;;
    ms-vscode.powershell) echo powershell ;;
    *unity*) echo unity ;;
    *gitlens*|*githistory*|*git-graph*|*logfilehighlighter*|*csv*|*json*|*yaml*|*pdf*|*markdown*|*editorconfig*|*todo*|*spell*|*intellicode*|*shellcheck*|*dotenv*) echo general ;;
  esac
}

# Languages the project uses, from its tracked files → one per line (always "general").
ide_project_langs() {
  echo general
  { git -C "$PROJECT" ls-files 2>/dev/null || (cd "$PROJECT" && find . -maxdepth 3 -type f); } \
    | awk -F/ '{print $NF}' | awk '
      /\.py$|^requirements.*\.txt$|^pyproject\.toml$|^environment\.ya?ml$/ {print "python"}
      /\.ipynb$/                          {print "jupyter"; print "python"}
      /\.(c|cc|cpp|cxx|h|hpp|cu|cuh)$|^CMakeLists\.txt$/ {print "cpp"}
      /\.(js|jsx|ts|tsx|mjs|cjs)$|^package\.json$/ {print "js"}
      /\.(java|kt|gradle)$|^pom\.xml$/    {print "java"}
      /\.dart$|^pubspec\.yaml$/           {print "dart"}
      /\.(cs|csproj|sln)$/                {print "dotnet"}
      /\.ps1$/                            {print "powershell"}
      /\.(unity|prefab|asset)$/           {print "unity"}' | sort -u
}

# The project's own recommendations (.vscode/extensions.json, committed by the team).
ide_project_recs() { ide_ids "$PROJECT/.vscode/extensions.json"; }

# IDE_EXTENSIONS + the project's recommendations, without local-only ones → one per line.
ide_wanted() {
  local id
  # shellcheck disable=SC2086  # space-separated list
  { printf '%s\n' $IDE_EXTENSIONS; ide_project_recs; } | tr 'A-Z' 'a-z' | grep -E "$IDE_ID_RE" | awk '!seen[$0]++' \
    | while read -r id; do ide_local "$id" || echo "$id"; done
}

# devcontainer.metadata for VS Code's attach: run as you, install the extensions, point Python at
# the container's conda env, and run devbox-ide-sync after each attach (Cursor and leftovers).
# Dev Containers writes "settings" into the shared volume's data/Machine/settings.json on attach.
# IDE_AGENT=on with APPROVALS allowing: VS Code chat runs tools without asking, like the agent in tmux
# (VS Code has no setting that refuses, so deny asks there). Otherwise false, spelled out: the file is
# shared, and another container's true must not carry over.
ide_metadata() {
  local ids py="" ext set=()
  ids="$(ide_wanted | sed 's/.*/"&"/' | paste -sd, -)"
  ! conda_on || py="$(conda_env)/bin/python"
  py="${py//\\/\\\\}"; py="${py//\"/\\\"}"
  ext="\"extensions\":[$ids]"
  [ -z "$py" ] || set+=("\"python.defaultInterpreterPath\":\"$py\"")
  [ "$IDE_AGENT" != on ] || set+=("\"chat.tools.global.autoApprove\":$([ "$(approvals)" = allow ] && echo true || echo false)")
  [ ${#set[@]} -eq 0 ] || ext+=",\"settings\":{$(IFS=,; echo "${set[*]}")}"
  printf '[{"remoteUser":"%s","customizations":{"vscode":{%s}},"postAttachCommand":"devbox-ide-sync"}]' "$(id -un)" "$ext"
}

# Menu: which of your VS Code / Cursor extensions this project's containers get. Marked (*) are the
# ones for the project's languages plus general tools; Enter takes those. → IDs, space-separated.
# `w_ide project` takes the marked ones and `w_ide all` all of them without asking.
w_ide() {
  local mode="${1:-ask}" cli ids=() id langs marked=() items=() i a picks=() recs
  for cli in ${DEVBOX_IDE_CLIS-code cursor}; do
    command -v "$cli" >/dev/null || continue
    mapfile -t -O "${#ids[@]}" ids < <("$cli" --list-extensions 2>/dev/null | tr 'A-Z' 'a-z')
  done
  recs="$(ide_project_recs | paste -sd' ' -)"
  [ ${#ids[@]} -gt 0 ] || { [ -z "$recs" ] || w_note "VS Code / Cursor will get the project's .vscode/extensions.json: $recs"; return 0; }
  langs=" $(ide_project_langs | paste -sd' ' -) "
  mapfile -t ids < <(printf '%s\n' "${ids[@]}" | awk '!seen[$0]++')
  for id in "${ids[@]}"; do
    ide_local "$id" && continue
    [[ " $recs " == *" $id "* ]] && continue
    if [[ $langs == *" $(ide_lang "$id") "* ]]; then marked+=("$id"); else items+=("$id"); fi
  done
  items=("${marked[@]}" "${items[@]}")
  [ ${#items[@]} -gt 0 ] || return 0
  case "$mode" in
    project) printf '%s' "${marked[*]}"; return 0 ;;
    all)     printf '%s' "${items[*]}"; return 0 ;;
  esac
  w_say "Extensions for VS Code / Cursor in the container (installed once per machine)"
  [ -z "$recs" ] || w_note "always: the project's .vscode/extensions.json ($recs)"
  w_note "from your editor, without remote tools, Docker and themes; * = for this project's languages ($(echo $langs))"
  for i in "${!items[@]}"; do printf '    %d) %s%s\n' "$((i + 1))" "${items[$i]}" "$([ "$i" -lt ${#marked[@]} ] && echo ' *')" >&2; done
  read -r -p "  numbers (e.g. 1 3), all, none, or Enter for the * ones: " a || a=""
  case "$a" in
    "")   picks=("${marked[@]}") ;;
    all)  picks=("${items[@]}") ;;
    none) ;;
    *)    for i in ${a//,/ }; do
            [[ $i =~ ^[0-9]+$ ]] && [ "$i" -ge 1 ] && [ "$i" -le ${#items[@]} ] && picks+=("${items[$((i - 1))]}")
          done ;;
  esac
  printf '%s' "${picks[*]}"
}
