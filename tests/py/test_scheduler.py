"""Tests of container/services/schedules/serve.py: Cron, ResetAlarms, Table, Agenda, Ledger and History."""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import contextlib
from loadbin import load
import io
import json
import os
import shutil
import tempfile
import time
import unittest
from datetime import datetime
from pathlib import Path

SERVE = Path(__file__).resolve().parents[2] / "container/services/schedules/serve.py"
serve = load("scheduler_serve", SERVE)

HOUR = 3600


def epoch(*parts):
    """Local-time epoch of (year, month, day, hour, minute)."""
    return datetime(*parts).timestamp()


class TimezoneCase(unittest.TestCase):
    """A test case that runs in a fixed timezone and a temp dir."""

    tz = "UTC"

    def setUp(self):
        old = os.environ.get("TZ")
        self.addCleanup(self._restore_tz, old)
        os.environ["TZ"] = self.tz
        time.tzset()
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(contextlib.redirect_stdout(io.StringIO()))  # serve.log

    @staticmethod
    def _restore_tz(old):
        if old is None:
            os.environ.pop("TZ", None)
        else:
            os.environ["TZ"] = old
        time.tzset()


class CronTest(TimezoneCase):
    def next(self, expr, ts):
        return serve.Cron(expr).next_after(ts)

    def test_step(self):
        self.assertEqual(
            self.next("*/15 * * * *", epoch(2026, 10, 1, 10, 7)),
            epoch(2026, 10, 1, 10, 15),
        )

    def test_step_wraps_to_next_hour(self):
        self.assertEqual(
            self.next("*/15 * * * *", epoch(2026, 10, 1, 10, 45)),
            epoch(2026, 10, 1, 11, 0),
        )

    def test_range_with_step(self):
        self.assertEqual(
            self.next("0 9-17/4 * * *", epoch(2026, 10, 1, 9, 30)),
            epoch(2026, 10, 1, 13, 0),
        )

    def test_list(self):
        self.assertEqual(
            self.next("0,30 8 * * *", epoch(2026, 10, 1, 8, 0)),
            epoch(2026, 10, 1, 8, 30),
        )

    def test_strictly_after_a_fire_time(self):
        self.assertEqual(
            self.next("15 10 * * *", epoch(2026, 10, 1, 10, 15)),
            epoch(2026, 10, 2, 10, 15),
        )

    def test_seconds_before_a_fire_time_still_fire_it(self):
        self.assertEqual(
            self.next("15 10 * * *", epoch(2026, 10, 1, 10, 14) + 59.5),
            epoch(2026, 10, 1, 10, 15),
        )

    def test_dom_and_dow_both_restricted_is_or(self):
        # Oct 2 2026 is a Friday, the first of "the 13th or a Friday".
        self.assertEqual(
            self.next("0 0 13 * 5", epoch(2026, 10, 1, 0, 0)),
            epoch(2026, 10, 2, 0, 0),
        )

    def test_only_dow_restricted_is_and(self):
        self.assertEqual(
            self.next("0 0 * * 5", epoch(2026, 10, 3, 0, 0)),
            epoch(2026, 10, 9, 0, 0),
        )

    def test_feb_29_waits_for_a_leap_year(self):
        self.assertEqual(
            self.next("0 0 29 2 *", epoch(2026, 1, 1, 0, 0)),
            epoch(2028, 2, 29, 0, 0),
        )

    def test_sunday_as_0(self):
        # Oct 17 2026 is a Saturday.
        self.assertEqual(
            self.next("0 0 * * 0", epoch(2026, 10, 17, 12, 0)),
            epoch(2026, 10, 18, 0, 0),
        )

    def test_sunday_as_7(self):
        self.assertEqual(
            self.next("0 0 * * 7", epoch(2026, 10, 17, 12, 0)),
            epoch(2026, 10, 18, 0, 0),
        )

    def test_impossible_date_gives_none(self):
        self.assertIsNone(self.next("0 0 31 2 *", epoch(2026, 1, 1, 0, 0)))

    def test_bad_expressions_raise(self):
        for expr in (
            "",
            "* * * *",
            "* * * * * *",
            "60 * * * *",
            "* 24 * * *",
            "* * 0 * *",
            "* * 32 * *",
            "* * * 13 *",
            "* * * * 8",
            "*/0 * * * *",
            "a * * * *",
            "5-1 * * * *",
            "1- * * * *",
            "@daily * * * *",
        ):
            with self.subTest(expr=expr), self.assertRaises(serve.CronError):
                serve.Cron(expr)


@unittest.skipUnless(Path("/usr/share/zoneinfo/Europe/Berlin").exists(), "no tzdata")
class CronDstTest(TimezoneCase):
    tz = "Europe/Berlin"

    def test_daily_noon_across_spring_forward_is_23_hours_later(self):
        start = epoch(2026, 3, 28, 12, 0)
        self.assertEqual(serve.Cron("0 12 * * *").next_after(start), start + 23 * HOUR)

    def test_time_in_the_spring_forward_gap_fires_once_that_night(self):
        start = epoch(2026, 3, 28, 12, 0)
        fire = serve.Cron("30 2 * * *").next_after(start)
        self.assertLess(fire - start, 24 * HOUR)

    def test_gap_time_is_not_repeated_the_next_minute(self):
        cron = serve.Cron("30 2 * * *")
        fire = cron.next_after(epoch(2026, 3, 28, 12, 0))
        self.assertGreater(cron.next_after(fire) - fire, 20 * HOUR)

    def test_fall_back_ambiguous_time_fires_once(self):
        cron = serve.Cron("30 2 * * *")
        first = cron.next_after(epoch(2026, 10, 24, 12, 0))
        self.assertGreater(cron.next_after(first) - first, 20 * HOUR)

    def test_fall_back_day_has_25_hours(self):
        start = epoch(2026, 10, 24, 12, 0)
        self.assertEqual(serve.Cron("0 12 * * *").next_after(start), start + 25 * HOUR)

    def test_hourly_fires_in_the_repeated_hour(self):
        # 02:30 CEST is followed by 02:00 CET 30 minutes later; cron fires hourly jobs there.
        first_pass = epoch(2026, 10, 25, 2, 30)
        fire = serve.Cron("0 * * * *").next_after(first_pass)
        self.assertEqual(fire - first_pass, 30 * 60)


class ResetAlarmsTest(unittest.TestCase):
    NOW = 1_000_000

    def planned(self, alarms):
        return {name: at for name, at, _ in alarms.pending()}

    def test_far_reset_plans_burn_7d_75_minutes_before(self):
        alarms = serve.ResetAlarms()
        reset = self.NOW + 2 * HOUR
        alarms.observe(reset, self.NOW)
        self.assertEqual(self.planned(alarms), {"burn-7d": reset - 4500})

    def test_reset_under_80_minutes_away_plans_nothing(self):
        alarms = serve.ResetAlarms()
        alarms.observe(self.NOW + 4800, self.NOW)
        self.assertEqual(self.planned(alarms), {})

    def test_past_reset_is_ignored(self):
        alarms = serve.ResetAlarms()
        alarms.observe(self.NOW - 1, self.NOW)
        self.assertEqual(alarms.pending(), [])

    def test_the_same_reset_seen_again_is_not_replanned(self):
        alarms = serve.ResetAlarms()
        reset = self.NOW + 2 * HOUR
        alarms.observe(reset, self.NOW)
        alarms.finish("burn-7d", reset)
        alarms.observe(reset + 5, self.NOW + 60)
        self.assertEqual(self.planned(alarms), {})

    def test_retired_alarm_names_in_a_saved_state_are_dropped(self):
        alarms = serve.ResetAlarms(
            {"5": {"burn-5h": 1, "leftover-burn": 1, "window-open": None, "burn-7d": 2}}
        )
        self.assertEqual(self.planned(alarms), {"burn-7d": 2})

    def test_old_resets_are_forgotten(self):
        alarms = serve.ResetAlarms()
        alarms.observe(self.NOW + 2 * HOUR, self.NOW)
        later = self.NOW + 2 * 86400
        alarms.observe(later + 2 * HOUR, later)
        self.assertEqual({r for _, _, r in alarms.pending()}, {later + 2 * HOUR})


class FakeClock:
    def __init__(self, now):
        self.t = now

    def now(self):
        return self.t

    def real_seconds(self, clock_seconds):
        return clock_seconds


class FakeForecast:
    def __init__(self, reset, slots=2, used=40, points=12, projected7=60):
        self.data = {
            "seven_day": {
                "resets_at": reset,
                "used": used,
                "projected_at_reset": projected7,
            },
            "slots": slots,
            "burn": {"points": points, "slots": 3 if points >= 1 else 0},
        }

    def get(self):
        return self.data


class ForecastFileTest(unittest.TestCase):
    def test_the_file_unless_it_is_broken_or_usage_db_is_dead(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "forecast.json"
            forecast = serve.Forecast(path)

            def write(age):
                path.write_text(
                    json.dumps(
                        {"now": time.time() - age, "seven_day": {"resets_at": 5}}
                    )
                )

            self.assertRaises(serve.ForecastError, forecast.get)
            path.write_text('{"now": 1, "se')
            self.assertRaises(serve.ForecastError, forecast.get)
            write(0)
            self.assertEqual(forecast.get()["seven_day"]["resets_at"], 5)
            write(700)
            with self.assertRaisesRegex(serve.ForecastError, "old"):
                forecast.get()


class SchedulerTest(TimezoneCase):
    """Fires on request and the marking of due fires through Scheduler, with files in a temp dir."""

    NOW = 2_000_000
    RESET = NOW + 2 * HOUR

    def make(self, clock, forecast, saved=None):
        """A Scheduler over self.tmp, its Book starting from the saved state."""
        sched = serve.Scheduler(
            clock,
            serve.Heartbeat(str(self.tmp / "listener")),
            serve.Table(str(self.tmp / "schedules.json")),
            forecast,
            serve.Ledger(
                str(self.tmp / "history.jsonl"),
                str(self.tmp / "no.sqlite"),
            ),
            serve.Book(saved or {}),
        )
        sched.reload()
        return sched

    def fired(self):
        history = self.tmp / "history.jsonl"
        if not history.exists():
            return []
        return [json.loads(x)["name"] for x in history.read_text().splitlines()]

    def test_a_due_alarm_is_marked_handled_and_fires_nothing(self):
        clock = FakeClock(self.NOW)
        sched = self.make(clock, FakeForecast(self.RESET))
        sched.advance()
        clock.t = self.RESET - 4500 + 1
        sched.advance()
        self.assertEqual(self.fired(), [])
        # the due alarm is handled, so the loop does not spin on it
        self.assertGreater(sched.sleep_seconds(), 0)

    def test_fires_on_request(self):
        sched = self.make(FakeClock(self.NOW), FakeForecast(self.RESET))
        sched.fire_alarm("burn-7d")
        self.assertEqual(self.fired(), ["burn-7d"])
        self.assertFalse((self.tmp / "state.json").exists())

    def test_a_table_that_another_process_changed_is_taken_up(self):
        sched = self.make(FakeClock(self.NOW), FakeForecast(self.RESET))
        with self.assertRaises(serve.UnknownAlarm):
            sched.fire_table("daily")
        new = self.tmp / "new"  # written whole, as neomoond does
        new.write_text('[{"name": "daily", "cron": "0 9 * * *", "prompt": "go"}]')
        new.replace(self.tmp / "schedules.json")
        self.assertEqual(sched.fire_table("daily"), "[schedule daily] go")
        (self.tmp / "schedules.json").unlink()
        sched.advance()
        self.assertEqual(sched._book.entries, [])

    def test_saved_resets_are_loaded(self):
        sched = self.make(
            FakeClock(self.NOW),
            FakeForecast(None),
            {"resets": {str(self.RESET): {"burn-7d": self.RESET - 4500}}},
        )
        self.assertEqual(
            sched._book.resets.pending(),
            [("burn-7d", self.RESET - 4500, self.RESET)],
        )


class TableTest(TimezoneCase):
    def test_load_skips_malformed_rows(self):
        path = self.tmp / "schedules.json"
        path.write_text(
            "[\n"
            '{"name": "good", "cron": "0 9 * * *", "prompt": "hi", "budget": 20},\n'
            '{"name": "bad-cron", "cron": "99 * * * *", "prompt": "x"},\n'
            '{"name": "no-prompt", "cron": "0 9 * * *"},\n'
            '{"name": "bad-budget", "cron": "0 9 * * *", "prompt": "x", "budget": "lots"},\n'
            '{"name": "off", "cron": "5 4 * * *", "prompt": "y", "enabled": false}\n'
            "]\n"
        )
        entries = serve.Table(str(path)).load()
        self.assertEqual(
            [(e.name, e.enabled) for e in entries], [("good", True), ("off", False)]
        )

    def test_created_is_read_when_it_is_a_datetime(self):
        path = self.tmp / "schedules.json"
        path.write_text(
            "[\n"
            '{"name": "a", "cron": "0 9 * * *", "prompt": "x", "created": "2026-10-20T06:05:51.816910041+00:00"},\n'
            '{"name": "b", "cron": "0 9 * * *", "prompt": "x", "created": "garbage"},\n'
            '{"name": "c", "cron": "0 9 * * *", "prompt": "x"}\n'
            "]\n"
        )
        created = [e.created for e in serve.Table(str(path)).load()]
        self.assertEqual(created, [1792476351.816910, None, None])

    def test_missing_file_is_an_empty_table(self):
        self.assertEqual(serve.Table(str(self.tmp / "none")).load(), [])


class ScheduleFileTest(TimezoneCase):
    NOW = epoch(2026, 10, 17, 12, 0)

    def make(self, entries, forecast=None):
        book = serve.Book({})
        book.entries = list(entries)
        book.handled = {e: self.NOW for e in book.entries}
        self.path = self.tmp / "schedule.org"
        return serve.ScheduleFile(
            str(self.path),
            FakeClock(self.NOW),
            forecast or FakeForecast(self.NOW + HOUR),
            book,
        )

    @staticmethod
    def entry(name, cron, enabled=True):
        return serve.Entry(name, serve.Cron(cron), "do it", enabled=enabled)

    def test_entry_and_resets(self):
        out = self.make([self.entry("daily", "0 9 * * *")])
        out.write()
        text = self.path.read_text()
        self.assertIn(
            "* daily :sched:\nSCHEDULED: <2026-10-18 Sun 09:00 +1d>\n"
            ":PROPERTIES:\n:CRON: 0 9 * * *\n:END:\n",
            text,
        )
        self.assertIn("* 7d-reset :reset:", text)

    def test_disabled_entry_is_left_out(self):
        out = self.make([self.entry("off", "0 9 * * *", enabled=False)])
        self.assertNotIn("off", out.render())

    def test_missing_forecast_skips_resets(self):
        forecast = FakeForecast(self.NOW + HOUR)
        forecast.data = {}
        text = self.make([], forecast).render()
        self.assertNotIn("reset", text)

    def test_unchanged_text_is_not_rewritten(self):
        out = self.make([self.entry("daily", "0 9 * * *")])
        out.write()
        self.path.unlink()
        out.write()
        self.assertFalse(self.path.exists())


class AgendaTest(TimezoneCase):
    NOW = epoch(2026, 10, 17, 12, 0)

    def make(self, entries=(), forecast=None):
        book = serve.Book({})
        book.entries = list(entries)
        book.handled = {e: self.NOW for e in book.entries}
        return book, serve.Agenda(
            FakeClock(self.NOW), forecast or FakeForecast(self.NOW + HOUR), book
        )

    @staticmethod
    def entry(name, cron):
        return serve.Entry(name, serve.Cron(cron), "do it")

    def test_daily_cron_is_one_org_entry_per_day(self):
        forecast = FakeForecast(self.NOW + HOUR)
        forecast.data["seven_day"]["resets_at"] = None
        _, agenda = self.make([self.entry("daily", "0 9 * * *")], forecast)
        text = agenda.render(3)
        self.assertEqual(
            [x for x in text.splitlines() if x.startswith("<")],
            [
                "<2026-10-18 Sun 09:00>",
                "<2026-10-19 Mon 09:00>",
                "<2026-10-20 Tue 09:00>",
            ],
        )

    def test_entry_has_tag_and_id(self):
        _, agenda = self.make([self.entry("daily", "0 9 * * *")])
        at = int(epoch(2026, 10, 18, 9, 0))
        self.assertIn(
            f"* daily :sched:\n:PROPERTIES:\n:ID: daily-{at}\n:END:\n<2026-10-18 Sun 09:00>\n",
            agenda.render(1),
        )

    def test_planned_alarms_and_resets_are_listed(self):
        reset = int(self.NOW + 2 * HOUR)
        book, agenda = self.make(forecast=FakeForecast(reset))
        book.resets.observe(reset, self.NOW)
        names = [x for x in agenda.render(2).splitlines() if x.startswith("* ")]
        self.assertEqual(
            sorted(names),
            [
                "* 7d-reset :sched:",
                "* burn-7d :sched:",
            ],
        )

    def test_table_error_is_a_comment(self):
        book, agenda = self.make()
        book.table_error = "boom"
        self.assertIn("# table error: boom\n", agenda.render(1))

    def test_each_entry_is_capped_at_200_fires(self):
        _, agenda = self.make([self.entry("busy", "* * * * *")])
        count = agenda.render(90).count("* busy :sched:")
        self.assertEqual(count, serve.Agenda.MAX_PER_ENTRY)

    def test_disabled_entries_are_skipped(self):
        off = serve.Entry("off", serve.Cron("0 9 * * *"), "x", enabled=False)
        _, agenda = self.make([off])
        self.assertNotIn("* off", agenda.render(3))


class LedgerTest(TimezoneCase):
    def make(self, history=None):
        return serve.Ledger(
            str(history or self.tmp / "history.jsonl"),
            str(self.tmp / "no.sqlite"),
        )

    def test_record_appends_one_history_line(self):
        self.make().record(100, "daily", "hello", True, 700, True)
        lines = (self.tmp / "history.jsonl").read_text().splitlines()
        self.assertEqual(
            [json.loads(x) for x in lines],
            [
                {
                    "ts": 100,
                    "name": "daily",
                    "msg": "hello",
                    "missed": True,
                    "listener_age_s": 700,
                    "manual": True,
                }
            ],
        )

    def test_an_unwritable_history_does_not_stop_the_pass(self):
        history = self.tmp / "history-is-a-dir"
        history.mkdir()
        self.make(history).record(100, "daily", "hello", False, 5, False)

    def test_an_events_row_is_inserted_when_the_db_exists(self):
        import sqlite3

        db = self.tmp / "usage.sqlite"
        sqlite3.connect(db).close()
        serve.Ledger(str(self.tmp / "h"), str(db)).record(
            100, "daily", "m", True, None, False
        )
        con = sqlite3.connect(db)
        self.addCleanup(con.close)
        self.assertEqual(
            con.execute("select ts, source, kind, detail from events").fetchall(),
            [(100, "scheduler", "missed", "daily")],
        )


class BusTest(TimezoneCase):
    def test_fire_gives_history_row_and_inbox_line(self):
        import stubbus

        env = stubbus.install(self.tmp)
        old, os.environ["PATH"] = os.environ["PATH"], env["PATH"]
        self.addCleanup(os.environ.__setitem__, "PATH", old)
        history = self.tmp / "h"
        serve.Ledger(
            str(history),
            str(self.tmp / "none"),
            bus=serve.Bus(),
        ).record(100, "daily", "m", False, 5, False)
        self.assertEqual(
            stubbus.sent(self.tmp),
            [{"to": "manager", "alarm": "daily", "msg": "m"}],
        )
        self.assertEqual(json.loads(history.read_text())["name"], "daily")

    def test_missing_homun_msg_is_logged_not_raised(self):
        serve.Bus(cmd="/nonexistent/neom-msg").send("daily", "m")


class HistoryTest(TimezoneCase):
    def test_recent_is_newest_first(self):
        path = self.tmp / "h"
        path.write_text('{"n":1}\n{"n":2}\n{"n":3}\n')
        self.assertEqual(serve.History(str(path)).recent(2), [{"n": 3}, {"n": 2}])

    def test_recent_skips_garbage_lines(self):
        path = self.tmp / "h"
        path.write_text('{"n":1}\nnot json\n{"n":3}\n')
        self.assertEqual(serve.History(str(path)).recent(), [{"n": 3}, {"n": 1}])

    def test_recent_without_a_file_is_empty(self):
        self.assertEqual(serve.History(str(self.tmp / "none")).recent(), [])


if __name__ == "__main__":
    unittest.main()
