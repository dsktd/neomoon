"""Tests of the stage-feed mapping functions (sources to stage topics)."""

import isolate  # noqa: F401, I001
from loadbin import load
import json
import tempfile
import time
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

SRC = Path(__file__).resolve().parents[2] / "container/services/stage-feed/feed.py"
f = load("feed", SRC)


class OntrackTest(unittest.TestCase):
    RESET = datetime(2026, 12, 5, 20).timestamp()  # Saturday, 100 h after NOW
    NOW = RESET - 100 * 3600

    def week(self, used, rate):
        week = {"used": used, "last_24h_per_hour": rate, "resets_at": self.RESET}
        return f.ontrack_topics({"seven_day": week}, self.NOW)["stage.budget.ontrack"]

    def test_verdicts(self):
        self.assertEqual(self.week(10, 0.9)["verdict"], "on track")  # 100% at the deadline
        self.assertEqual(self.week(10, 0.79)["verdict"], "under")  # 89%
        self.assertEqual(self.week(10, 0.95)["verdict"], "on track")  # 105%, 5.3 h early
        self.assertEqual(self.week(10, 1.05)["verdict"], "too fast")  # 115%
        self.assertEqual(self.week(10, 0.9)["projected"], 100)

    def test_runs_out_only_when_more_than_6h_early(self):
        # 90 points left at 1.0/h: 100% 90 h in, 10 h before the reset.
        near = self.week(10, 0.95)
        self.assertEqual((near["runs_out"], near["exhausted_at"]), (None, None))
        slow = self.week(10, 1.0)  # 100% 90 h in, 10 h early
        self.assertEqual((slow["verdict"], slow["runs_out"]), ("too fast", "Sat 10:00"))
        fast = self.week(10, 2.0)  # 45 h in, 55 h early
        self.assertEqual((fast["verdict"], fast["runs_out"]), ("too fast", "Thu 13:00"))
        self.assertEqual(fast["exhausted_at"], self.NOW + 45 * 3600)

    def test_no_forecast(self):
        self.assertEqual(f.ontrack_topics({}, self.NOW), {})
        self.assertEqual(f.ontrack_topics({"seven_day": {"used": 1}}, self.NOW), {})

    def test_the_file_unless_usage_db_is_dead(self):
        week = {"used": 10, "last_24h_per_hour": 1, "resets_at": time.time() + 3600}
        with tempfile.TemporaryDirectory() as d, mock.patch.object(f, "FORECAST", Path(d) / "forecast.json"):
            self.assertEqual(f.read_forecast(), {})
            f.FORECAST.write_text('{"now": 1, "se')
            self.assertEqual(f.read_forecast(), {})
            for age, topics in ((0, ["stage.budget.ontrack"]), (700, [])):
                f.FORECAST.write_text(json.dumps({"now": time.time() - age, "seven_day": week}))
                self.assertEqual(list(f.read_forecast()), topics)


class UsageTest(unittest.TestCase):
    def test_fractions(self):
        self.assertEqual(f.usage_topics(9.0, 26.0), {"stage.usage.7d": 0.09, "stage.usage.5h": 0.26})

    def test_missing_and_clamped(self):
        self.assertEqual(f.usage_topics(120, None), {"stage.usage.7d": 1.0})

    def test_days(self):
        self.assertEqual(f.days_topic([5.0, 31.0]), {"stage.usage.7d_days": [0.05, 0.31]})
        self.assertEqual(f.days_topic([]), {})


class BudgetTest(unittest.TestCase):
    def test_state(self):
        out = f.budget_topics({"target_used": 6.91, "actual_used": 9.0, "slots": 3, "agents": 6,
                               "target_agents": 9, "reason": "x", "advice": "+3 slots"})
        self.assertEqual(out, {"stage.budget.target": 0.069, "stage.budget.actual": 0.09,
                               "stage.budget.slots": 3, "stage.budget.agents": 6,
                               "stage.budget.target_agents": 9, "stage.budget.advice": "+3 slots"})

    def test_empty(self):
        self.assertEqual(f.budget_topics({"slots": None}), {})


class AgentTest(unittest.TestCase):
    A = {"id": "a1", "title": "t", "model": "m", "started": 100, "step": "Bash"}

    def test_list(self):
        out = f.agents_topics([self.A], 230)
        self.assertEqual(out["stage.agents.running"], 1)
        self.assertEqual(out["stage.agents.list"],
                         [{"id": "a1", "title": "t", "model": "m", "elapsed": 120, "step": "Bash"}])

    def test_list_fits_the_bus(self):
        many = [{**self.A, "id": f"a{i}", "title": "x" * 80, "started": i} for i in range(20)]
        rows = f.agents_topics(many, 100)["stage.agents.list"]
        self.assertLessEqual(len(json.dumps(rows)), 500)
        self.assertEqual(rows[0]["id"], "a19")
        self.assertEqual(len(rows[0]["title"]), 40)

    def test_tail(self):
        lines = [json.dumps({"cwd": "/old", "type": "user"}),
                 json.dumps({"cwd": "/w", "type": "assistant",
                             "message": {"content": [{"type": "tool_use", "name": "Edit"}]}}),
                 "{bad"]
        self.assertEqual(f.transcript_tail(lines), "Edit")


class ChangedTest(unittest.TestCase):
    def test_only_changes(self):
        self.assertEqual(f.changed({"a": 1, "b": [1]}, {"a": 1, "b": [2], "c": 0}), {"b": [2], "c": 0})


if __name__ == "__main__":
    unittest.main()
