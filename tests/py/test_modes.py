"""The mode_history, agent_runs and events writes of the usage-db service."""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

USAGE_DB = Path(__file__).resolve().parents[2] / "container/services/usage-db"
sys.path.insert(0, str(USAGE_DB))
import forecast

HOUR = 3600


class Project(unittest.TestCase):
    def test_a_busy_evening_is_not_the_whole_week(self):
        end, full = forecast.project(3, 2 / 3, 8 / 24, 156)  # 12-31: red with 97% left
        self.assertAlmostEqual(end, 63)
        self.assertIsNone(full)

    def test_a_run_that_empties_the_limit_is_seen(self):
        self.assertEqual(forecast.project(80, 2, 0.5, 30), (131, 10))  # within the day
        self.assertEqual(forecast.project(40, 1, 1, 100), (140, 60))  # after it
        self.assertEqual(forecast.project(100, 0, 0, 5), (100, 0))


class ProposeMode(unittest.TestCase):
    def mode(self, used, proj, hours, current="normal"):
        return forecast.propose_mode({"used7": used, "proj7": proj, "h7": hours}, current, 0, HOUR)

    def test_a_projection_holds_only_over_the_pace_line(self):
        self.assertEqual(self.mode(7, 210, 151), "frugal")  # 12-31: the line is at 9.6
        self.assertEqual(self.mode(7, 210, 151, "hold"), "frugal")
        self.assertEqual(self.mode(12, 210, 151), "hold")

    def test_a_week_nearly_used_up_holds(self):
        self.assertEqual(self.mode(95, 95, 0.1), "hold")


class RecordMode(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.db = str(Path(tmp.name) / "usage.sqlite")

    def record(self, now, mode="normal", slots=2):
        forecast.record_mode(
            self.db, now, mode, "normal", False, slots, "r", 10, 20, 60
        )

    def rows(self):
        con = sqlite3.connect(self.db)
        self.addCleanup(con.close)
        return con.execute("select ts, mode, slots from mode_history").fetchall()

    def test_first_call_creates_the_table_and_a_row(self):
        self.record(1000)
        self.assertEqual(self.rows(), [(1000, "normal", 2)])

    def test_unchanged_state_is_not_repeated_within_the_hour(self):
        self.record(1000)
        self.record(1000 + HOUR - 1)
        self.assertEqual(len(self.rows()), 1)

    def test_heartbeat_after_an_hour(self):
        self.record(1000)
        self.record(1000 + HOUR)
        self.assertEqual(len(self.rows()), 2)

    def test_a_change_is_recorded_at_once(self):
        self.record(1000)
        self.record(1010, mode="frugal", slots=1)
        self.assertEqual(self.rows(), [(1000, "normal", 2), (1010, "frugal", 1)])


@unittest.skipUnless(shutil.which("nu"), "nu not available")
class ImportAgents(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.db = self.dir / "usage.sqlite"
        (self.dir / "usage.jsonl").write_text("")
        (self.dir / "projects").mkdir()
        self.agents = self.dir / "agents.json"

    def test_no_samples_file_keeps_the_count_of_its_lines(self):
        (self.dir / "usage.jsonl").write_text('{"ts": 1000}\n')
        self.run_import([])
        (self.dir / "usage.jsonl").unlink()  # 2.0's sandbox has none; the container goes on from the count
        self.run_import([])
        self.assertEqual(self.query("select value from meta where key = 'lines'"), [(1,)])

    def run_import(self, runs):
        self.agents.write_text(runs if isinstance(runs, str) else json.dumps(runs))
        done = subprocess.run(
            [
                "nu",
                str(USAGE_DB / "import.nu"),
                str(self.dir / "usage.jsonl"),
                str(self.db),
                "--projects",
                str(self.dir / "projects"),
            ],
            capture_output=True,
            text=True,
            check=False,
            env={**os.environ, "USAGE_AGENTS_JSON": str(self.agents)},
        )
        self.assertEqual(done.returncode, 0, done.stderr)

    def query(self, sql):
        con = sqlite3.connect(self.db)
        self.addCleanup(con.close)
        return con.execute(sql).fetchall()

    @staticmethod
    def run_of(sid, state):
        return {
            "sessionId": sid,
            "name": "w",
            "kind": "background",
            "cwd": "/x",
            "startedAt": 1_700_000_000_000,
            "state": state,
            "pid": 7,
        }

    def test_first_import_only_backfills(self):
        self.run_import([self.run_of("a", "done")])
        self.assertEqual(
            self.query("select session_id, state, started_at from agent_runs"),
            [("a", "done", 1_700_000_000)],
        )
        self.assertEqual(self.query("select * from events"), [])

    def test_new_run_and_state_changes_become_events(self):
        self.run_import([self.run_of("a", "done")])
        self.run_import([self.run_of("a", "done"), self.run_of("b", "working")])
        self.run_import([self.run_of("a", "done"), self.run_of("b", "failed")])
        self.assertEqual(
            self.query("select source, kind, session_id from events order by rowid"),
            [("agents", "started", "b"), ("agents", "failed", "b")],
        )
        self.assertEqual(
            self.query("select state from agent_runs where session_id = 'b'"),
            [("failed",)],
        )

    def test_unavailable_agents_leave_the_tables_alone(self):
        self.run_import([self.run_of("a", "done")])
        for answer in ("not json", "{}"):
            with self.subTest(answer=answer):
                self.run_import(answer)
                self.assertEqual(self.query("select count(*) from agent_runs"), [(1,)])

    def test_another_roles_session_is_named_after_its_folder(self):
        root = self.dir / "mechanic-claude"
        folder = root / "projects/-home-role"
        folder.mkdir(parents=True)
        record = {
            "type": "assistant",
            "timestamp": "2026-12-30T00:00:00Z",
            "sessionId": "s1",
            "message": {"id": "m1", "model": "claude-opus-5", "usage": {"output_tokens": 5}},
        }
        (folder / "s1.jsonl").write_text(json.dumps(record) + "\n")
        (folder / "empty.jsonl").write_text("{}\n")
        with unittest.mock.patch.dict(os.environ, USAGE_EXTRA_ROOTS=str(root)):
            self.run_import([])
        self.assertEqual(
            self.query("select session_id, name, kind, started_at from agent_runs"),
            [("s1", "mechanic", "external", 1798588800)],
        )


if __name__ == "__main__":
    unittest.main()
