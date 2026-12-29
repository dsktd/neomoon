"""Tests of the budget governor: the advice from the forecast, and when it wakes the manager."""

import isolate  # noqa: F401, I001
from loadbin import load
import json
import os
import sqlite3
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

SRC = Path(__file__).resolve().parents[2] / "container/services/budget-governor/governor.py"
g = load("governor", SRC)

NOW = 1_000_000
TOP = {"id": 7, "title": "Fix it", "agent": "implementer", "brief": "Do it", "go": False}


def forecast(slots=3, **kw):
    return {"slots": slots, "series": [{"ts": NOW - 60}], "five_hour": None,
            "agent_slot": {"seven_day_per_hour": 0.27},
            "seven_day": {"used": 66.0, "resets_at": NOW + 42 * 3600, "hours_left": 42.0,
                          "projected_at_reset": 77.4}, **kw}


class GovernorTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir, self.sent = Path(tmp.name), []
        (self.dir / "usage-db").mkdir()
        self.world = {"read_forecast": forecast(), "count_agents": {"manager": 1}, "queue_top": TOP, "gaming": None}
        patches = [mock.patch.object(g, "DIR", self.dir), mock.patch.object(g, "SERVICES", self.dir),
                   mock.patch.object(g, "alarm", lambda text, kind="budget": self.sent.append((kind, text))),
                   mock.patch.object(g.shutil, "disk_usage", lambda _: mock.Mock(free=self.world.get("free", 5e11)))]
        patches += [mock.patch.object(g, k, lambda k=k: self.world[k]) for k in list(self.world)]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)

    def run_once(self, **world):
        """The alarms of one pass in the world changed by WORLD."""
        self.world.update(world)
        self.sent.clear()
        self.out = g.once(NOW)
        return list(self.sent)

    def test_free_slots_are_the_forecasts_less_the_agents(self):
        ((kind, text),) = self.run_once()
        head, body = text.split("\n", 1)
        self.assertEqual((kind, head), ("budget", "+2 slots (the week ends at 77% as is); next: #7 Fix it"))
        self.assertEqual(json.loads(body)["brief"], "Do it")
        self.assertEqual((self.out["slots"], self.out["target_agents"], self.out["target_used"]), (2, 3, 75.0))

    def test_more_agents_than_slots_is_steady(self):
        self.assertEqual(self.run_once(count_agents={"manager": 4, "mechanic": 1}), [])
        self.assertEqual((self.out["slots"], self.out["agents"]), (0, 5))
        self.assertTrue(self.out["advice"].startswith("steady"))

    def test_wakes_only_when_more_is_free_than_was_told(self):
        self.assertEqual(len(self.run_once()), 1)
        self.assertEqual(self.run_once(), [])  # declined: not asked again
        self.assertEqual(self.run_once(count_agents={"manager": 2}, queue_top={**TOP, "id": 8}), [])  # it started one
        self.assertEqual(self.run_once(count_agents={"manager": 3}), [])
        self.assertEqual(len(self.run_once(count_agents={"manager": 2})), 1)  # one ended

    def test_an_empty_queue_is_quiet_until_it_has_an_entry(self):
        self.assertEqual(self.run_once(queue_top=None), [])
        self.assertEqual(len(self.run_once(queue_top=TOP)), 1)

    def test_holds(self):
        self.assertEqual(self.run_once(gaming="game running"), [])
        self.assertEqual((self.out["slots"], self.out["advice"]), (0, "hold (game running)"))
        self.assertEqual(self.run_once(gaming=None, free=5e10), [])
        self.assertIn("disk 50 GB", self.out["hold"])
        self.assertEqual(len(self.run_once(free=5e11)), 1)  # the hold is over

    def test_no_usable_forecast_is_quiet_and_keeps_what_was_told(self):
        self.run_once()
        week = forecast()["seven_day"]
        for fc in (None, {"error": "no samples"}, forecast(series=[{"ts": NOW - 3 * 3600}]),
                   forecast(seven_day={**week, "hours_left": 0.0})):
            self.assertEqual(self.run_once(read_forecast=fc), [])
            self.assertIsNone(self.out)
        self.assertEqual(self.run_once(read_forecast=forecast()), [])

    def test_a_live_5h_window_is_told_once(self):
        fc = forecast(slots=0, five_hour={"resets_at": 2000})
        self.assertEqual([k for k, _ in self.run_once(read_forecast=fc)], ["usage-limit"])
        self.assertEqual(self.run_once(), [])

    def test_a_row_for_the_dashboard(self):
        self.run_once()
        with sqlite3.connect(self.dir / "usage-db/usage.sqlite") as c:
            row = c.execute("select ts, slots, agents, rate, deadline, origin_ts, end_pct from governor").fetchall()
        reset = NOW + 42 * 3600
        self.assertEqual(row, [(NOW, 2, 1, 0.27, reset, reset - 7 * 86400, 100.0)])

    def test_go_now_once_per_entry(self):
        for top, n in ((TOP, 0), ({**TOP, "go": True}, 1), ({**TOP, "go": True}, 1), (None, 1), ({**TOP, "go": True}, 2)):
            self.world["queue_top"] = top
            g.go_check()
            self.assertEqual(len(self.sent), n)


class CountTest(unittest.TestCase):
    def test_an_agent_that_only_waits_on_its_command_is_not_counted(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(g, "SERVICES", Path(d)), \
                mock.patch.dict(os.environ, {"HOME": d}):
            records = Path(d) / "tasks/records"
            records.mkdir(parents=True)

            def agent(name, state, last=None):
                log = Path(d) / f"{name}.jsonl"
                log.write_text(json.dumps(last or {}))
                (records / f"agent-{name}.json").write_text(
                    json.dumps({"state": state, "ended": time.time(), "resume": {"transcript": str(log)}}))

            agent("works", "running")
            agent("waits", "done", {"type": "assistant", "message": {"stop_reason": "end_turn"}})
            self.assertEqual(g.count_agents(), {"manager": 1})
            agent("resumed", "done", {"type": "assistant", "message": {"stop_reason": "tool_use"}})
            self.assertEqual(g.count_agents(), {"manager": 2})


if __name__ == "__main__":
    unittest.main()
