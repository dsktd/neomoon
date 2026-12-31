"""Tests of the cockpit sampler in container/services/errwatch/watch.py."""

from loadbin import load
import json
import os
import sqlite3
import tempfile

import tmpsafe  # noqa: F401, I001
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "container/services/errwatch/watch.py"
watch = load("errwatch_watch", SCRIPT)
collect = load("agentstats_collect", SCRIPT.parents[1] / "agentstats/collect.py")


class Metrics(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        watch.SERVICES = self.tmp
        for d in ("emacs", "claude-neomacs"):
            (self.tmp / d).mkdir()
        self.db = self.tmp / "metrics.sqlite"
        os.environ["NEOMOON_METRICS_DB"] = str(self.db)
        self.state = {}

    def tearDown(self):
        del os.environ["NEOMOON_METRICS_DB"]

    def stall(self, slot, seconds, kind="stall"):
        with (self.tmp / "emacs/errors.jsonl").open("a") as f:
            f.write(json.dumps({"kind": kind, "slot": slot, "message": f"stall of {seconds}s, top: x"}) + "\n")

    def series(self, name, label):
        """{ts: value} of a series for one label value (daemon or state)."""
        q = ("select ts, value from metrics where name = ?"
             " and ? in (json_extract(labels, '$.daemon'), json_extract(labels, '$.state')) order by rowid")
        return dict(sqlite3.connect(self.db).execute(q, (name, label)).fetchall())

    def test_freezes_by_editor_and_error_states(self):
        self.stall("a", 9.0)  # before the first sample: not counted
        watch.metrics(self.state, 1000, {})
        for slot, seconds in (("a", 0.7), ("a", 1.5), ("b", 0.6)):
            self.stall(slot, seconds)
        self.stall("a", 5.0, kind="timer")
        seen = {"a": {"sent": True}, "b": {"warning": True}, "c": {"sent": False}}
        watch.metrics(self.state, 1060, seen)
        self.assertEqual(self.series("emacs_freezes", "stable"), {1000: 0.0, 1060: 2.0})
        self.assertEqual(self.series("emacs_max_freeze_s", "stable"), {1000: 0.0, 1060: 1.5})
        self.assertEqual(self.series("emacs_freezes", "dev"), {1000: 0.0, 1060: 1.0})
        self.assertEqual([self.series("errwatch_errors", k)[1060] for k in ("alarmed", "warning", "held")], [1.0, 1.0, 1.0])

    def test_collected_states_are_the_watchs(self):
        now = 10 * 86400
        watch.REPO = self.tmp  # no repository: no fix commit
        seen = {k: {"id": k, "source": "journal", "line": k, "first": 0, "last": last}
                for k, last in (("old", now - 25 * 3600), ("new", now - 7 * 3600))}
        watch.heal(self.state, seen, now)
        (self.tmp / "errwatch").mkdir()
        (self.tmp / "errwatch/state.json").write_text(json.dumps({"seen": seen}))
        collect.SERVICES = self.tmp
        con = sqlite3.connect(":memory:")
        con.executescript(collect.SCHEMA)
        collect.errors(con, now)
        self.assertEqual(dict(con.execute("select state, n from error_states")), {"open": 1, "resolved": 1})

    def test_once_a_minute(self):
        watch.metrics(self.state, 1000, {})
        watch.metrics(self.state, 1030, {})
        self.assertEqual(list(self.series("emacs_freezes", "stable")), [1000])


if __name__ == "__main__":
    unittest.main()
