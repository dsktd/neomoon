"""Host-side state for status.json: presence and the GPU lock holder.

Each field is None when its source is missing, so a reader shows unknown, never a default.
"""

import os
import time

SERVICES = os.environ.get("CLAUDE_SERVICES_DIR") or os.path.expanduser(
    "~/claude/.services"
)
LOCKS = os.path.join(SERVICES, "locks")


def read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return None


def presence():
    state, since = read(os.path.join(SERVICES, "presence/state")), read(
        os.path.join(SERVICES, "presence/since")
    )
    age = int(time.time()) - int(since) if since and since.isdigit() else None
    return {"state": state, "age_s": age}


def holder(path):
    """The process holding a flock on path, from /proc/locks: {"pid", "cmd"}, or None when free."""
    ino = os.stat(path).st_ino
    with open("/proc/locks") as f:
        for line in f:
            parts = line.split()
            if "->" in parts or len(parts) < 6 or parts[1] != "FLOCK":
                continue
            if int(parts[5].rsplit(":", 1)[1]) == ino:
                cmd = read(f"/proc/{parts[4]}/cmdline")
                return {
                    "pid": int(parts[4]),
                    "cmd": (cmd or "").replace("\0", " ").strip()[:120],
                }
    return None


def gpu():
    path = os.path.join(LOCKS, "gpu.lock")
    if not os.path.exists(path):
        return {"held": None, "holder": None}
    h = holder(path)
    return {"held": h is not None, "holder": h}


def busy():
    """Work in flight per claude-busy, from the count the status line keeps (the file is removed at 0)."""
    n = read(os.path.join(SERVICES, "manager/busy"))
    return int(n) if n and n.isdigit() else 0


def host():
    return {
        "presence": presence(),
        "gpu": gpu(),
        "busy": busy(),
    }
