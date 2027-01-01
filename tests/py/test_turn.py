"""container/shims/neom-turn: no more builds than the queue has places for, never a build that waits for itself, and nothing a role wrote reaches the
shell of the host's queue."""

import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

TURN = Path(__file__).resolve().parents[2] / "container/shims/neom-turn"
# a queue whose places come at once, and which writes down what it was given
PUEUE = """#!/bin/sh
case $1 in
status) echo '{"tasks": {}, "groups": {"builds": {"status": "Running"}}}' ;;
add) printf '%s\\n' "$*" >>"$HOME/added"; for last; do :; done; /bin/sh -c "$last" >/dev/null 2>&1 & ;;
esac
"""


class Turn(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        (self.home / "bin").mkdir()
        (self.home / "bin/neomoon-pueue").write_text(PUEUE)
        (self.home / "bin/neomoon-pueue").chmod(0o755)
        self.env = {"HOME": tmp.name, "PATH": f"{self.home}/bin:{os.environ['PATH']}", "NEOMOON_DAEMON": f"{self.home}/bin/daemon"}
        (self.home / "bin/daemon").write_text('#!/bin/sh\nprintf "%s\\n" "$*" >>"$HOME/told"\n')
        (self.home / "bin/daemon").chmod(0o755)
        self.builds = self.home / "claude/.services/locks/builds"

    def start(self, *args, **more):
        return subprocess.Popen([sys.executable, "-I", TURN, *args], env=self.env | more, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)  # fmt: skip

    def turn(self, *args, **more):
        build = self.start(*args, **more)
        out, err = build.communicate(timeout=30)
        return build.returncode, out, err

    def test_as_many_as_have_a_place_and_one_alone_past_the_queue(self):
        log = self.home / "log"
        script = f"echo in >>{log}; sleep 1; echo out >>{log}"
        without = {"PATH": os.environ["PATH"], "CLAUDE_ROLE": "mechanic"}  # and no host that answers
        for envs, seen in (
            (({}, {}), ["in", "in", "out", "out"]),
            ((without, without), ["in", "out"] * 2),
            (({}, without), ["in", "out"] * 2),
        ):
            log.unlink(missing_ok=True)
            for build in [self.start("--", "sh", "-c", script, **env) for env in envs]:
                build.communicate(timeout=30)
            self.assertEqual(log.read_text().split(), seen)

    def test_the_command_is_as_it_would_be_alone(self):
        self.assertEqual(self.turn("--", "sh", "-c", "echo a; echo b >&2; exit 37"), (37, "a\n", "b\n"))
        self.assertEqual(self.turn("--", "sh", "-c", "kill -TERM $$")[0], 128 + signal.SIGTERM)

    def test_a_build_and_its_wait_are_a_task_of_the_board(self):
        """What starts a build tells of it, in a sandbox too: no service could see the processes in there."""
        first = self.start("--", "sh", "-c", "touch $HOME/on; sleep 6")
        while not (self.home / "on").exists():
            time.sleep(0.05)
        err = self.turn("--", "sh", "-c", "echo built", PATH=os.environ["PATH"], CLAUDE_ROLE="manager")[2]
        self.assertEqual(err, "neom-turn: waits for the build that runs\nneom-turn: builds now\n")
        first.communicate(timeout=30)
        told = (self.home / "told").read_text()
        self.assertRegex(told, r"task start cmd-\S+ cmd sh -c echo built pid ")
        self.assertIn("note neom-turn: waits for the build that runs", told)

    def test_a_turn_inside_a_turn_runs_at_once(self):
        self.assertEqual(self.turn("--", sys.executable, "-I", str(TURN), "--", "echo", "in"), (0, "in\n", ""))

    def test_a_killed_build_and_what_a_build_leaves_running_hold_nothing(self):
        killed = self.start("--", "sleep", "60")
        while not (self.home / "added").exists() or not self.builds.is_dir():
            time.sleep(0.05)
        killed.kill()
        killed.communicate()
        self.turn("--", "sh", "-c", "sleep 60 >/dev/null 2>&1 & echo $! >$HOME/left")
        self.addCleanup(os.kill, int((self.home / "left").read_text()), signal.SIGKILL)
        self.assertEqual(self.turn("--", "echo", "next")[:2], (0, "next\n"))

    def test_only_a_ticket_gets_near_the_shell(self):
        for name in (
            "a; touch x",
            "$(touch x)-00000000",
            "../x-00000000",
            "host-00000000\n",
            "a" * 40 + "-00000000",
            "",
        ):
            self.assertEqual(self.turn("ask", name)[:2], (1, "that is no ticket\n"), name)
        self.assertFalse((self.home / "added").exists())
        self.assertEqual(self.turn("ask", "mechanic-0123abcd")[0], 0)
        self.assertIn("--label mechanic-0123abcd --", (self.home / "added").read_text())

    def test_a_ticket_waits_for_what_is_before_it_alone(self):
        """One that waits is asked for again, and builds came after it by then."""
        labels = {3: ("mechanic-00000003", 0), 1: ("mechanic-00000001", 0), 4: ("host-00000004", 1), 2: ("manager-00000002", 0)}
        tasks = {
            n: {"id": n, "group": "builds", "label": label, "priority": first, "status": {"Running" if n == 1 else "Queued": {}}}
            for n, (label, first) in labels.items()
        }
        status = {"tasks": tasks, "groups": {"builds": {"status": "Running"}}}
        (self.home / "bin/neomoon-pueue").write_text(f"#!/bin/sh\n[ $1 != status ] || echo '{json.dumps(status)}'\n")
        for ticket, before in {
            "manager-00000002": "mechanic-00000001 host-00000004\n",
            "host-00000004": "mechanic-00000001\n",
            "host-00000005": "mechanic-00000001 host-00000004\n",
            "mechanic-00000005": "mechanic-00000001 host-00000004 manager-00000002 mechanic-00000003\n",
        }.items():
            self.assertEqual(self.turn("ask", ticket), (0, before, ""), ticket)

    def test_a_ticket_that_is_no_file_of_a_build_gets_no_place(self):
        self.builds.mkdir(parents=True)
        (self.builds / "a-00000001").symlink_to("/dev/zero")
        os.mkfifo(self.builds / "a-00000002")
        (self.builds / "a-00000003").touch()
        for n in range(1, 5):
            self.assertEqual(self.turn("place", f"a-0000000{n}"), (0, "", ""))
        self.assertFalse((self.home / "claude/.services/host").exists())

    def test_a_role_asks_with_a_name_alone(self):
        host = self.home / "claude/.services/host"
        (host / "requests").mkdir(parents=True)
        (host / "results").mkdir()
        build = self.start("--", "echo", "built", PATH=os.environ["PATH"], CLAUDE_ROLE="manager")
        while not (asked := list((host / "requests").glob("*.json"))):
            time.sleep(0.05)
        request = json.loads(asked[0].read_text())
        self.assertEqual(set(request), {"id", "kind", "from", "ts"})
        answer = request | {"state": "done", "ok": False, "text": "50 builds are in the queue"}
        (host / "results" / asked[0].name).write_text(json.dumps(answer))
        out, err = build.communicate(timeout=30)
        self.assertEqual((out, err), ("built\n", "neom-turn: 50 builds are in the queue: goes by the lock alone\n"))

    def test_what_it_waits_for_is_told_as_it_changes(self):
        host = self.home / "claude/.services/host"
        (host / "requests").mkdir(parents=True)
        (host / "results").mkdir()
        self.builds.mkdir(parents=True)
        for before in ("manager-0000000a", "host-0000000b"):
            (self.builds / before).touch()
        build = self.start("--", "echo", "built", PATH=os.environ["PATH"], CLAUDE_ROLE="mechanic")
        while not (asked := list((host / "requests").glob("*.json"))):
            time.sleep(0.05)
        answer = json.loads(asked[0].read_text()) | {"state": "done", "ok": True, "text": "manager-0000000a host-0000000b"}
        (host / "results" / asked[0].name).write_text(json.dumps(answer))
        self.assertEqual(build.stderr.readline(), "neom-turn: waits for 2 builds: manager, host\n")
        (self.builds / "manager-0000000a").unlink()
        self.assertEqual(build.stderr.readline(), "neom-turn: waits for the build of host\n")
        (host / "results" / f"{asked[0].stem}.go").touch()
        self.assertEqual(build.communicate(timeout=30), ("built\n", "neom-turn: builds now\n"))


if __name__ == "__main__":
    unittest.main()
