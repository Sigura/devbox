#!/usr/bin/env bash
# VS Code / Cursor extensions: reading shared lists, the menu on a real `code --list-extensions`,
# devbox ide list/import, the container label and env, and devbox-ide-sync against fake servers.
. "$(dirname "$0")/lib.sh"
echo "test_ide"

mkdir -p "$T/bin" "$T/proj/.vscode" "$T/proj/nb"; cd "$T/proj" || exit 1; git init -q
touch build.py nb/eda.ipynb run.sh; git add -A
# A real developer's `code --list-extensions`: Python, but also C++, Java, Dart, Unity, JS, remote tools.
cat > "$T/mine.txt" <<'LIST'
aslamanver.vsc-export
chenxsan.vscode-standardjs
cschlosser.doxdocgen
dart-code.dart-code
dart-code.flutter
dbaeumer.vscode-eslint
donjayamanne.githistory
eamodio.gitlens
eg2.js-is-jsx
emilast.logfilehighlighter
esbenp.prettier-vscode
flowtype.flow-for-vscode
janisdd.vscode-edit-csv
jeff-hykin.better-cpp-syntax
mohsen1.prettify-json
ms-azuretools.vscode-containers
ms-azuretools.vscode-docker
ms-dotnettools.csharp
ms-dotnettools.vscode-dotnet-runtime
ms-python.debugpy
ms-python.isort
ms-python.python
ms-python.vscode-pylance
ms-python.vscode-python-envs
ms-toolsai.jupyter
ms-toolsai.jupyter-keymap
ms-toolsai.jupyter-renderers
ms-toolsai.vscode-jupyter-cell-tags
ms-toolsai.vscode-jupyter-slideshow
ms-vscode-remote.remote-containers
ms-vscode-remote.remote-ssh
ms-vscode-remote.remote-ssh-edit
ms-vscode.cmake-tools
ms-vscode.cpp-devtools
ms-vscode.cpptools
ms-vscode.cpptools-extension-pack
ms-vscode.cpptools-themes
ms-vscode.powershell
ms-vscode.remote-explorer
ms-vscode.typescript-javascript-grammar
ms-vscode.vscode-typescript-next
numso.prettier-standard-vscode
redhat.java
svipas.prettier-plus
tobiah.unity-tools
tomoki1207.pdf
twentychung.jsx
twxs.cmake
typescriptteam.native-preview
ue.alphabetical-sorter
unity.unity-debug
visualstudioexptteam.intellicode-api-usage-examples
visualstudioexptteam.vscodeintellicode
vscjava.vscode-gradle
vscjava.vscode-java-debug
vscjava.vscode-java-dependency
vscjava.vscode-java-pack
vscjava.vscode-java-test
vscjava.vscode-maven
xabikos.javascriptsnippets
LIST
ids() { bash -c '. "$1/ide.sh"; shift; ide_ids "$@"' _ "$ROOT" "$@" | paste -sd' ' -; }

# --- reading what developers share
eq "plain list" "$(ids "$T/mine.txt" | wc -w)" 60
printf 'ms-python.python@2026.1.0\nMS-Toolsai.Jupyter@1.2.3\n' > "$T/versions.txt"
eq "--show-versions output" "$(ids "$T/versions.txt")" "ms-python.python ms-toolsai.jupyter"
printf '# team setup\ncode --install-extension eamodio.gitlens\ncursor --install-extension ms-python.python  # py\n\n' > "$T/install.sh"
eq "install commands" "$(ids "$T/install.sh")" "eamodio.gitlens ms-python.python"
cat > .vscode/extensions.json <<'JSON'
{
  // team picks
  "recommendations": [
    "ms-python.python",
    "charliermarsh.ruff"
  ],
  "unwantedRecommendations": ["ms-vscode.cpptools"]
}
JSON
eq "extensions.json (comments, unwanted ignored)" "$(ids .vscode/extensions.json)" "ms-python.python charliermarsh.ruff"
printf '{"name":"ML","extensions":"[{\\"identifier\\":{\\"id\\":\\"ms-toolsai.jupyter\\",\\"uuid\\":\\"6c2f1801-1e7f-45b2-9b5c-7782f1e076e8\\"},\\"displayName\\":\\"Jupyter\\"},{\\"identifier\\":{\\"id\\":\\"eamodio.gitlens\\"}}]"}\n' > "$T/ml.code-profile"
eq "VS Code profile export" "$(ids "$T/ml.code-profile")" "ms-toolsai.jupyter eamodio.gitlens"

# --- the menu on that list, for a Python + notebooks project
printf '#!/usr/bin/env bash\n[ "$1" = --list-extensions ] && cat %q\n' "$T/mine.txt" > "$T/bin/code"; chmod +x "$T/bin/code"
export PATH="$T/bin:$PATH"
printf 'GPUS=none\nFIREWALL=0\n' > .devbox.conf
menu="$(printf '\n' | "$DEVBOX" ide import code 2>&1)"
. ./.devbox.conf
want="ms-python.debugpy ms-python.isort ms-python.vscode-pylance ms-python.vscode-python-envs ms-toolsai.jupyter ms-toolsai.jupyter-renderers ms-toolsai.vscode-jupyter-cell-tags ms-toolsai.vscode-jupyter-slideshow donjayamanne.githistory eamodio.gitlens emilast.logfilehighlighter janisdd.vscode-edit-csv mohsen1.prettify-json tomoki1207.pdf visualstudioexptteam.intellicode-api-usage-examples visualstudioexptteam.vscodeintellicode"
eq "Enter: project languages + general tools (its own recommendations apart)" "$(tr ' ' '\n' <<<"$IDE_EXTENSIONS" | sort | paste -sd' ')" "$(tr ' ' '\n' <<<"$want" | sort | paste -sd' ')"
for x in ms-vscode-remote.remote-ssh ms-azuretools.vscode-docker ms-vscode.cpptools-themes ms-toolsai.jupyter-keymap aslamanver.vsc-export; do
  eq "local-only not offered: $x" "$(grep -c " $x\$" <<<"$menu" || true)" 0
done
has "other languages offered, not marked" "$menu" "redhat.java"
eq "other languages not marked" "$(grep -c 'redhat.java \*' <<<"$menu" || true)" 0
eq "project's own recommendations not repeated" "$(grep -c ') charliermarsh.ruff' <<<"$menu" || true)" 0
has "says what * means" "$menu" "jupyter python"
printf 'none\n' | "$DEVBOX" ide import code >/dev/null 2>&1; . ./.devbox.conf
eq "none adds nothing" "$(wc -w <<<"$IDE_EXTENSIONS")" 16

# --- a shared team file goes in as is (minus local-only), once
printf 'GPUS=none\nFIREWALL=0\nIDE_EXTENSIONS="eamodio.gitlens"\n' > .devbox.conf
"$DEVBOX" ide import "$T/install.sh" >/dev/null; "$DEVBOX" ide import "$T/install.sh" >/dev/null; . ./.devbox.conf
eq "import file, no duplicates" "$IDE_EXTENSIONS" "eamodio.gitlens ms-python.python"
has "other settings kept" "$(cat .devbox.conf)" "FIREWALL=0"
eq "ide list: settings + extensions.json" "$("$DEVBOX" ide list | paste -sd' ')" "eamodio.gitlens ms-python.python charliermarsh.ruff"

# --- the container: label for VS Code, env for devbox-ide-sync, Cursor's server on a volume
export STUB_LOG="$T/docker.log"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "docker $*" >> "$STUB_LOG"\ncase "$1 ${2:-}" in "image inspect") exit 0 ;; "inspect "*) exit 1 ;; esac\nexit 0\n' > "$T/bin/docker"; chmod +x "$T/bin/docker"
"$DEVBOX" up >/dev/null 2>&1 || fail "up"
run="$(grep -- '--name proj ' "$STUB_LOG")"
has "env for the sync" "$run" "DEVBOX_IDE_EXTENSIONS=eamodio.gitlens ms-python.python charliermarsh.ruff "
has "Cursor server on a volume" "$run" "-v devbox-cursor-$(id -un):$HOME/.cursor-server"
label="$(grep -o 'devcontainer.metadata=.*\]' <<<"$run" | sed 's/^devcontainer.metadata=//; s/\] -.*$/]/')"
meta="$(python3 -c 'import json,sys; m=json.loads(sys.argv[1])[0]; v=m["customizations"]["vscode"]; print(m["remoteUser"], " ".join(v["extensions"]), v["settings"]["python.defaultInterpreterPath"], m["postAttachCommand"])' "$label" 2>&1)"
eq "label: valid JSON with user, extensions, interpreter, sync" "$meta" "$(id -un) eamodio.gitlens ms-python.python charliermarsh.ruff $HOME/.devbox/conda/envs/proj/bin/python devbox-ide-sync"
has "IDE_AGENT on by default" "$run" "DEVBOX_IDE_AGENT=on "

# --- IDE_AGENT: VS Code chat approves tools when APPROVALS allows (FIREWALL=0: auto asks)
auto_approve() {
  : > "$STUB_LOG"; printf 'GPUS=none\nFIREWALL=0\n%s\n' "$1" > .devbox.conf
  "$DEVBOX" up >/dev/null 2>&1 || fail "up $1"
  grep -- '--name proj ' "$STUB_LOG" | grep -o 'devcontainer.metadata=.*\]' | sed 's/^devcontainer.metadata=//; s/\] -.*$/]/' \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["customizations"]["vscode"].get("settings", {}).get("chat.tools.global.autoApprove", "unset"))'
}
eq "IDE_AGENT, APPROVALS=allow: auto-approve" "$(auto_approve APPROVALS=allow)" True
eq "IDE_AGENT, APPROVALS=auto behind the firewall: auto-approve" "$(auto_approve 'FIREWALL=1')" True
eq "IDE_AGENT, APPROVALS=auto with FIREWALL=0: asks" "$(auto_approve APPROVALS=auto)" False
eq "IDE_AGENT, APPROVALS=ask: asks" "$(auto_approve APPROVALS=ask)" False
eq "IDE_AGENT, APPROVALS=deny: asks (VS Code can't refuse)" "$(auto_approve APPROVALS=deny)" False
eq "IDE_AGENT=off: no approval setting" "$(auto_approve $'IDE_AGENT=off\nAPPROVALS=allow')" unset
has "IDE_AGENT=off reaches the container" "$(cat "$STUB_LOG")" "DEVBOX_IDE_AGENT=off "
has "IDE_AGENT=bad refused" "$(printf 'GPUS=none\nIDE_AGENT=yes\n' > .devbox.conf; "$DEVBOX" up 2>&1)" "IDE_AGENT must be on or off"

# --- devbox-ide-agent: the files VS Code chat reads, in a fresh home
a="$T/agent"; mkdir -p "$a/.vscode-server/data/User"
printf '# devbox rules\n- be careful\n' > "$T/rules.md"
printf '{"servers": {"mine": {"type": "stdio", "command": "x"}}, "inputs": [{"id": "k"}]}\n' > "$a/.vscode-server/data/User/mcp.json"
agent() { HOME="$a" DEVBOX_IDE_RULES="$T/rules.md" DEVBOX_GH_SOCK=/s/gh bash "$ROOT/ide-agent.sh" "$@"; }
DEVBOX_IDE_AGENT=on agent || fail "ide-agent"
eq "rules: frontmatter for every file, then the rules" "$(cat "$a/.copilot/instructions/devbox.instructions.md")" $'---\napplyTo: "**"\n---\n# devbox rules\n- be careful'
eq "Copilot runtime: the three servers, socket from the env" \
  "$(jq -c '.mcpServers["devbox-jobs"]' "$a/.copilot/mcp-config.json")" \
  '{"type":"local","command":"devbox-gh-mcp","args":["bridge","--name","devbox-jobs","--env","DEVBOX_JOBS_SOCK"],"tools":["*"]}'
vsj="$a/.vscode-server/data/User/mcp.json"
eq "VS Code: devbox's servers as stdio, no socket path" "$(jq -c '.servers["devbox-gh"]' "$vsj")" \
  '{"type":"stdio","command":"devbox-gh-mcp","args":["bridge","--name","devbox-gh","--env","DEVBOX_GH_SOCK"]}'
eq "VS Code: foreign server and inputs kept" "$(jq -c '[.servers.mine.command, .inputs[0].id, (.servers | keys)]' "$vsj")" \
  '["x","k",["devbox-gh","devbox-jobs","devbox-projects","mine"]]'
cp "$vsj" "$T/before.json"; DEVBOX_IDE_AGENT=on agent
eq "a second start leaves the shared file as it is" "$(cmp -s "$T/before.json" "$vsj"; echo $?)" 0
DEVBOX_IDE_AGENT=on agent --note "- conda failed"
eq "--note appends to the rules" "$(tail -1 "$a/.copilot/instructions/devbox.instructions.md")" "- conda failed"
printf '// mine\n{}\n' > "$vsj"
has "JSONC mcp.json: left alone, said" "$(DEVBOX_IDE_AGENT=on agent 2>&1; echo "rc=$?")" "isn't plain JSON (comments?), left alone"
eq "JSONC mcp.json: unchanged" "$(cat "$vsj")" $'// mine\n{}'
rm -rf "$a"; mkdir -p "$a"
# Unset for real: a devbox container with IDE_AGENT=on exports it.
DEVBOX_IDE_AGENT=off agent; (unset DEVBOX_IDE_AGENT; agent)
eq "IDE_AGENT=off (or unset) writes nothing" "$(find "$a" -mindepth 1 | wc -l)" 0

# --- devbox-ide-sync against fake VS Code and Cursor servers
h="$T/sync"; vs="$h/.vscode-server/bin/abc123/bin"; cu="$h/.cursor-server/cli/servers/Stable-x/server/bin"; mkdir -p "$vs" "$cu"
for s in "$vs/code-server" "$cu/cursor-server"; do
  printf '#!/usr/bin/env bash\ncase "$1" in\n  --list-extensions) echo MS-Python.python ;;\n  --install-extension) [ "$2" = ms-python.vscode-pylance ] && [[ $0 == *cursor* ]] && exit 1; echo "$0 $2" >> %q ;;\nesac\n' "$h/installs" > "$s"
  chmod +x "$s"; touch -d '-5 min' "$s"
done
# shellcheck disable=SC2120  # --watch is passed inside the timeout below
sync() { HOME="$h" DEVBOX_IDE_EXTENSIONS="ms-python.python eamodio.gitlens ms-python.vscode-pylance" bash "$ROOT/ide-sync.sh" "$@"; }
sync
eq "installs only what's missing, in both IDEs" "$(sed "s#$h/##" "$h/installs" | sort | paste -sd' ')" \
  ".cursor-server/cli/servers/Stable-x/server/bin/cursor-server eamodio.gitlens .vscode-server/bin/abc123/bin/code-server eamodio.gitlens .vscode-server/bin/abc123/bin/code-server ms-python.vscode-pylance"
has "missing from a marketplace: logged, not fatal" "$(cat "$h/.cache/devbox-ide-sync.log")" "ms-python.vscode-pylance: not installed by"
: > "$h/installs"; sync
eq "once per server and list" "$(wc -l < "$h/installs")" 0
mkdir -p "$h/.vscode-server/bin/new456/bin"; cp "$vs/code-server" "$h/.vscode-server/bin/new456/bin/"
: > "$h/installs"; timeout 3 bash -c "$(declare -f sync); ROOT='$ROOT' h='$h'; sync --watch" || true
eq "--watch leaves a fresh server to the IDE" "$(wc -l < "$h/installs")" 0
: > "$h/installs"; sync
has "a new server version gets synced" "$(cat "$h/installs")" "new456/bin/code-server eamodio.gitlens"
eq "nothing to do without a list" "$(HOME="$h" DEVBOX_IDE_EXTENSIONS="" bash "$ROOT/ide-sync.sh"; echo $?)" 0
done_
