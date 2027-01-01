"""Shared by the gauge and notifier scripts: the run record, the alarm, the registry loader, the finding ids
and the metrics store.

Stdlib only. Each checker passes its role name; nothing else differs between them.

As a command, `neomoon_findings.py metric <name> <value> [<key>=<value> ...]` (the `neomoon-metric` shim) records one metric.
"""

import errno
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

MB = 1024 * 1024


def services_dir():
    return os.environ.get("CLAUDE_SERVICES_DIR") or os.path.expanduser(
        "~/claude/.services"
    )


def edge_domain(edge_dir):
    """The edge's host name: NEOMOON_EDGE_DOMAIN (the host option), else the first line of
    `edge_dir`/domain (the per-host file); neither: "" (the edge is off)."""
    domain = os.environ.get("NEOMOON_EDGE_DOMAIN", "")
    if not domain:
        try:
            lines = (Path(edge_dir) / "domain").read_text().splitlines()
            domain = lines[0].strip() if lines else ""
        except OSError:
            pass
    # a host name only: it lands in links, a Caddyfile and the identity prompt
    label = r"[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?"
    return domain if re.fullmatch(rf"(?i){label}(\.{label})+", domain) else ""


def launcher(checkout):
    """The launcher's tree: the tools `checkout`, else its read-only mount ($NEOMOON_LAUNCHER) on a
    fresh install. The rule of Emacs's `neomoon-launcher-dir'."""
    return Path(checkout) if os.path.isdir(checkout) else Path(os.environ.get("NEOMOON_LAUNCHER") or "/opt/neomoon-launcher")


def bus_send(to, alarm, msg):
    """The alarm into the bus inbox of `to`; a failure is one stderr line, never fatal."""
    try:
        subprocess.run(
            ["neom-msg", "send", to, alarm, msg],
            check=True,
            capture_output=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError) as e:
        print(f"neom-msg send {to} {alarm} failed: {e}", file=sys.stderr)


def notify(role, count):
    bus_send("manager", role, f"{role}: {count} findings; run bin/claude-{role}")


def notify_mechanic(count):
    """Findings of the gauge's daily run in the mechanic's own container: a repair wake for the mechanic."""
    bus_send("mechanic", "repair", f"gauge: {count} findings in the daily run; run the gauge")


def load_registry(bin_dir):
    """The claude-registry script of `bin_dir`, loaded as a module."""
    path = os.path.join(bin_dir, "claude-registry")
    loader = importlib.machinery.SourceFileLoader("claude_registry", path)
    module = importlib.util.module_from_spec(
        importlib.util.spec_from_loader(loader.name, loader)
    )
    loader.exec_module(module)
    return module


def run_source(argv, extra=()):
    """Value of --source (cron|manual|test, plus `extra`); manual when absent."""
    if "--source" not in argv:
        return "manual"
    i = argv.index("--source")
    value = argv[i + 1] if i + 1 < len(argv) else ""
    allowed = ("cron", "manual", "test", *extra)
    if value not in allowed:
        raise SystemExit(f"--source must be one of {', '.join(allowed)}")
    return value


def finding_id(role, line):
    """Stable id of a finding: a hash of the role and its `check: message` line."""
    return hashlib.sha1(f"{role}|{re.sub(r'\d+', '#', line)}".encode()).hexdigest()[:10]


def record_run(role, path, findings, checks, source):
    """Append one run row to the jsonl at `path`; keep the last 2000 rows once it passes 1 MB."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    row = {
        "ts": int(time.time()),
        "findings": len(findings),
        "checks": checks,
        "ids": [finding_id(role, x) for x in findings],
        "source": source,
    }
    with open(path, "a") as f:
        f.write(json.dumps(row) + "\n")
    if os.path.getsize(path) > MB:
        with open(path) as f:
            keep = f.readlines()[-2000:]
        with open(path, "w") as f:
            f.writelines(keep)


METRICS_SCHEMA = """
create table if not exists metrics (ts integer, name text, labels text, value real);
create index if not exists metrics_name_ts on metrics (name, ts);
"""
_metrics_failed = False


def metrics_db():
    return os.environ.get("NEOMOON_METRICS_DB") or os.path.join(services_dir(), "metrics", "metrics.sqlite")


def record(rows, ts=None, keep_days=90):
    """Append (name, value, labels) ROWS to metrics.sqlite, the one store Grafana's metrics datasource reads;
    rows of a name older than KEEP_DAYS go. Where the store cannot be written, as in a role's sandbox, they go to metrics.jsonl in
    the merge queue's folder, from which the service errwatch takes them. Never raises: a failure is one stderr line per
    process. Whether they are in the store."""
    import sqlite3  # here: the host's python3 may be the minimal one, without it, and dev/batch runs there

    global _metrics_failed
    ts = int(ts or time.time())
    try:
        rows = [(ts, n, json.dumps(labels or {}, sort_keys=True), float(v)) for n, v, labels in rows if v is not None]
        os.makedirs(os.path.dirname(metrics_db()), exist_ok=True)
        con = sqlite3.connect(metrics_db(), timeout=5)
        try:
            con.execute("pragma journal_mode=wal")
            con.executescript(METRICS_SCHEMA)
            with con:
                con.executemany("insert into metrics values (?,?,?,?)", rows)
                con.executemany("delete from metrics where name = ? and ts < ?", {(r[1], ts - keep_days * 86400) for r in rows})
        finally:
            con.close()
        return True
    except (OSError, sqlite3.Error, TypeError, ValueError) as e:
        if isinstance(e, OSError) and e.errno == errno.EROFS:
            try:
                with open(os.path.join(services_dir(), "neomoon/merge-queue/metrics.jsonl"), "a") as f:
                    f.write("".join(json.dumps(row) + "\n" for row in rows))
                return False
            except OSError:
                pass
        if not _metrics_failed:
            print(f"metrics: {e}", file=sys.stderr)
        _metrics_failed = True
        return False


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) < 3 or a[0] != "metric" or not all("=" in x for x in a[3:]):
        sys.exit("usage: neomoon-metric <name> <value> [<key>=<value> ...]")
    record([(a[1], a[2], dict(x.split("=", 1) for x in a[3:]))])
