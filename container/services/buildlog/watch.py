"""Scan buildlog/*/latest.json; alarm once per new failing log and once per new nix warning.

A failure in a workspace a live agent works in (a running agent task whose worktree is under
~/claude/<workspace>/, started in the last OWN_HOURS) is its own test loop, not news: it waits,
and alarms only if the project's latest run still fails once no live agent owns it, or after
HOLD_MINUTES without a green run. The workspace is that of the run's git tree (latest.json "tree"),
or the project name when the run has none."""

import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(os.environ.get("BUILDLOG_ROOT", Path.home() / "claude/.services/buildlog"))
SEEN = ROOT / ".seen.json"
WARNED = ROOT / ".warned.json"
PENDING = ROOT / ".pending.json"
RECORDS = Path(os.environ.get("NEOMOON_TASK_RECORDS", Path.home() / "claude/.services/tasks/records"))
OWN_HOURS = 6  # a running agent record older than this no longer holds a failure back (it may be stale)
HOLD_MINUTES = 20  # a failure held this long with no green run in between alarms anyway
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def first_error(log):
    lines = [ANSI.sub("", ln) for ln in Path(log).read_text(errors="replace").splitlines()]
    for i, ln in enumerate(lines):
        if re.match(r"error(\[\w+\])?:", ln) and "could not compile" not in ln:
            for nxt in lines[i + 1 : i + 4]:
                m = re.match(r"\s*--> (\S+)", nxt)
                if m:
                    return f"{m.group(1)} {ln}"
            return ln
    return next((ln for ln in lines if ln.startswith("error")), "no error line found")


def failed(key, info):
    return f"{key}: {info['command']} failed (exit {info['exit']}, {info.get('where') or info.get('cwd')}): {first_error(info['log'])}; log {info['log']}"


def send(alarm, msg):
    subprocess.run([os.environ.get("NEOMOON_MSG") or os.environ.get("HOMUN_MSG") or "homun-msg","send", "manager", alarm, msg], check=False)


def warn(key, info, warned):
    """One build-warnings alarm for the warning lines of `key` not alarmed before."""
    new = [w for w in info.get("warnings", []) if w not in warned.setdefault(key, [])]
    if new:
        warned[key] += new
        send("build-warnings", f"{key}: {info['command']}: " + " | ".join(new) + f"; log {info['log']}")
        print(f"{time.strftime('%FT%T')} WARNINGS {key}: {len(new)} new", flush=True)


def workspace(path):
    """The first part of `path` under ~/claude, or None."""
    try:
        return Path(path.replace("~", str(Path.home()), 1)).relative_to(Path.home() / "claude").parts[0]
    except (ValueError, IndexError):
        return None


def owned():
    """The workspaces under ~/claude a live agent works in."""
    out = set()
    for f in RECORDS.glob("*.json"):
        try:
            r = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        tree = (r.get("resume") or {}).get("worktree") or ""
        if r.get("kind") == "agent" and r.get("state") == "running" and tree \
                and time.time() - r.get("started", 0) < OWN_HOURS * 3600:
            out.add(workspace(tree))
    return out - {None}


# Interrupted by the user (SIGINT, SIGTERM): not a failure.
CANCELLED = (130, 143)


def scan():
    seen = json.loads(SEEN.read_text()) if SEEN.exists() else {}
    warned = json.loads(WARNED.read_text()) if WARNED.exists() else {}
    pending = json.loads(PENDING.read_text()) if PENDING.exists() else {}
    pending = {k: v for k, v in pending.items() if isinstance(v, dict)}
    busy = owned()
    now = time.time()
    for f in sorted(ROOT.glob("*/latest.json")):
        try:
            info = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        key = f.parent.name
        held = pending.get(key)
        mine = (workspace(info["tree"]) if info.get("tree") else key) in busy
        fresh = held and now - held["since"] < HOLD_MINUTES * 60
        if seen.get(key) == info["log"]:
            # held back while an agent worked: alarm now if it is gone or the hold ran out
            if held and held["log"] == info["log"] and not (mine and fresh):
                del pending[key]
                why = "the agent that ran it ended" if not mine else f"{HOLD_MINUTES} min without a green run"
                msg = failed(key, info) + f" (after {why})"
                send("build-failed", msg)
                print(f"{time.strftime('%FT%T')} FAILED {msg}", flush=True)
            continue
        seen[key] = info["log"]
        if key == "nix":
            warn(key, info, warned)
        if info["exit"] == 0:
            pending.pop(key, None)
            print(f"{time.strftime('%FT%T')} ok {key}: {info['command']}", flush=True)
            continue
        if info["exit"] in CANCELLED:
            print(f"{time.strftime('%FT%T')} cancelled {key}: {info['command']}", flush=True)
            continue
        if mine and (fresh or not held):
            pending[key] = {"log": info["log"], "since": held["since"] if held else now}
            print(f"{time.strftime('%FT%T')} held {key}: a live agent works there", flush=True)
            continue
        pending.pop(key, None)
        msg = failed(key, info)
        send("build-failed", msg)
        print(f"{time.strftime('%FT%T')} FAILED {msg}", flush=True)
    SEEN.write_text(json.dumps(seen))
    WARNED.write_text(json.dumps(warned))
    PENDING.write_text(json.dumps(pending))


if __name__ == "__main__":
    ROOT.mkdir(parents=True, exist_ok=True)
    while True:
        scan()
        if sys.argv[1:] != ["loop"]:
            break
        time.sleep(10)
