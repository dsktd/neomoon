"""Tests of bin/neom-ci-watch with a stub `gh` and a stub task door."""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from loadbin import load

SCRIPT = Path(__file__).resolve().parents[2] / "bin/neom-ci-watch"
SHA = "a" * 40
GH = """#!/usr/bin/env python3
import json, os, sys
d = os.environ["FAKE"]
open(d + "/calls", "a").write(json.dumps([sys.argv[1:], os.environ.get("GH_TOKEN")]) + "\\n")
if sys.argv[2] == "list":
    print(open(d + "/list").read())
else:
    views = json.load(open(d + "/views"))
    print(json.dumps(views.pop(0) if len(views) > 1 else views[0]))
    json.dump(views or views, open(d + "/views", "w"))
"""
DOOR = """import json, os, sys
open(os.environ["FAKE"] + "/door", "a").write(json.dumps(sys.argv[1:]) + "\\n")
"""


def run(rid, sha, status, conclusion, began="2026-12-24T10:00:00Z", ended="2026-12-24T10:40:00Z"):
    return {"databaseId": rid, "headSha": sha, "status": status, "conclusion": conclusion,
            "workflowName": "cachix", "startedAt": began, "updatedAt": ended}


def view(status, conclusion, *steps):
    return {"status": status, "conclusion": conclusion, "url": "https://x/runs/2", "startedAt": "2026-12-24T11:00:00Z",
            "jobs": [{"name": "build", "steps": [{"name": n, "status": s, "conclusion": c} for n, s, c in steps]}]}


class CiWatchTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir / "gh").write_text(GH)
        (self.dir / "gh").chmod(0o755)
        (self.dir / "door.py").write_text(DOOR)
        (self.dir / "token").write_text("sekrit\n")

    def watch(self, views, *args):
        (self.dir / "list").write_text(json.dumps([run(2, SHA, "in_progress", ""), run(1, "b" * 40, "completed", "success")]))
        (self.dir / "views").write_text(json.dumps(views))
        env = {**os.environ, "PATH": f"{self.dir}:{os.environ['PATH']}", "FAKE": str(self.dir), "NEOMOON_TASK_DOOR": str(self.dir / "door.py")}
        r = subprocess.run([sys.executable, str(SCRIPT), "o/dots", *args, "--every", "0"], capture_output=True, text=True, env=env, check=False)
        read = lambda n: [json.loads(x) for x in (self.dir / n).read_text().splitlines()] if (self.dir / n).exists() else []
        return r, read("door"), read("calls")

    def test_a_run_is_a_row_with_its_step_and_ends_as_it_does(self):
        going = view("in_progress", "", ("setup", "completed", "success"), ("nix build", "in_progress", ""), ("post", "pending", ""))
        r, door, calls = self.watch([going, view("completed", "success")], SHA[:9], "--token", str(self.dir / "token"))
        self.assertEqual((r.returncode, r.stdout), (0, "dots: cachix: success · https://x/runs/2\n"), r.stderr)
        self.assertEqual(door[0][:4], ["start", "ci-2", "build", "dots: cachix"])
        self.assertEqual(door[1][:4], ["update", "ci-2", "step", "build: nix build (2 of 3)"])
        self.assertIn("the last good one took 40 min", door[1][5])
        self.assertNotIn("progress", door[1])   # 427/450 were seconds, and read as steps
        self.assertEqual(door[2][:3], ["end", "ci-2", "done"])
        self.assertTrue(all(t == "sekrit" and "sekrit" not in a for a, t in calls))
        self.assertNotIn("sekrit", json.dumps(door))

    def test_a_failed_run_names_its_step(self):
        r, door, _ = self.watch([view("completed", "failure", ("nix build", "completed", "failure"))])
        self.assertEqual(r.returncode, 1)
        self.assertEqual(door[-1][:3], ["end", "ci-2", "failed"])
        self.assertIn("failure at build: nix build", door[-1][3])

    def test_a_push_without_a_run_is_no_error_and_no_row(self):
        r, door, _ = self.watch([view("completed", "success")], "f" * 40, "--wait", "0.1")
        self.assertEqual((r.returncode, door), (0, []))

    def test_waiting_for_runs_that_cannot_be_read_says_so_in_a_row(self):
        (self.dir / "gh").write_text("#!/bin/sh\nexit 1\n")
        r, door, _ = self.watch([view("completed", "success")], "f" * 40, "--wait", "0.1")
        self.assertEqual((r.returncode, [d[0] for d in door]), (2, ["start", "end"]))
        self.assertIn("could not be read", door[1][3])

    def test_the_hook_reads_what_git_push_said(self):
        mod = load("ci_watch", SCRIPT.resolve())
        said = ("To https://github.com/o/dots.git\n + 1111111...2222222 main -> main (forced update)\n"
                "   3333333..4444444  a -> b\nTo git@github.com:o/two.git\n   5555555..6666666  main -> main\n"
                "To https://tangled.org/o/dots\n   7777777..8888888  main -> main\n")
        event = {"tool_input": {"command": "git push"}, "tool_response": {"stdout": "", "stderr": said}}
        self.assertEqual(mod.pushed(event), [("o/dots", "2222222"), ("o/dots", "4444444"), ("o/two", "6666666")])
        event["tool_input"]["command"] = "cat old.log"
        self.assertEqual(mod.pushed(event), [])

    def test_an_unknown_run_starts_no_row(self):
        r, door, _ = self.watch([view("completed", "success")], "999")
        self.assertEqual((r.returncode, door), (2, []))


if __name__ == "__main__":
    unittest.main()
