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
f = load("forecast", SRC.parents[1] / "usage-db/forecast.py")

NOW = 1_000_000
TOP = {"id": 7, "title": "Fix it", "agent": "implementer", "brief": "Do it", "go": False}


def forecast(slots=3, **kw):
    return {"slots": slots, "series": [{"ts": NOW - 60}], "tokens_ts": NOW - 60, "five_hour": None, "now": NOW - 30,
            "agent_slot": {"seven_day_per_hour": 0.27},
            "seven_day": {"used": 66.0, "resets_at": NOW + 42 * 3600, "hours_left": 42.0, "line": 71.25, "line_end": 95,
                          "projected_at_reset": 77.4}, **kw}


class ReadTest(unittest.TestCase):
    def test_the_file_or_nothing(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(g, "FORECAST", Path(d) / "forecast.json"):
            self.assertIsNone(g.read_forecast())
            g.FORECAST.write_text('{"now": 1, "se')
            self.assertIsNone(g.read_forecast())
            g.FORECAST.write_text('{"now": 1}')
            self.assertEqual(g.read_forecast(), {"now": 1})


class GovernorTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir, self.sent = Path(tmp.name), []
        (self.dir / "usage-db").mkdir()
        (self.dir / "own").mkdir()
        self.world = {"read_forecast": forecast(), "count_agents": {"manager": 1}, "queue_top": TOP, "gaming": None}
        patches = [mock.patch.object(g, "DIR", self.dir / "own"), mock.patch.object(g, "SERVICES", self.dir),
                   mock.patch.object(g, "alarm", lambda text, kind="budget", to="manager": self.sent.append((kind, text)) or True),
                   mock.patch.object(g.shutil, "disk_usage", self.disk)]
        patches += [mock.patch.object(g, k, lambda k=k: self.world[k]) for k in list(self.world)]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)

    def disk(self, path):
        """In a sandbox only the folders that are mounted are on the disk, not the one that holds them."""
        return mock.Mock(free=self.world.get("free", 5e11) if path == g.DIR else 3e10)

    def run_once(self, now=NOW, **world):
        """The alarms of one pass at NOW in the world changed by WORLD."""
        self.world.update(world)
        self.sent.clear()
        self.out = g.once(now)
        return list(self.sent)

    def test_free_slots_are_the_forecasts_less_the_agents(self):
        ((kind, text),) = self.run_once()
        head, body = text.split("\n", 1)
        self.assertEqual((kind, head), ("budget", "+2 slots (the week ends at 77% as is); next: #7 Fix it"))
        self.assertEqual(json.loads(body)["brief"], "Do it")
        self.assertEqual((self.out["slots"], self.out["target_agents"], self.out["target_used"]), (2, 3, 71.25))

    def test_more_agents_than_slots_is_steady(self):
        self.assertEqual(self.run_once(count_agents={"manager": 4, "mechanic": 1}), [])
        self.assertEqual((self.out["slots"], self.out["agents"]), (0, 5))
        self.assertTrue(self.out["advice"].startswith("steady"))

    def test_wakes_only_when_more_is_free_than_was_told(self):
        self.assertEqual(len(self.run_once()), 1)
        self.assertEqual(self.run_once(), [])  # told a moment ago
        self.assertEqual(self.run_once(count_agents={"manager": 2}, queue_top={**TOP, "id": 8}), [])  # it started one
        self.assertEqual(self.run_once(count_agents={"manager": 3}), [])
        self.assertEqual(len(self.run_once(count_agents={"manager": 2})), 1)  # one ended

    def test_asks_again_while_free_slots_stay_unfilled(self):
        def asked(after, **world):
            return len(self.run_once(NOW + after, read_forecast=forecast(now=NOW + after), **world))

        self.assertEqual([asked(0), asked(840), asked(900), asked(960), asked(1800)], [1, 0, 1, 0, 1])
        self.assertEqual(asked(2640, count_agents={"manager": 2}), 0)  # it started one: time anew for the rest
        self.assertEqual([asked(2700), asked(3540)], [0, 1])
        self.assertEqual(asked(9000, count_agents={"manager": 3}), 0)  # all filled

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
        for fc in (None, {"error": "no samples"}, forecast(series=[{"ts": NOW - 3 * 3600}]),  # tokens counted since
                   forecast(now=NOW - 700),  # usage-db is dead: nothing rewrites the file
                   forecast(seven_day={**week, "hours_left": 0.0})):
            self.assertEqual(self.run_once(read_forecast=fc), [])
            self.assertIsNone(self.out)
        self.assertEqual(self.run_once(read_forecast=forecast()), [])

    def test_an_old_sample_holds_while_no_tokens_were_counted_after_it(self):
        ts = NOW - 3 * 3600
        for tokens in (None, ts - 60, ts + 600):
            fc = forecast(series=[{"ts": ts}], tokens_ts=tokens)
            self.assertIsNone(g.unusable(fc, NOW), tokens)

    def test_a_live_5h_window_is_told_once(self):
        fc = forecast(slots=0, five_hour={"resets_at": 2000})
        self.assertEqual([k for k, _ in self.run_once(read_forecast=fc)], ["usage-limit"])
        self.assertEqual(self.run_once(), [])

    def test_a_row_for_the_dashboard(self):
        self.run_once()
        with sqlite3.connect(self.dir / "usage-db/usage.sqlite") as c:
            row = c.execute("select ts, slots, agents, rate, deadline, origin_ts, end_pct from governor").fetchall()
        reset = NOW + 42 * 3600
        self.assertEqual(row, [(NOW, 2, 1, 0.27, reset, reset - 7 * 86400, 95.0)])

    def test_an_idle_operator_is_told_its_top_entry_once_and_again_after_4h(self):
        home = self.dir / "mechanic"
        (home / "stream").mkdir(parents=True)

        def touch(name, ago, at):
            (home / name).touch()
            os.utime(home / name, (at - ago, at - ago))

        def entry(i, **kw):
            return {"id": i, "owner": "mechanic", "priority": "C", "order": i, **kw}

        rows = {"next": [entry(1, owner=None), entry(3), entry(4)], "doing": [entry(9)]}
        working = []

        def told(after, quiet=400, stamp=None, **world):
            at = NOW + after
            touch("heartbeat", 0, at)
            touch("stream/stream.jsonl", quiet, at)
            (home / "watch-queue").unlink(missing_ok=True)
            if stamp is not None:
                touch("watch-queue", stamp, at)
            with mock.patch.object(g, "listed", lambda *a: rows.get(a[-1], [])), \
                    mock.patch.object(g.session_agents, "running", lambda _: [{"item": i} for i in working]):
                sent = self.run_once(at, read_forecast=forecast(now=at), **world)
            return [text for kind, text in sent if kind == "queue-next"]

        self.world["queue_top"] = None
        self.assertEqual(told(0, quiet=200), [])
        self.assertEqual(told(0, stamp=1800), [])  # the old watch names
        self.assertEqual(told(0, count_agents={"manager": 3}), [])  # no slot
        working.append(9)
        self.assertEqual(told(0, count_agents={"manager": 1}), [])  # at work on a DOING entry
        working[:] = [None]
        self.assertEqual(told(0, stamp=7200), ["queue-next: 3 (chore), 2 queued; run claude-mechanic-request queue next"])
        self.assertEqual(told(3600), [])
        self.assertEqual(len(told(4 * 3600)), 1)  # as an entry that is refilled: not before
        rows["next"] = []
        self.assertEqual(told(9 * 3600), [])

    def test_go_now_once_per_entry(self):
        for top, n in ((TOP, 0), ({**TOP, "go": True}, 1), ({**TOP, "go": True}, 1), (None, 1), ({**TOP, "go": True}, 2)):
            self.world["queue_top"] = top
            g.go_check()
            self.assertEqual(len(self.sent), n)


class ForecastTest(unittest.TestCase):
    def test_tokens_ts_is_the_newest_message_that_used_tokens(self):
        with tempfile.TemporaryDirectory() as d:
            db = f"{d}/usage.sqlite"
            with sqlite3.connect(db) as c:
                c.execute("create table samples (ts, five_hour_used, five_hour_resets_at, seven_day_used, seven_day_resets_at)")
                c.execute("create table message_costs (ts, agent_id, cost_usd, input_tokens, output_tokens, "
                          "cache_creation_input_tokens, cache_read_input_tokens)")
                c.execute("insert into samples values (?, null, null, 10, ?)", (NOW - 7200, NOW + 3600))
                # the last one is claude's note of an API error: no tokens
                c.executemany("insert into message_costs values (?, null, null, 0, ?, 0, 0)",
                              [(NOW - 7000, 5), (NOW - 60, 0)])
            self.assertEqual(f.forecast(db, history=f"{d}/none", now=NOW)["tokens_ts"], NOW - 7000)

    def test_the_recent_rate_is_by_cost_once_enough_points_have_a_price(self):
        def rate(points):
            with tempfile.TemporaryDirectory() as d:
                db = f"{d}/usage.sqlite"
                with sqlite3.connect(db) as c:
                    c.execute("create table samples (ts, five_hour_used, five_hour_resets_at, seven_day_used, seven_day_resets_at)")
                    c.execute("create table message_costs (ts, agent_id, cost_usd, input_tokens, output_tokens, "
                              "cache_creation_input_tokens, cache_read_input_tokens)")
                    c.executemany("insert into samples values (?, null, null, ?, ?)",
                                  [(NOW - 90000, 0, NOW + 360000), (NOW - 80000, points, NOW + 360000)])
                    # before the first reading, with it, and in the last 3 hours, when no reading came
                    c.executemany("insert into message_costs values (?, null, ?, 0, 1, 0, 0)",
                                  [(NOW - 95000, 999), (NOW - 85000, points * 9), (NOW - 60, points)])
                return f.forecast(db, history=f"{d}/none", now=NOW)["seven_day"]["rate_per_hour"]

        self.assertAlmostEqual(rate(30), 30 / 10 / 3)  # $10 a point
        self.assertEqual(rate(10), 0)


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

    def test_the_agents_of_a_2_0_session_come_from_its_stream_each_once(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(g, "SERVICES", Path(d)):
            records, stream = Path(d) / "tasks/records", Path(d) / "manager/stream"
            records.mkdir(parents=True)
            stream.mkdir(parents=True)
            beat = Path(d) / "manager/heartbeat"
            beat.touch()

            def event(sub, i, run=2, kind="local_agent"):
                mark = {"copied": [run, 0]} if run else {}
                return {"type": "system", "subtype": sub, "task_id": i, "task_type": kind, "at": 1, **mark}

            def count(*events, file="stream.jsonl"):
                (stream / file).write_text("".join(json.dumps(e, separators=(",", ":")) + "\n" for e in events))
                return g.count_agents()

            start, end = "task_started", "task_notification"
            told = {**event(start, "a0"), "prompt": "task: 317\n\nDo it"}
            count(told, event(start, "a0"), file="stream.jsonl")  # woken: no brief
            self.assertEqual([a["item"] for a in g.session_agents.running(Path(d))], [317])
            restart = {"type": "shim_restart", "copied": [2, 0]}
            # one that the last run left, one that ended, one that a message woke again, and a command
            self.assertEqual(count(event(start, "left", 1), restart, event(start, "a1"), event(start, "a2"), event(end, "a2"),
                                   event(start, "a3"), event(end, "a3"), event(start, "a3"), event(start, "b1", kind="local_bash")),
                             {"manager": 2})
            (records / "agent-a1.json").write_text(json.dumps({"id": "agent-a1", "state": "running"}))
            self.assertEqual(g.count_agents(), {"manager": 2})  # a record of one of them
            (stream / "stream.jsonl").rename(stream / "stream.jsonl.1")
            self.assertEqual(count(event(end, "a3")), {"manager": 1})  # the stream was rotated
            os.utime(beat, (1, 1))
            self.assertEqual(count(event(start, "a4")), {"manager": 1})  # no one keeps the session running
            beat.touch()
            self.assertEqual(count(restart, event(start, "a5", None)), {"manager": 1})  # 1.0's: it has a record


if __name__ == "__main__":
    unittest.main()
