"""take-in: what the user's other hosts have on their main comes into this one (docs/host-commits.md).

The service host-commits fetches their mains into a repository of its own, host-commits/hosts.git, and writes its
state.json after each. Each time it has, this fetches them on into refs/remotes/hosts/<host> of the checkout and takes
them in with bin/neom-land take. It reaches no other host: it has no part in the link.

The mechanic hears of editor code that came in (`join: took in ...`; other commits need
nothing of it and wake nobody) and of a join that is its to resolve (`join: conflict ...`), once per commit of the
other host. state.json has the last answer for each host.
"""

import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

SERVICES = Path(os.environ.get("CLAUDE_SERVICES_DIR") or Path.home() / "claude/.services")
REPO = Path(os.environ.get("REPO") or Path.home() / "claude/_tools/neomoon")
# neom-land and what it runs: the checkout's, or where 2.0 has them, those of its generation
BIN = Path(os.environ.get("NEOMOON_LAND_BIN") or REPO / "bin")
LINK = SERVICES / "host-commits"
STATE = SERVICES / "take-in/state.json"
BUSY = SERVICES / "take-in/busy"  # held while it takes in: a handover waits for that
EDITOR = "container/emacs-next"  # what the mechanic loads into the running editor
HOST = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]*")  # as neom-land has it


def git(*args, **kw):
    return subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=True, errors="replace", **kw)


def rev(ref):
    return git("rev-parse", "-q", "--verify", ref).stdout.strip()


def stored(file):
    try:
        return json.loads(file.read_text())
    except (OSError, ValueError):
        return {}


def tell(msg):
    msg = "".join(c if c.isprintable() else " " for c in msg)[:480]
    return subprocess.run(["python3", str(BIN / "claude-mechanic-request"), "repair", msg], check=False).returncode == 0


def take(host, last):
    """Take in HOST's main. LAST is this function's last answer for it; the new one."""
    ref = f"refs/remotes/hosts/{host}"
    r = git("-c", "fetch.fsckObjects=true", "fetch", "-q", "--no-tags", "--no-write-fetch-head",
            str(LINK / "hosts.git"), f"+refs/heads/{host}:{ref}", timeout=700)
    if r.returncode:
        return {**last, "fetch": r.stderr.strip()[-300:]}
    mine, theirs = rev("main"), rev(ref)
    seen = {"theirs": theirs, "mine": mine}
    if git("merge-base", "--is-ancestor", theirs, "main").returncode == 0:
        return {**seen, "state": "same" if mine == theirs else "ahead"}
    if last.get("state") in ("theirs", "conflict", "gate-failed") and (last["mine"], last["theirs"]) == (mine, theirs):
        return last
    p = subprocess.run(["python3", str(BIN / "neom-land"), "take", host, "wait", "600"], capture_output=True, text=True)
    if p.returncode == 0:
        news = git("log", "--no-merges", "--format=%s", f"{mine}..{theirs}", "--", EDITOR).stdout.splitlines()
        if news:
            tell(f"join: {p.stdout.strip()}, editor code: {' | '.join(news)}")
        return {**seen, "mine": rev("main"), "state": "joined"}
    state, _, text = p.stderr.strip().removeprefix("neom-land: ").partition(": ")
    if p.returncode == 1 and (last.get("told"), last.get("state")) != (theirs, state):
        if tell(f"join: {state} with {host}: {text}"):  # else again when main has moved
            seen["told"] = theirs
    elif last.get("told") == theirs:
        seen["told"] = theirs
    return {**seen, "state": state, "text": text}


def pass_over(state):
    """Take in each host that the link has fetched. STATE is the last answer for each; the new one."""
    state = dict(state)
    for host in stored(LINK / "state.json"):
        if not HOST.fullmatch(host) or not (LINK / "hosts.git/refs/heads" / host).is_file():
            continue
        last = state.get(host, {})
        try:
            new = take(host, last)
        except (OSError, subprocess.SubprocessError) as err:
            new = {**last, "fetch": str(err)[-300:]}
        shown = [new.get(k) for k in ("state", "text", "fetch", "theirs")]
        if shown != [last.get(k) for k in ("state", "text", "fetch", "theirs")]:
            print(time.strftime("%F %T"), host, *(x for x in shown if x), flush=True)
        state[host] = new
    return state


def missing():
    """What would keep the other hosts' commits away, in silence or join by join."""
    lacks = [f"the program {name}" for name in ("git", "neomoond", "nix", "nu") if not shutil.which(name)]
    if not rev("main"):
        lacks.append(f"main in {REPO}")
    for folder in (REPO, SERVICES / "take-in", SERVICES / "mechanic", SERVICES / "bus/mechanic", SERVICES / "neomoon/merge-queue"):
        if not os.access(folder, os.W_OK):
            lacks.append(f"{folder}, to write")
    if not LINK.is_dir():
        lacks.append(str(LINK))
    if gate := os.environ.get("NEOMOON_GATE"):
        said = subprocess.run(["python3", gate, "help"], capture_output=True, text=True)
        if said.returncode:
            lacks.append(f"the gate: {said.stderr.strip()[-300:]}")
    return lacks


def loop():
    state, seen = stored(STATE), None
    BUSY.touch()  # a handover looks for it before the first join is under way
    while True:
        try:
            came = (LINK / "state.json").stat().st_mtime_ns
        except OSError:
            came = None
        if came != seen and REPO.is_dir():
            with open(BUSY, "a") as busy:
                fcntl.flock(busy, fcntl.LOCK_SH)
                state, seen = pass_over(state), came
                tmp = STATE.with_suffix(".tmp")
                tmp.write_text(json.dumps(state, indent=1))
                tmp.replace(STATE)
        time.sleep(2)


if __name__ == "__main__":
    if sys.argv[1:] == ["check"]:
        sys.exit(f"take-in: missing: {'; '.join(lacks)}" if (lacks := missing()) else 0)
    loop()
