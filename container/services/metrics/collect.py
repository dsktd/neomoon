"""metrics: what the host writes of its systemd units and of its daily clean, into the metrics store.

  collect.py loop    every 5 minutes (METRICS_EVERY, seconds)
  collect.py once    one pass
  collect.py check   exits 1 and names what is not there

From host/status.json (bin/neom-host), at the time of that reading, label `unit` (the name without `neomoon-`, `.service` and
the hash of a session of 2.0), kept for 30 days:

    unit_memory_bytes   of a unit that runs
    unit_cpu_s          CPU seconds since the reading before; no row when it used none
    unit_restarts       restarts by systemd itself since the reading before; no row without one
    unit_failed         1 while it is failed; no row otherwise

From host/clean.jsonl (bin/claude-disk-hygiene), a row each per run, at its end, without labels, kept for 90 days:

    clean_freed_bytes, clean_worktrees_removed, clean_worktrees_kept, clean_s

units.json beside the store has the last reading and the last run that are in, so none goes in twice. It is written before
the rows are, and put back when they do not get in: what is cut off between the two loses one reading and doubles none.
"""

import json
import os
import re
import sys
import time
from collections import defaultdict
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parents[2]), "/opt/neomoon"]  # container/ in the repo, /opt/neomoon deployed
import neomoon_findings as shared  # noqa: E402

del sys.path[:2]

HOST = Path(shared.services_dir()) / "host"
STATE = Path(shared.metrics_db()).with_name("units.json")
EVERY = float(os.environ.get("METRICS_EVERY") or 300)
RUN = {
    "clean_freed_bytes": "freed",
    "clean_worktrees_removed": "worktrees_removed",
    "clean_worktrees_kept": "worktrees_kept",
    "clean_s": "seconds",
}


def read(path):
    """The record in PATH; empty for one that is missing or half there."""
    try:
        found = json.loads(path.read_text())
    except (OSError, ValueError):
        return {}
    return found if isinstance(found, dict) else {}


def runs():
    """The records of clean.jsonl; a line that is half there comes with a later pass."""
    try:
        lines = (HOST / "clean.jsonl").read_text(errors="replace").splitlines()
    except OSError:
        return
    for line in lines:
        try:
            run = json.loads(line)
        except ValueError:
            continue
        if isinstance(run, dict) and isinstance(run.get("ts"), int):
            yield run


def since(now, before):
    """What a counter rose by since it was BEFORE; one that is lower began again."""
    return now - before if now >= before else now


def units(reading, before):
    """The rows of READING, and its counters {unit: [run, cpu_ns, restarts]}. BEFORE are the counters so far, None at the first
    reading, from which there is no difference yet. Sessions of one name, as while one replaces another, are summed."""
    sums, counters = defaultdict(float), dict(before or {})
    for unit in reading:
        if "cpu_ns" not in unit:  # a timer, or a unit of another name: systemd was not asked for its numbers
            continue
        name = re.sub(r"^neomoon-|(-[0-9a-f]{16})?\.service$", "", unit["unit"])
        if unit["memory"] is not None:
            sums["unit_memory_bytes", name] += unit["memory"]
        if unit["failed"]:
            sums["unit_failed", name] = 1
        run, cpu, restarts = unit["run"], unit["cpu_ns"] or 0, unit["restarts"] or 0
        old_run, old_cpu, old_restarts = counters.get(unit["unit"], (run, 0, 0))
        counters[unit["unit"]] = [run, cpu, restarts]
        if before is None:
            continue
        # each start counts its CPU time from nothing, and may have passed the old count already
        if used := since(cpu, old_cpu if run == old_run else 0):
            sums["unit_cpu_s", name] += used / 1e9
        if again := since(restarts, old_restarts):
            sums["unit_restarts", name] += again
    return [(metric, value, {"unit": name}) for (metric, name), value in sums.items()], counters


def save(state):
    new = STATE.with_suffix(".new")
    new.write_text(json.dumps(state))
    new.replace(STATE)


def put(state, new, rows, ts, keep_days):
    """Record ROWS; the state that holds then, STATE itself when they are not in."""
    save(new)
    if shared.record(rows, ts, keep_days):
        return new
    save(state)
    return state


def once():
    state, now = read(STATE), time.time()
    for run in sorted(runs(), key=lambda run: run["ts"]):
        if state.get("clean", 0) < run["ts"] <= now:
            rows = [(metric, run[key], {}) for metric, key in RUN.items() if isinstance(run.get(key), (int, float))]
            before, state = state, put(state, state | {"clean": run["ts"]}, rows, run["ts"], 90)
            if state is before:
                return  # the store does not take any now: the next pass begins with this run
    status = read(HOST / "status.json")
    if state.get("ts", 0) < status.get("ts", 0) <= now:
        rows, counters = units(status["units"], state.get("units"))
        if rows:  # without one systemd did not answer
            put(state, state | {"ts": status["ts"], "units": counters}, rows, status["ts"], 30)


def missing():
    lacks = [] if os.access(HOST, os.R_OK | os.X_OK) else [f"{HOST}, to read"]
    return lacks + ([] if os.access(STATE.parent, os.W_OK) else [f"{STATE.parent}, to write"])


def main(argv):
    if argv[1:] == ["check"]:
        sys.exit(f"metrics: missing: {'; '.join(lacks)}" if (lacks := missing()) else 0)
    if argv[1:] == ["once"]:
        sys.exit(once())
    if argv[1:] != ["loop"]:
        sys.exit(__doc__)
    while True:
        try:
            once()
        except Exception as e:  # a bad pass is logged; the next one tries again
            print(f"metrics: {type(e).__name__}: {e}", file=sys.stderr, flush=True)
        time.sleep(EVERY)


if __name__ == "__main__":
    main(sys.argv)
