#!/usr/bin/env python3
import json
import os
import socket
import sys
import urllib.request


def claude_pid():
    # Same walk as findClaudePid() in the telegram server: hook → sh → claude.
    pid = os.getppid()
    for _ in range(5):
        if pid <= 1:
            return None
        try:
            with open(f"/proc/{pid}/cmdline", "rb") as f:
                argv0 = f.read().split(b"\0")[0].decode(errors="replace")
            with open(f"/proc/{pid}/stat") as f:
                ppid = int(f.read().rsplit(")", 1)[1].split()[1])
        except OSError:
            return None
        if os.path.basename(argv0) == "claude":
            return pid
        pid = ppid
    return None


def main():
    # "ask" runs blocking on AskUserQuestion/ExitPlanMode and prints the
    # server's answer as the hook output; the server gives up after 25 min.
    ask = sys.argv[1:] == ["ask"]
    state_dir = os.environ.get("TELEGRAM_STATE_DIR") or os.path.join(
        os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "channels", "telegram"
    )
    pid = claude_pid()
    if pid is None:
        return 0
    try:
        # Host name + pid, as the server writes it: pids repeat across devbox containers.
        with open(os.path.join(state_dir, f"bridge-{socket.gethostname()}-{pid}.json")) as f:
            bridge = json.load(f)
    except FileNotFoundError:
        # No Telegram server in this session.
        return 0
    req = urllib.request.Request(
        f"http://127.0.0.1:{bridge['port']}/{'ask' if ask else 'hook'}",
        data=sys.stdin.buffer.read(),
        headers={"Content-Type": "application/json", "X-Bridge-Secret": bridge["secret"]},
        method="POST",
    )
    # Bypass any http_proxy from the environment; the bridge is loopback only.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(req, timeout=26 * 60 if ask else 3) as res:
            if ask and res.status == 200:
                sys.stdout.buffer.write(res.read())
    except OSError as e:
        print(f"telegram bridge: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
