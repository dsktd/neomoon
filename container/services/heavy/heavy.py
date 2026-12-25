#!/usr/bin/env python3
"""heavy: report the heavy jobs of this container to the task list (kind `heavy`).

    heavy.py loop        report every TICK seconds while a job runs, every IDLE seconds otherwise
    heavy.py once        print the jobs found now as JSON lines

A job is the topmost heavy process of a tree (a `cargo build` with its rustc children is one job;
`bin/neom-compile` with the `nix build` inside it is one). Its record, id `heavy-<pid>-<start>`,
carries the process id (the board's stop action), its step (what the tree runs now) and a note (who, CPU). A build the cargo
wrapper reports as a `build` task is that task's: the service only sets its `owner` (the agent) and
answers its stop request, and reports no job of its own. Jobs reported by `bin/neom-progress start` (ids `heavy-x-...`) and commands
that run under `neomoon-track` (a `cmd` task) are left to their reporter; of a `cmd` task the service sets only the
`owner`, the agent that ran it, so Live shows its progress on that agent's row. A stop request is a file stop/<task id> in ~/claude/.services/heavy (written by the
board): the job gets SIGTERM. Every SWEEP seconds the loop runs the task list's sweep, so a build or
command whose process died without ending its task drops from the board as lost. A writer never fails
because of the list: errors are swallowed.
"""

import json
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

HOME = Path(os.environ.get("HOME") or "/root")
SERVICES = HOME / "claude/.services"
STATE = SERVICES / "heavy"
AGENTS = HOME / ".claude/projects"
AGENT_DAYS = 1
RECORDS = Path(os.environ.get("NEOMOON_TASKS_DIR") or SERVICES / "tasks/records")
# container/ in the repo; the installed copy runs from ~/claude/.services, so /opt/homun
DOOR = Path(__file__).resolve().parents[2] / "neomoon-task"
DOOR = DOOR if DOOR.exists() else Path("/opt/homun/neomoon-task")
TICK, IDLE = 2.0, 10.0
SWEEP = 60.0  # seconds between two sweeps: running tasks of this place whose process is gone end lost
HZ = os.sysconf("SC_CLK_TCK")
CARGO_SUBS = {"build", "check", "test", "nextest", "clippy", "bench", "run", "doc", "install", "rustc", "rustdoc"}
SCRIPTS = {"neom-compile", "neom-ert"}
PARTS = 8  # crates of a build named one by one
KEEP, BUILDS = 5, 100  # runs of a command whose crate count is kept, and commands


def classify(argv):
    """(kind, what) when ARGV is a heavy command, else None."""
    if not argv:
        return None
    base = os.path.basename(argv[0])
    args = argv[1:]
    words = [a for a in args if not a.startswith(("-", "+"))]
    if base in ("cargo", "cargo-nextest"):
        return ("cargo", " ".join(words[:2])) if words and words[0] in CARGO_SUBS else None
    if base == "rustc":
        i = args.index("--crate-name") + 1 if "--crate-name" in args else len(args)
        return "rustc", args[i] if i < len(args) else "rustc"
    if base == "nix-build":
        return "nix", " ".join(["nix-build", *words])[:60]
    if base == "nix" and words and (words[0] == "build" or words[:2] == ["flake", "check"]):
        return "nix", " ".join(["nix", *words[:2]])
    if base.startswith("emacs") and "--batch" in args and any("ert" in a or a.endswith("-test.el") for a in args):
        files = [os.path.basename(a) for a in args if a.endswith("-test.el")]
        return "ert", (", ".join(files[:2]) + (f" +{len(files) - 2}" if len(files) > 2 else "")) or "ert"
    if base == "flock" and any(a.endswith("gpu.lock") for a in args):
        rest = [a for a in args[[a.endswith("gpu.lock") for a in args].index(True) + 1 :] if a != "-c"]
        return "gpu", "GPU: " + os.path.basename(rest[0]) if rest else "GPU"
    for word in argv[:3]:
        if os.path.basename(word) in SCRIPTS:
            return "build", os.path.basename(word)
    return None


def parse_stat(text):
    """(ppid, cpu ticks, start ticks) from the text of /proc/PID/stat; the name may hold spaces."""
    rest = text[text.rindex(")") + 2 :].split()
    return int(rest[1]), int(rest[11]) + int(rest[12]), int(rest[19])


def read_proc(pid, proc="/proc"):
    base = Path(proc) / str(pid)
    try:
        argv = [a.decode(errors="replace") for a in (base / "cmdline").read_bytes().split(b"\0") if a]
        ppid, ticks, start = parse_stat((base / "stat").read_text())
        try:
            cwd = os.readlink(base / "cwd")
        except OSError:
            cwd = ""
    except (OSError, ValueError, IndexError):
        return None
    return {"pid": pid, "ppid": ppid, "argv": argv, "ticks": ticks, "start": start, "cwd": cwd}


def scan(proc="/proc"):
    procs = {}
    for entry in os.listdir(proc):
        if entry.isdigit():
            p = read_proc(int(entry), proc)
            if p:
                procs[p["pid"]] = p
    return procs


def jobs(procs):
    """The jobs of a process table: [{pid, start, kind, what, pids, ticks, cwd, argv}], the topmost
    heavy process of each tree as the root, its descendants in `pids`. A cargo that runs compilers is
    a build whatever its subcommand (an alias, `cargo ndk`): else each crate would be a job."""
    heavy = {pid: c for pid, p in procs.items() if (c := classify(p["argv"]))}
    for pid in [pid for pid, (kind, _) in heavy.items() if kind == "rustc"]:
        for up in ancestors(pid, procs)[1:]:
            argv = procs[up]["argv"]
            if up not in heavy and argv and re.match(r"cargo(-|$)", os.path.basename(argv[0])):
                heavy[up] = "cargo", " ".join([a for a in argv[1:] if not a.startswith(("-", "+"))][:2])
    kids = {}
    for p in procs.values():
        kids.setdefault(p["ppid"], []).append(p["pid"])
    found = []
    for pid, (kind, what) in heavy.items():
        parent = procs[pid]["ppid"]
        while parent in procs and parent not in heavy:
            parent = procs[parent]["ppid"]
        if parent in heavy:
            continue
        tree, todo = set(), [pid]
        while todo:
            n = todo.pop()
            if n not in tree:
                tree.add(n)
                todo += kids.get(n, [])
        p = procs[pid]
        found.append({"pid": pid, "start": p["start"], "kind": kind, "what": what, "pids": tree,
                      "ticks": sum(procs[n]["ticks"] for n in tree), "cwd": p["cwd"], "argv": p["argv"],
                      "ppid": p["ppid"]})
    return found


def who(cwd, root=HOME / "claude"):
    """`ws/repo` when CWD is under ~/claude/<ws>/<repo>, else the directory's name."""
    try:
        rel = Path(cwd).relative_to(root).parts
    except ValueError:
        return Path(cwd).name if cwd else ""
    return "/".join(rel[:2])


def agent_of(pid, proc="/proc"):
    """The agent id a process was started with (CLAUDE_AGENT_ID / NEOMOON_AGENT), if its environment says."""
    try:
        for item in (Path(proc) / str(pid) / "environ").read_bytes().split(b"\0"):
            key, _, value = item.partition(b"=")
            if key in (b"CLAUDE_AGENT_ID", b"NEOMOON_AGENT") and value:
                return value.decode(errors="replace")
    except OSError:
        pass
    return ""


_agent_files = {}  # transcript path -> ((mtime, size), {"cmds": [...], "wss": {...}})


def agent_facts(path):
    """What a subagent transcript says of its work: the commands it ran in the background and the
    workspaces (~/claude/<ws>/) its brief names. Re-read only when the file changed."""
    try:
        st = os.stat(path)
    except OSError:
        return {"cmds": [], "wss": set()}
    stamp = (st.st_mtime, st.st_size)
    hit = _agent_files.get(path)
    if hit and hit[0] == stamp:
        return hit[1]
    cmds, wss = [], set()
    try:
        with open(path, errors="replace") as f:
            wss = set(re.findall(r"claude/([A-Za-z0-9_][A-Za-z0-9._-]*)/", f.read(65536)))
            f.seek(0)
            for line in f:
                if '"run_in_background"' not in line:
                    continue
                try:
                    blocks = json.loads(line)["message"]["content"]
                except (ValueError, KeyError, TypeError):
                    continue
                for b in blocks if isinstance(blocks, list) else []:
                    i = b.get("input") if isinstance(b, dict) else None
                    if isinstance(i, dict) and i.get("run_in_background") and isinstance(i.get("command"), str):
                        cmds.append(i["command"].strip())
    except OSError:
        pass
    facts = {"cmds": cmds, "wss": wss}
    _agent_files[path] = (stamp, facts)
    return facts


def recent_agents(base=AGENTS, days=AGENT_DAYS):
    """[(agent id, transcript path, mtime)] of the subagents active in the last DAYS, newest first."""
    out, cutoff = [], time.time() - days * 86400
    for f in Path(base).glob("*/*/subagents/agent-*.jsonl"):
        try:
            m = f.stat().st_mtime
        except OSError:
            continue
        if m > cutoff:
            out.append((f.stem.removeprefix("agent-"), str(f), m))
    return sorted(out, key=lambda a: -a[2])


def ancestors(pid, procs):
    """PID and its ancestors in PROCS, nearest first."""
    chain = []
    while pid in procs and pid not in chain and len(chain) < 40:
        chain.append(pid)
        pid = procs[pid]["ppid"]
    return chain


def attribute(job, procs, proc="/proc", agents=None):
    """The agent id of JOB, or "" for the manager: the id in the environment of the job or an
    ancestor (the agent's own process chain), else the agent whose background Bash call ran this
    command, else the newest agent whose brief names the job's workspace."""
    chain = ancestors(job["pid"], procs)
    for pid in chain:
        if found := agent_of(pid, proc):
            return found
    agents = recent_agents() if agents is None else agents
    texts = [a for pid in chain for a in procs[pid]["argv"]]
    for aid, path, _ in agents:
        if any(len(c) >= 8 and c[:200] in t for c in agent_facts(path)["cmds"] for t in texts):
            return aid
    ws = who(job["cwd"]).split("/")[0] if str(job["cwd"]).startswith(str(HOME / "claude") + "/") else ""
    if ws and not ws.startswith(("_", ".")):
        for aid, path, _ in agents:
            if ws in agent_facts(path)["wss"]:
                return aid
    return ""


def build_parents(procs, records=RECORDS):
    """{parent pid: task id} of the running build tasks (`build-*`, the wrapper's filter). The filter
    is cargo's sibling under one shell, so the job whose parent is the filter's parent is the build."""
    out = {}
    for f in Path(records).glob("build-*.json"):
        try:
            r = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        if r.get("state") == "running" and r.get("pid") in procs:
            out[procs[r["pid"]]["ppid"]] = r["id"]
    return out


def tracked_cmds(procs, records=RECORDS):
    """{task id: process} of the running `cmd` tasks (`neomoon-track`) whose process is alive."""
    out = {}
    for f in Path(records).glob("cmd-*.json"):
        try:
            r = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        if r.get("state") == "running" and r.get("pid") in procs:
            out[r["id"]] = procs[r["pid"]]
    return out


def job_id(job):
    return f"heavy-{job['pid']}-{job['start']}"


TEST_BIN = re.compile(r"/target/.*/deps/(\w+)-[0-9a-f]{16}$")
BUILD_SCRIPT = re.compile(r"/build/([\w-]+)-[0-9a-f]{16}/build-script-build$")


def uptime():
    try:
        return float(Path("/proc/uptime").read_text().split()[0])
    except (OSError, ValueError, IndexError):
        return 0.0


def compiling(job, procs):
    """{crate: start ticks} of the compilers in JOB's tree."""
    since = {}
    for n in job["pids"]:
        if n in procs and (c := classify(procs[n]["argv"])) and c[0] == "rustc":
            since[c[1]] = min(procs[n]["start"], since.get(c[1], procs[n]["start"]))
    return since


def past_totals(job, path=None):
    """How many crates the last runs of JOB's command in its directory compiled, the newest last."""
    try:
        return json.loads((path or STATE / "crates.json").read_text()).get(build_key(job), [])
    except (OSError, ValueError, AttributeError):
        return []


def build_key(job):
    return " ".join([*job["argv"][1:], "@", job["cwd"]])


def remember_total(job, total, path=None):
    """Keep TOTAL as the newest of JOB's command: KEEP runs of each, the last BUILDS commands."""
    path = path or STATE / "crates.json"
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        data = {}
    key = build_key(job)
    data[key] = [*data.pop(key, []), total][-KEEP:]
    tmp = path.with_suffix(".tmp")
    try:
        tmp.write_text(json.dumps(dict(list(data.items())[-BUILDS:])))
        tmp.replace(path)
    except OSError as e:
        print(f"heavy: {path.name}: {e}", file=sys.stderr)


def progress(crates, now, past):
    """The progress of a build that has compiled CRATES, those in NOW still running. Cargo tells no
    total: it is that of the newest run in PAST that compiled as many; without one there is no bar."""
    total = next((t for t in reversed(past) if t >= len(crates)), 0)
    return {"done": len(crates) - len(now) if total else 0, "total": total, "about": True}


def phase(job, procs, crates, up=None):
    """What JOB's tree runs now, from its processes (the user, 12-19: Live showed `test orrient`
    for 20 min of dependency compiles). CRATES holds the crates compiled so far, kept across ticks.
    Several crates at once are a line each below the first, the oldest first, with its seconds
    (UP: the uptime); Live draws those as the build's own rows (the user, 12-25)."""
    argvs = [procs[n]["argv"] for n in job["pids"] if n in procs and procs[n]["argv"]]
    since = compiling(job, procs)
    now = sorted(since)
    crates.update(now)
    tests = sorted({m[1] for a in argvs if (m := TEST_BIN.search(a[0]))})
    scripts = sorted({m[1] for a in argvs if (m := BUILD_SCRIPT.search(a[0]))})
    if tests:
        return "running tests " + ", ".join(tests[:3])
    if len(now) > 1:
        up = uptime() if up is None else up
        rows = [f"{crate}  {max(0, int(up - start / HZ))}s" for crate, start in sorted(since.items(), key=lambda i: (i[1], i[0]))]
        more = [f"+{len(rows) - PARTS} more"] if len(rows) > PARTS else []
        return "\n".join([f"compiling {len(now)} crates ({len(crates)} so far)", *rows[:PARTS], *more])
    if now:
        return f"compiling {now[0]} ({len(crates)} crates so far)"
    if scripts:
        return "build script " + ", ".join(scripts[:3])
    return job["what"]


def note(job, cpu, agent):
    """Who runs JOB and its CPU; what it runs now is the record's `step` (`phase`)."""
    parts = (who(job["cwd"]), agent and f"agent {agent}", f"{cpu:.0f}% cpu")
    return " · ".join(p for p in parts if p)


def door(*args):
    """Run the task door; a failed start is one stderr line (its updates and end would only repeat it)."""
    try:
        r = subprocess.run([sys.executable, str(DOOR), *args], capture_output=True, text=True, timeout=30, check=False)
        err = r.stderr.strip() if r.returncode else ""
    except (OSError, subprocess.SubprocessError) as e:
        err = str(e)
    if err and args[0] == "start":
        print(f"heavy: task start {args[1]} failed: {err}", file=sys.stderr)


def explicit_pids(records=RECORDS):
    """Pids of running jobs that `bin/neom-progress` reports (ids `heavy-x-...`)."""
    out = set()
    for f in Path(records).glob("heavy-x-*.json"):
        try:
            r = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        if r.get("state") in ("running", None) and r.get("pid"):
            out.add(int(r["pid"]))
    return out


def tracked_pids(procs):
    """Pids of the commands that run under `neomoon-track` (container/cmd): its cmd task reports them."""
    kids = {}
    for p in procs.values():
        kids.setdefault(p["ppid"], []).append(p["pid"])
    out = set()
    todo = [pid for pid, p in procs.items() if any(os.path.basename(a) == "neomoon-track" for a in p["argv"][:3])]
    while todo:
        n = todo.pop()
        if n not in out:
            out.add(n)
            todo += kids.get(n, [])
    return out


def stops(directory=STATE / "stop"):
    try:
        return [f.name for f in Path(directory).iterdir()]
    except OSError:
        return []


_builds = {}  # task id -> the cargo job as last seen, for its crate count when it ends


def tick(known, last, dt, owners=None, crates=None):
    """One report. KNOWN holds the task ids reported, LAST their last CPU ticks; returns the number
    of jobs running."""
    procs = scan()
    skip = explicit_pids() | tracked_pids(procs)
    owners = {} if owners is None else owners  # task id -> agent id, decided once per job
    crates = {} if crates is None else crates  # task id -> the crates its job compiled so far
    parents = build_parents(procs)
    current, builds = {}, {}  # task id -> job
    for j in jobs(procs):
        if not j["pids"] & skip:
            tid = parents.get(j["ppid"])
            (builds if tid else current)[tid or job_id(j)] = j
    for name in stops():
        if job := current.get(name) or builds.get(name):
            try:
                os.kill(job["pid"], signal.SIGTERM)
            except OSError:
                pass
        try:
            (STATE / "stop" / name).unlink()
        except OSError:
            pass
    for tid, job in current.items():
        cpu = max(0.0, (job["ticks"] - last.get(tid, job["ticks"])) / HZ / dt * 100) if dt else 0.0
        last[tid] = job["ticks"]
        if tid not in owners:
            owners[tid] = attribute(job, procs)
        if tid not in known:
            known.add(tid)
            door("start", tid, "heavy", f"{job['kind']}: {job['what']}", "pid", str(job["pid"]),
                 "owner", owners[tid])
        seen = crates.setdefault(tid, set())
        fields = ["step", phase(job, procs, seen), "note", note(job, cpu, owners[tid])]
        if job["kind"] == "cargo" and seen:
            _builds[tid] = job
            fields += ["progress", json.dumps(progress(seen, compiling(job, procs), past_totals(job)))]
        door("update", tid, *fields)
    for tid, job in builds.items():
        if tid not in owners:
            owners[tid] = attribute(job, procs)
            if owners[tid]:
                door("update", tid, "owner", owners[tid])
    cmds = tracked_cmds(procs)
    for tid, proc in cmds.items():  # a command an agent runs is that agent's: Live folds it into the agent's row
        if tid not in owners:
            owners[tid] = attribute(proc, procs)
            if owners[tid]:
                door("update", tid, "owner", owners[tid])
    for tid in known - current.keys():
        known.discard(tid)
        last.pop(tid, None)
        if (job := _builds.pop(tid, None)) and crates.get(tid):
            remember_total(job, len(crates[tid]))
        door("end", tid, "done", json.dumps({"message": "finished"}))
    for tid in owners.keys() - current.keys() - builds.keys() - cmds.keys():
        del owners[tid]
    for tid in crates.keys() - current.keys():
        del crates[tid]
    return len(current) + len(builds) + len(cmds)


def loop():
    known, last, owners, crates, before, swept = set(), {}, {}, {}, time.monotonic(), 0.0
    while True:
        now = time.monotonic()
        if now - swept >= SWEEP:
            door("sweep")
            swept = now
        try:
            busy = tick(known, last, now - before, owners, crates)
        except Exception as e:  # a bad process must not stop the service
            print(f"heavy: {e}", file=sys.stderr, flush=True)
            busy = 0
        before = now
        time.sleep(TICK if busy else IDLE)


if __name__ == "__main__":
    if sys.argv[1:] == ["once"]:
        for j in jobs(scan()):
            print(json.dumps({k: (sorted(v) if isinstance(v, set) else v) for k, v in j.items()}))
    elif sys.argv[1:] == ["loop"]:
        loop()
    else:
        sys.exit(__doc__)
