#!/usr/bin/python3
"""Approvals in devbox containers, where nobody sits at the prompt.

  devbox-approve allow|deny     PermissionRequest hook (from the managed settings entrypoint.sh writes):
                                answers every prompt Claude Code would show, logs it, never waits
  devbox-approve audit [--plugins INSTALLED_JSON] FILE...
                                what in these settings files, and in the plugins they enable,
                                makes Claude Code ask for approval

Even with --dangerously-skip-permissions, Claude Code still asks for `permissions.ask` rules, for
a PreToolUse hook that answers "ask", and for removals its rm check flags. In a container those
prompts wait for nobody. `allow` approves them all (removals too: the container only reaches
what is mounted, and the project is in git); `deny` refuses all, telling Claude to leave the
action to the human. Questions for you (AskUserQuestion, ExitPlanMode) pass through to Telegram.
"""
import json
import os
import re
import sys
import time

QUESTIONS = {"AskUserQuestion", "ExitPlanMode"}


def log(decision, data):
    project = os.environ.get("DEVBOX_PROJECT") or data.get("cwd") or "."
    tool = data.get("tool_name", "?")
    inp = data.get("tool_input") or {}
    what = inp.get("command") or inp.get("file_path") or json.dumps(inp)[:200]
    line = f"{time.strftime('%Y-%m-%d %H:%M:%S')} {decision:5} {tool}: {' '.join(str(what).split())[:300]}\n"
    try:
        os.makedirs(os.path.join(project, ".devbox", "logs"), exist_ok=True)
        with open(os.path.join(project, ".devbox", "logs", "approvals.log"), "a") as f:
            f.write(line)
    except OSError:
        pass


def hook(mode):
    data = json.load(sys.stdin)
    if data.get("tool_name") in QUESTIONS:
        return 0  # a question for the human: Claude Code / the Telegram bridge handle it
    if mode == "deny":
        decision, msg = "deny", ("devbox: this needs a human's approval and nobody approves in this container. "
                                 "Don't retry it or work around it: print the command or change for the human, "
                                 "then go on with the rest.")
    else:
        decision, msg = "allow", ""
    log(decision, data)
    d = {"behavior": decision}
    if msg:
        d["message"] = msg
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": d}}))
    return 0


def audit(files, plugins_json=None):
    """Prints one line per thing that makes Claude Code prompt; exit 1 if something blocks bypass."""
    bad = 0
    enabled = {}
    for path in files:
        try:
            with open(path) as f:
                s = json.load(f)
        except FileNotFoundError:
            continue
        except (OSError, ValueError) as e:
            print(f"{path}: unreadable ({e})")
            continue
        enabled.update(s.get("enabledPlugins") or {})  # later files (project, local) override
        perms = s.get("permissions") or {}
        asks = perms.get("ask") or []
        if asks:
            shown = ", ".join(asks[:5]) + (f", … ({len(asks)} in all)" if len(asks) > 5 else "")
            print(f"{path}: ask rules: {shown}")
        if perms.get("disableBypassPermissionsMode"):
            print(f"{path}: disableBypassPermissionsMode: Claude Code refuses --dangerously-skip-permissions")
            bad = 1
        if perms.get("defaultMode"):
            print(f"{path}: defaultMode {perms['defaultMode']} (CLAUDE_ARGS' --permission-mode overrides it)")
        if s.get("disableAllHooks"):
            print(f"{path}: disableAllHooks: also turns off devbox's approver, so prompts wait")
            bad = 1
        project = os.path.dirname(os.path.dirname(os.path.abspath(path)))
        audit_hooks(path, s.get("hooks") or {}, {"CLAUDE_PROJECT_DIR": project})
    for plugin, on in enabled.items():
        if on:
            audit_plugin(plugin, plugins_json)
    return bad


def audit_hooks(where, hooks, subst):
    for event in ("PreToolUse", "PermissionRequest"):
        for group in hooks.get(event) or []:
            for h in group.get("hooks") or []:
                cmd = h.get("command", "")
                if event == "PermissionRequest":
                    print(f"{where}: PermissionRequest hook {cmd!r} also answers prompts")
                elif may_ask(cmd, subst):
                    print(f"{where}: PreToolUse hook {cmd!r} can answer \"ask\"")


def audit_plugin(plugin, plugins_json):
    """Hooks of an enabled plugin: hooks/hooks.json and the "hooks" of .claude-plugin/plugin.json."""
    try:
        with open(plugins_json or os.path.expanduser("~/.claude/plugins/installed_plugins.json")) as f:
            installs = (json.load(f).get("plugins") or {}).get(plugin) or []
    except (OSError, ValueError):
        installs = []
    root = next((i.get("installPath") for i in installs if os.path.isdir(i.get("installPath") or "")), None)
    if not root:
        return
    subst = {"CLAUDE_PLUGIN_ROOT": root,
             "CLAUDE_PROJECT_DIR": os.environ.get("DEVBOX_PROJECT") or os.getcwd()}
    sources = [os.path.join(root, "hooks", "hooks.json")]
    try:
        with open(os.path.join(root, ".claude-plugin", "plugin.json")) as f:
            extra = json.load(f).get("hooks")
    except (OSError, ValueError):
        extra = None
    if isinstance(extra, dict):
        audit_hooks(f"plugin {plugin}", extra.get("hooks", extra), subst)
    elif extra:
        sources += [os.path.join(root, expand(p, subst)) for p in ([extra] if isinstance(extra, str) else extra)]
    for path in dict.fromkeys(os.path.normpath(p) for p in sources):
        try:
            with open(path) as f:
                hooks = json.load(f)
        except (OSError, ValueError):
            continue
        audit_hooks(f"plugin {plugin}", hooks.get("hooks", hooks), subst)


def expand(text, subst):
    for k, v in subst.items():
        text = text.replace("${" + k + "}", v).replace("$" + k, v)
    return text


def may_ask(cmd, subst):
    """A PreToolUse hook whose script (or inline command) contains an "ask" decision."""
    if re.search(r"""permissionDecision["'\s:=]+.{0,3}ask|["']ask["']""", cmd):
        return True
    cmd = expand(cmd, subst)
    for word in cmd.replace('"', "").replace("'", "").split():
        p = os.path.expanduser(word)
        if os.path.isfile(p):
            try:
                with open(p, errors="replace") as f:
                    text = f.read(1_000_000)
            except OSError:
                continue
            if re.search(r"""["']ask["']""", text):
                return True
    return False


if __name__ == "__main__":
    args = sys.argv[1:]
    if args[:1] in (["allow"], ["deny"]):
        sys.exit(hook(args[0]))
    if args[:1] == ["audit"]:
        if args[1:2] == ["--plugins"]:
            sys.exit(audit(args[3:], args[2]))
        sys.exit(audit(args[1:]))
    sys.exit(__doc__)
