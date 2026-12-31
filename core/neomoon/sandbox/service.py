# python3 -I service.py <service> [start | stop | spec <folder>]: on the host, a service of the manager's container that 2.0
# runs in a sandbox instead. `start` hands it over: the container's copy is stopped only once the new one has said that it
# can work, and runs on if it cannot. On a service that 2.0 has it is a restart, with a new spec. `stop` gives it back.
# `spec` only makes the spec, for a container (`neomoon start --plain`).
#
# Which side has it is said by the service's `only` file, and service.sh keeps a second copy from running. A service that
# moves needs a function here that names its folders, and a `run` that knows the word `check`. Needs
# programs.neomoon.v2Trial (docs/operating.md), and runs from a generation as trial.py does.

import fcntl
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parents[2] / "container")]
import editor_slots  # noqa: E402
import trial  # noqa: E402
from trial import CLAUDE, CONTAINERS, LAUNCHER, SERVICES, STATE, V2, clone_of, program, real, run  # noqa: E402

del sys.path[:2]

SIDE = "2.0"
PATIENCE = 60  # seconds for the new copy to say that it can work


def follows(name):
    """Refuse a service that reads the manager's session while that is in 1.0."""
    if not (V2 / "manager/role.json").exists():
        sys.exit(f"the manager's session is in 1.0: {name} follows it to 2.0, not before")


def shipped(name):
    """What the container would start on the way back, in the folder that the sandbox can write."""
    files = [SERVICES / name / file.name for file in sorted((LAUNCHER / "container/services" / name).iterdir())]
    return [file for file in files if file.is_file()]


def errwatch(base):
    """It reads the services' logs, the host's status, the editor's errors, the sessions of 2.0 and Neomoon's commits; it
    writes its own folder, the metrics, and its alarms to the manager and the operator."""
    # whether an agent of a 1.0 session is stuck is seen by its processes, which only the container has
    follows("errwatch")
    box = SERVICES / "bus/manager"
    requests = SERVICES / "mechanic/requests"
    rw = [SERVICES / name for name in ("errwatch", "metrics")] + [box]
    ro = [SERVICES / name for name in ("host", "tasks/records", "neomoon/merge-queue")]
    ro += [box / "user", box / "user-state"]  # the user's words
    for folder in rw + ro:
        folder.mkdir(parents=True, exist_ok=True)
    # a file by itself where its folder holds more: these are only ever appended to or cut in place
    errors = SERVICES / "emacs/errors.jsonl"
    logs = [run.with_name("log") for run in sorted(SERVICES.glob("*/run")) if os.access(run, os.X_OK)]
    logs = [log for log in logs if not log.parent.is_symlink() and log.parent.name != "errwatch"]
    for file in (requests, errors, *logs):
        file.parent.mkdir(exist_ok=True)
        real(file).touch()
    rw.append(requests)
    ro += [errors, *logs]
    checkout = CLAUDE / "_tools/neomoon"
    ro += [checkout, clone_of(checkout), *shipped("errwatch")]
    (base / "nothing").touch()
    masks = [f"{LAUNCHER}/container:/opt/neomoon"]
    for role in sorted(p.parent.name for p in V2.glob("*/role.json")):
        projects = V2 / role / "home/.claude/projects"
        if projects.is_dir():
            masks.append(f"{real(projects)}:/mnt/{role}-claude/projects")
        ro += [path for path in (SERVICES / role / "stream", SERVICES / role / "heartbeat") if path.exists()]
        if (SERVICES / role / "stream/in").exists():  # a pipe takes requests through a read-only mount too
            masks.append(f"{base}/nothing:{SERVICES}/{role}/stream/in")
    shutil.copyfile(editor_slots.screen_file(), base / "screen.json")
    masks.append(f"{base}/screen.json:{editor_slots.MOUNT}")
    return {
        "ro": [str(real(path)) for path in dict.fromkeys(ro)] + masks,
        "rw": [str(real(path)) for path in rw],
        "limits": {"memory": "1G", "tasks": 128, "cpus": "0-1"},
    }


def usage_db(_):
    """It reads the transcripts and usage samples of the manager and the mechanic, and the mechanic's repairs; it writes its
    own folder. The scheduler, the governor and stage-feed ask for the forecast at its port, on the host's loopback now."""
    follows("usage-db")  # the container's own Claude state is not in the sandbox
    repairs = SERVICES / "mechanic/repairs.jsonl"
    repairs.parent.mkdir(exist_ok=True)
    real(repairs).touch()
    ro = [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(file)) for file in [repairs, *shipped("usage-db")])]
    for role in ("manager", "mechanic"):  # as USAGE_EXTRA_ROOTS in its `run`
        state = V2 / role / "home/.claude" if (V2 / role / "role.json").exists() else CONTAINERS / role / "claude"
        if (state / "projects").is_dir():
            real(state / "usage.jsonl").touch()  # only ever appended to
            # the two alone: the sign-in lies beside them
            ro += [f"{real(state / name)}:/mnt/{role}-claude/{name}" for name in ("projects", "usage.jsonl")]
    return {
        "ro": ro,
        "rw": [str(real(SERVICES / "usage-db"))],
        "ports": [8420],
        "limits": {"memory": "2G", "tasks": 128, "cpus": "0-1"},
    }


ROWS = {"errwatch": errwatch, "usage-db": usage_db}


def spec(name, base, mode):
    """The test role's spec with the service in claude's place, beside role.json: one that runs is in use."""
    base.mkdir(parents=True, exist_ok=True)
    file = base / "role.json.new"
    run("sh", HERE / "test-role.sh", base, mode, PROGRAM="1", PACKAGES="runtime util-linux", SPEC=str(file))
    made = json.loads(file.read_text())
    for key in ("claude", "model", "prompt"):
        made.pop(key, None)
    # its programs are the host's, read-only: it has no store of its own
    made["ro"] = [entry for entry in made["ro"] if not entry.endswith(":/opt/claude")]
    more = ROWS[name](base)
    made["ro"] += more.pop("ro") + [f"{real(HERE / 'service.sh')}:/opt/service.sh"]
    made["rw"] = more.pop("rw")
    made["links"]["/usr/bin/env"] = str(Path(made["tools"]["cat"]).with_name("env"))
    made["env"]["PATH"] = f"/opt/neomoon/shims:{made['env']['PATH']}"
    home = base / "home/claude"
    if not home.is_symlink():
        home.parent.mkdir(exist_ok=True)
        home.symlink_to(CLAUDE)
    zone = Path("/etc/localtime")  # the times in its log are the host's
    if zone.exists():
        (base / "etc").mkdir(exist_ok=True)
        shutil.copyfile(zone, base / "etc/localtime")
    made |= {
        "role": name,
        "program": ["/bin/sh", "/opt/service.sh", str(SERVICES / name), f"/opt/neomoon/services/{name}/run"],
    }
    file.write_text(json.dumps(made | more, indent=2) + "\n")
    return file


def said(file):
    return file.read_text().strip() if file.exists() else ""


def wait(done, seconds):
    until = time.monotonic() + seconds
    while not done():
        if time.monotonic() > until:
            return False
        time.sleep(0.1)
    return True


def locked(turn):
    try:
        fcntl.flock(turn, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    return True


def container(verb, name):
    """Ask the manager's container; one that is down runs nothing, and goes by `only` when it starts."""
    ps = ["podman", "ps", "--filter", "name=^claude-manager$", "--format", "{{.Names}}"]
    shown = subprocess.run(ps, stdout=subprocess.PIPE, text=True)
    if shown.returncode == 0 and not shown.stdout.strip():
        return True
    return subprocess.run(["podman", "exec", "claude-manager", "claude-services", verb, name]).returncode == 0


def start(name):
    own = real(SERVICES / name)
    if not own.is_dir():
        sys.exit(f"no {own}: the manager's container makes it")
    only, pid, ready = own / "only", own / "pid", own / "ready"
    neomoon, base = program(), V2 / "services" / name
    new = spec(name, base, "unit")
    with open(own / "turn", "a") as turn:
        # the new copy waits for this lock, so that both are never at work
        theirs = said(only) != SIDE or said(pid) not in ("", SIDE)
        if theirs and not locked(turn):
            sys.exit(f"2.0 runs {name}, though its files say otherwise: `service.py {name} stop` first")
        ready.unlink(missing_ok=True)
        run(neomoon, "start", STATE, name, new.with_name("role.json"), "--new", new)
        failed = None if wait(ready.exists, PATIENCE) else "it cannot work there"
        if theirs and not failed:
            only.with_name("only.new").write_text(f"{SIDE}\n")
            only.with_name("only.new").replace(only)
            if container("stop", name):
                pid.unlink(missing_ok=True)
            else:
                only.unlink()
                failed = "the container's copy does not stop"
    if not failed and not wait(lambda: said(pid) == SIDE, PATIENCE):
        failed = "it did not take its turn"
    if failed:
        print(f"{name}: {failed}; back to the container (why: journalctl --user -u 'neomoon-{name}-*' -n 20)", file=sys.stderr)
        stop(name)
        sys.exit(1)
    print(f"2.0 runs {name}; `service.py {name} stop` gives it back")


def stop(name):
    own = real(SERVICES / name)
    # one that has no run is refused, which the lock then says better
    subprocess.run([str(program()), "stop", str(STATE), name])
    with open(own / "turn", "a") as turn:
        if not wait(lambda: locked(turn), PATIENCE):
            sys.exit(f"2.0's copy of {name} still runs: nothing is changed")
        (own / "only").unlink(missing_ok=True)
        if said(own / "pid") == SIDE:
            (own / "pid").unlink()
    if not container("start", name):
        sys.exit(f"the container does not start {name}: claude-services logs {name} there")
    print(f"the manager's container has {name}")


def main(*args):
    verb = args[1] if len(args) > 1 else "start"
    if not args or verb not in ("start", "stop", "spec") or len(args) > 2 + (verb == "spec"):
        sys.exit(f"service.py {' | '.join(ROWS)} [start | stop | spec <folder>]")
    if verb == "spec":
        new = spec(args[0], Path(args[2]).absolute(), "plain")
        print(f"spec: {new.replace(new.with_name('role.json'))}")
    else:
        {"start": start, "stop": stop}[verb](args[0])


if __name__ == "__main__":
    if sys.argv[1:] and sys.argv[1] not in ROWS:
        sys.exit(f"{sys.argv[1]} has not moved: 2.0 can run {', '.join(ROWS)}")
    main(*sys.argv[1:])
