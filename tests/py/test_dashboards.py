"""The Grafana pages: every SQL panel runs on the tables their writers make, and every link leads to a page.

Run it from tests/py: `python3 -m unittest test_dashboards.py`. DASH_DB names a copy of
usage.sqlite to run the usage panels on real rows instead.
"""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SERVICES = ROOT / "container/services"
sys.path[:0] = [str(ROOT / "container"), str(SERVICES / "budget-governor"), str(SERVICES / "agentstats")]
import collect
import governor
import neomoon_findings

GRAPHS = SERVICES / "graphs"
PAGES = {p.stem: json.loads(p.read_text()) for p in (GRAPHS / "dashboards").rglob("*.json")}
DAY = 86400


def usage_db(path):
    """usage.sqlite as import.nu makes it, with a row for each panel."""
    if os.environ.get("DASH_DB"):
        shutil.copy(os.environ["DASH_DB"], path)
        return
    empty = path.parent / "empty"
    empty.mkdir()
    (empty / "agents.json").write_text("[]")
    subprocess.run(
        ["nu", str(SERVICES / "usage-db/import.nu"), str(empty / "usage.jsonl"), str(path), "--projects", str(empty)],
        check=True,
        capture_output=True,
        env={**os.environ, "USAGE_AGENTS_JSON": str(empty / "agents.json"), "USAGE_REPAIRS": str(empty / "repairs"), "USAGE_EXTRA_ROOTS": ""},
    )
    now = int(time.time())
    con = sqlite3.connect(path)
    con.execute(governor.SCHEMA)
    con.execute(
        "insert into governor values (?, 9, 13, 63, 2, 1, 0.2, ?, 'steady', ?, 0, 95)", (now, now + 6 * DAY, now - DAY)
    )
    con.execute("insert into mode_history values (?, 'normal', 'normal', 0, 2, 'mode', 0, 9, 63)", (now - 60,))
    con.execute("insert into repairs (id, woke_at, broken, outcome) values ('r', ?, 'editor', 'fixed')", (now,))
    con.executemany(
        "insert into messages (id, ts, session_id, agent_id, agent_type, model, input_tokens, output_tokens,"
        " cache_creation_input_tokens, cache_creation_1h_input_tokens, cache_read_input_tokens)"
        " values (?, ?, 's', ?, ?, 'claude-opus-5-6', 1000, 1000, 0, 0, 0)",
        [("m1", now - 600, None, None), ("m2", now - 600, "a", "neomoon:implementer"), ("m3", now, "a", "neomoon:implementer")],
    )
    con.commit()
    con.close()


def agents_db(path):
    now = int(time.time())
    con = sqlite3.connect(path)
    con.executescript(collect.SCHEMA)
    con.execute("insert into runs values ('a', 'agent', ?, ?, 'done')", (now - 600, now))
    con.execute("insert into error_states values (?, 'open', 1)", (now,))
    con.execute("insert into errors values ('e', 'service', ?, ?, 1)", (now, now))
    con.commit()
    con.close()


def metrics_db(path):
    con = sqlite3.connect(path)
    con.executescript(neomoon_findings.METRICS_SCHEMA)
    rows = [(n, '{"daemon": "stable"}') for n in ("emacs_freezes", "emacs_cpu_pct", "emacs_rss_mb")]
    rows += [("disk_free_pct", "{}"), ("land_outcome", '{"state": "landed"}')]
    rows += [("batch_outcome", '{"state": "passed"}'), ("batch_waiting_s", "{}")]
    rows += [(n, '{"unit": "errwatch"}') for n in ("unit_memory_bytes", "unit_cpu_s", "unit_restarts", "unit_failed")]
    rows += [("clean_freed_bytes", "{}")]
    con.executemany("insert into metrics values (strftime('%s','now'), ?, ?, 1)", rows)
    con.commit()
    con.close()


class Dashboards(unittest.TestCase):
    def test_every_query_answers(self):
        with tempfile.TemporaryDirectory() as tmp:
            cons = {}
            for name, make in (("usage", usage_db), ("agents", agents_db), ("metrics", metrics_db)):
                path = Path(tmp) / f"{name}.sqlite"
                make(path)
                cons[name] = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
                self.addCleanup(cons[name].close)
            now = int(time.time() * 1000) + 1000
            for page, dashboard in PAGES.items():
                for panel in dashboard["panels"]:
                    for target in panel["targets"]:
                        if "queryText" not in target:
                            continue  # the status service's JSON
                        with self.subTest(page=page, panel=panel["title"]):
                            self.assertEqual(target["queryText"], target["rawQueryText"])
                            text = target["queryText"].replace("$__from", str(now - 7 * DAY * 1000))
                            cursor = cons[target["datasource"]["uid"]].execute(text.replace("$__to", str(now)))
                            self.assertTrue(cursor.fetchall(), "no rows")
                            if target["queryType"] == "time series":
                                self.assertEqual(cursor.description[0][0], "time")

    def test_links_lead_to_a_page(self):
        texts = [json.dumps(PAGES), (ROOT / "container/channels/neomoon/skills/neomoon/reference/services.md").read_text()]
        for uid in re.findall(r"/graphs/d/([\w-]+)", " ".join(texts)):
            self.assertIn(uid, [d["uid"] for d in PAGES.values()])
        home = re.search(r"HOME_DASHBOARD_PATH=\$here/(\S+)", (GRAPHS / "run").read_text())[1]
        self.assertTrue((GRAPHS / home).is_file(), home)


if __name__ == "__main__":
    unittest.main()
