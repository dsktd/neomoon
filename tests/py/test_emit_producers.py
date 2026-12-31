"""The Python producer (the scheduler's ledger) puts its
events on the log through a fake `neomoond`, and an emit failure changes nothing for it."""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
from loadbin import load
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

from fakeneomoond import FakeHomund

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "container"))


serve = load("emit_serve", ROOT / "container/services/scheduler/serve.py")


class Producers(FakeHomund):
    def setUp(self):
        super().setUp()
        self.enterContext(mock.patch.dict(os.environ, self.emit_env))

    def kinds(self, want):
        return [(e["src"], e["kind"], e["key"]) for e in self.calls(want)]

    def test_alarm_fire(self):
        ledger = serve.Ledger(str(self.tmp / "h"), str(self.tmp / "none.db"))
        ledger.record(1000, "burn-5h", "msg", False, None, False)
        (e,) = self.calls(1)
        self.assertEqual((e["src"], e["kind"], e["key"]), ("scheduler", "alarm.fire", "burn-5h@1000"))
        self.assertEqual(e["data"]["alarm"], "burn-5h")
        self.assertEqual(e["data"]["id"], "burn-5h@1000")

    def test_failure_changes_nothing(self):
        self.enterContext(mock.patch.dict(os.environ, {"FAKE_HOMUND_FAIL": "1"}))
        ledger = serve.Ledger(str(self.tmp / "h"), str(self.tmp / "none.db"))
        ledger.record(1000, "burn-5h", "msg", False, None, False)
        self.wait_for(self.fail_log)
        self.settle()
        self.assertEqual(len(self.fail_log.read_text().splitlines()), 1)

    def test_no_helper_at_all_changes_nothing(self):
        self.enterContext(mock.patch.dict(os.environ, {"NEOMOON_EMIT_SH": "/nonexistent"}))
        serve.Ledger(str(self.tmp / "h"), str(self.tmp / "none.db")).record(1000, "burn-5h", "msg", False, None, False)


if __name__ == "__main__":
    unittest.main()
