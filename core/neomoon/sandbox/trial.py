# python3 -I trial.py [stop | spec <folder>]: on the host, a role `trial` that 2.0 runs and 1.0's screens show,
# on a tab of its own. It makes what the role needs, signs it in once and starts it; `serve` keeps it running
# from then on. `stop` ends the session for good, `spec` only makes one for a container (`start --plain`).
#
# Needs programs.neomoon.v2Trial and a role `trial` with `session.v2` that a slot of the editor follows
# (docs/operating.md).

import json
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
HOME = Path.home()
CLAUDE = HOME / "claude"
TRIAL = HOME / ".local/state/neomoon-v2"
STATE = TRIAL / "state"
BASE = TRIAL / "trial"
ROLE = "trial"

GUIDE = """
# The trial role

You are the trial role of Neomoon 2.0: an ordinary session that the user talks to for some days, to find what
2.0 still does wrong before a role that has work moves there. You have no standing work. Do what the user asks,
answer briefly, and say it plainly when a tool, a file or a command is missing or behaves oddly here.

You run in a sandbox on the host, without the containers of 1.0 and their tools. Neomoon's code is in
~/claude/_tools/neomoon, read-only. You can write in ~/claude/trial.

Your session ends when it was idle for ten minutes, and the next message starts a new one that remembers
nothing: before you end a turn keep what matters in ~/claude/trial/notes.md, and read that file first.
"""


def run(*args):
    done = subprocess.run([str(a) for a in args])
    if done.returncode != 0:
        sys.exit(f"{Path(str(args[0])).name} failed")


def newest():
    """The program of the newest generation."""
    all_ = [p for p in (TRIAL / "generations").glob("*") if re.fullmatch("[0-9]+", p.name)]
    if not all_:
        sys.exit("no generation yet: run neomoon-v2-add")
    return max(all_, key=lambda p: int(p.name)) / "bin/neomoon"


def spec(base, mode):
    """The test role's spec, with what makes it a role of 1.0's screens."""
    run("sh", HERE / "test-role.sh", base, mode)
    services = CLAUDE / ".services"
    work = CLAUDE / ROLE
    for folder in (work, services / ROLE / "stream", services / "bus" / ROLE):
        folder.mkdir(parents=True, exist_ok=True)
    words = TRIAL / "words" / ROLE
    for folder in ("user/host", "user/neomoon-desktop", "user-state"):
        (words / folder).mkdir(parents=True, exist_ok=True)
    (base / "guide.md").write_text(GUIDE.lstrip())
    file = base / "role.json"
    role = json.loads(file.read_text())
    inside = "/home/role/claude"
    role.update(
        role=ROLE,
        model="sonnet",
        rest=True,
        prompt=[str(base / "guide.md")],
        ro=role["ro"] + [f"{CLAUDE}/_tools/neomoon:{inside}/_tools/neomoon"],
        rw=role["rw"] + [f"{work}:{inside}/{ROLE}"],
        bus={
            "words": str(words),
            "inbox": str(services / "bus" / ROLE / "inbox.jsonl"),
            "stream": str(services / ROLE / "stream"),
            "heartbeat": str(services / ROLE / "heartbeat"),
        },
    )
    file.write_text(json.dumps(role, indent=2) + "\n")
    # the screens' socket; it starts with the container that runs the services
    follow = services / f"{ROLE}-follow" / "run"
    follow.parent.mkdir(exist_ok=True)
    follow.write_text(
        f"#!/bin/sh\n# {ROLE}-follow: shows the screens the session that 2.0 runs\n"
        f"exec neomoond session follow {ROLE}\n"
    )
    follow.chmod(0o755)
    print(f"spec: {file}")
    return file


def main(verb="start", base=None):
    if verb == "spec" and base:
        spec(Path(base).absolute(), "plain")
    elif verb == "stop":
        run(newest(), "stop", STATE, ROLE)
    elif verb == "start":
        neomoon = newest()
        file = spec(BASE, "unit")
        if not (BASE / "home/.claude/.credentials.json").exists():
            print("the trial role is not signed in yet")
            run(neomoon, "login", STATE, file)
        run(neomoon, "start", STATE, ROLE, file)
    else:
        sys.exit("trial.py [stop | spec <folder>]")


main(*sys.argv[1:])
