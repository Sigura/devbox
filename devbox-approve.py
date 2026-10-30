#!/usr/bin/python3
"""Approvals in devbox containers, where nobody sits at the prompt.

  devbox-approve allow|deny     PermissionRequest hook (from the managed settings entrypoint.sh writes):
                                answers every prompt Claude Code would show, logs it, never waits
  devbox-approve audit FILE...  what in these settings files makes Claude Code ask for approval

Even with --dangerously-skip-permissions, Claude Code still asks for `permissions.ask` rules, for
a PreToolUse hook that answers "ask", and for removals its rm check flags. In a container those
prompts wait for nobody. `allow` approves them, except such removals (refused, with a hint to use
literal paths: the project is mounted writable); `deny` refuses all, telling Claude to leave the
action to the human. Questions for you (AskUserQuestion, ExitPlanMode) pass through to Telegram.
"""
import json
import os
import re
import sys
import time

QUESTIONS = {"AskUserQuestion", "ExitPlanMode"}
RM = re.compile(r"(^|[\s;&|(`])(sudo\s+)?(rm|rmdir)\s")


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
    cmd = (data.get("tool_input") or {}).get("command") or ""
    if mode == "deny":
        decision, msg = "deny", ("devbox: this needs a human's approval and nobody approves in this container. "
                                 "Don't retry it or work around it: print the command or change for the human, "
                                 "then go on with the rest.")
    elif data.get("tool_name") == "Bash" and RM.search(cmd):
        decision, msg = "deny", ("devbox: removals that Claude Code flags as dangerous are refused in this "
                                 "container. Use literal absolute paths, or ${VAR:?} instead of $VAR, or leave "
                                 "the removal to the human.")
    else:
        decision, msg = "allow", ""
    log(decision, data)
    d = {"behavior": decision}
    if msg:
        d["message"] = msg
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": d}}))
    return 0


def audit(files):
    """Prints one line per thing that makes Claude Code prompt; exit 1 if something blocks bypass."""
    bad = 0
    for path in files:
        try:
            with open(path) as f:
                s = json.load(f)
        except FileNotFoundError:
            continue
        except (OSError, ValueError) as e:
            print(f"{path}: unreadable ({e})")
            continue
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
        hooks = s.get("hooks") or {}
        for event in ("PreToolUse", "PermissionRequest"):
            for group in hooks.get(event) or []:
                for h in group.get("hooks") or []:
                    cmd = h.get("command", "")
                    if event == "PermissionRequest":
                        print(f"{path}: PermissionRequest hook {cmd!r} also answers prompts")
                    elif may_ask(cmd, os.path.dirname(os.path.dirname(os.path.abspath(path)))):
                        print(f"{path}: PreToolUse hook {cmd!r} can answer \"ask\"")
    return bad


def may_ask(cmd, project):
    """A PreToolUse hook whose script (or inline command) contains an "ask" decision."""
    if re.search(r"""permissionDecision["'\s:=]+.{0,3}ask|["']ask["']""", cmd):
        return True
    cmd = cmd.replace("${CLAUDE_PROJECT_DIR}", project).replace("$CLAUDE_PROJECT_DIR", project)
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
        sys.exit(audit(args[1:]))
    sys.exit(__doc__)
