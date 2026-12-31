"""Tests of container/mechanic/editor: what the operator in 2.0's sandbox may ask of the editor, and the loop beside it."""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

EDITOR = Path(__file__).resolve().parents[2] / "container/mechanic/editor"


class EditorTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.asked = self.tmp / "mechanic/editor"
        self.asked.mkdir(parents=True)
        self.calls = self.tmp / "calls"
        daemon = self.tmp / "bin/neomoond"
        daemon.parent.mkdir()
        daemon.write_text(f'#!/bin/sh\necho "$@" >>"{self.calls}"\necho loaded\n[ ! -e "{self.tmp}/bad" ]\n')
        daemon.chmod(0o755)
        table = self.tmp / "screen.json"
        table.write_text(json.dumps({"slots": [{"name": "stable", "id": "a"}, {"name": "dev", "id": "b"}]}))
        self.promote = self.tmp / "claude/_tools/neomoon/bin/neomoon-promote"
        self.promote.parent.mkdir(parents=True)
        self.promote.write_text(f"import sys\nopen({str(self.calls)!r}, 'a').write(f'promote {{sys.argv[1:]}}\\n')\nprint('taken')\n")
        self.env = {**os.environ, "HOME": str(self.tmp), "NEOMOON_SCREEN_JSON": str(table), "MECHANIC_DIR": str(self.tmp / "mechanic"), "PATH": f"{daemon.parent}:{os.environ['PATH']}"}

    def serve(self):
        return subprocess.run(["python3", EDITOR, "serve"], env=self.env, capture_output=True, text=True, timeout=60)

    def ask(self, name):
        """What `editor NAME` prints and its exit code, with one pass of the watch once it has asked."""
        asking = subprocess.Popen(["python3", EDITOR, name], env=self.env, stdout=subprocess.PIPE, text=True)
        end = time.monotonic() + 30
        while not (self.asked / name).exists() and time.monotonic() < end:
            time.sleep(0.05)
        self.serve()
        return asking.communicate(timeout=30)[0], asking.returncode

    def test_each_request_is_its_fixed_calls(self):
        self.assertEqual(self.ask("reload"), ("loaded\ntaken\n", 0))
        self.assertEqual(self.ask("errors"), ("stable: loaded\ndev: loaded\n", 0))
        self.assertEqual(self.ask("back"), ("taken\n", 0))
        self.serve()  # nothing is asked any more
        # a slot by its id: the target `dev` is the slot that is not in use, which may be the stable one
        self.assertEqual(
            self.calls.read_text().splitlines(),
            ["rpc call live reload", "promote []", "rpc call --target a errors list", "rpc call --target b errors list", "promote ['--back']"],
        )

    def test_a_failed_call_fails_the_request(self):
        (self.tmp / "bad").touch()
        self.assertEqual(self.ask("reload"), ("loaded\ntaken\n", 1))
        (self.tmp / "bad").unlink()
        self.promote.write_text("raise SystemExit('refused')\n")
        self.assertEqual(self.ask("reload"), ("loaded\nrefused\n", 1))

    def test_other_names_and_what_is_in_a_request_are_nothing(self):
        (self.asked / "eval").write_text("(evil)")
        (self.asked / "reload").write_text("--target live files evil.el")
        self.serve()
        self.assertEqual(self.calls.read_text(), "rpc call live reload\npromote []\n")

    def test_no_link_is_followed(self):
        other = self.tmp / "other"
        other.write_text("as it was")
        for name in ("reload.tmp", "reload.reply"):
            (self.asked / name).symlink_to(other)
        (self.asked / "reload").touch()
        self.assertEqual(self.serve().returncode, 0)
        self.assertEqual(other.read_text(), "as it was")
        self.assertFalse((self.asked / "reload.reply").is_symlink())
        # nor a folder that is one
        away = self.tmp / "away"
        self.asked.rename(away)
        self.asked.symlink_to(away)
        (away / "reload").touch()
        self.assertNotEqual(self.serve().returncode, 0)
        asked = subprocess.run(["python3", EDITOR, "back"], env=self.env, capture_output=True, timeout=30)
        self.assertEqual((asked.returncode, (away / "back").exists()), (1, False))
        self.assertTrue((away / "reload").exists())

    def beside(self, daemon):
        """The loop beside DAEMON, with programs in the checkout that note that they ran and then take their time."""
        tools = self.tmp / "claude/_tools/neomoon/bin"
        tools.mkdir(parents=True, exist_ok=True)
        for name in ("neomoon-promote", "claude-disk-hygiene"):
            (tools / name).write_text(f"import os, sys, time\nopen({str(self.calls)!r}, 'a').write("
                                      f"f'{name} {{\" \".join(sys.argv[1:])}} {{os.getpid()}}\\n')\nprint('taken')\ntime.sleep(60 * len(sys.argv[1:]))\n")
        env = {**self.env, "MECHANIC_WATCH_INTERVAL": "0.1"}
        going = subprocess.Popen(["python3", "-I", EDITOR, "loop", str(daemon.pid)], env=env, stderr=subprocess.PIPE, text=True)
        self.addCleanup(going.kill)
        return going

    def until(self, done):
        end = time.monotonic() + 30
        while not done():
            self.assertLess(time.monotonic(), end)
            time.sleep(0.05)

    def daemon(self):
        daemon = subprocess.Popen(["sleep", "60"])
        self.addCleanup(daemon.wait)
        self.addCleanup(daemon.kill)
        return daemon

    def noted(self):
        return self.calls.read_text().splitlines() if self.calls.exists() else []

    def test_two_loops_do_each_thing_once_and_end_with_the_daemon(self):
        daemon = self.daemon()
        loops = [self.beside(daemon) for _ in range(2)]
        self.until(lambda: len(self.noted()) >= 2)
        asked = subprocess.run(["python3", EDITOR, "reload"], env=self.env, capture_output=True, text=True, timeout=30)
        self.assertEqual((asked.returncode, asked.stdout), (0, "loaded\ntaken\n"))
        time.sleep(0.5)  # some more passes
        ran = sorted(self.noted())
        self.assertEqual([line.rpartition(" ")[0] for line in ran[:3]],
                         ["claude-disk-hygiene clean --apply", "neomoon-promote ", "neomoon-promote --auto"])  # the second is the reload's
        self.assertEqual(ran[3:], ["rpc call live reload"])
        daemon.kill()
        for going in loops:
            self.assertEqual((going.communicate(timeout=10)[1], going.returncode), ("", 0))
        for line in ran[:3]:
            self.assertFalse(Path("/proc", line.split()[-1]).exists())
        # the next daemon's loop goes by the same times
        os.utime(self.asked.parent / "watch-promote", (time.time() - 301,) * 2)
        self.beside(self.daemon())
        self.until(lambda: len(self.noted()) > 4)
        time.sleep(0.5)
        self.assertEqual([line.split()[:2] for line in self.noted()[4:]], [["neomoon-promote", "--auto"]])

    def test_the_loop_follows_no_link_says_so_once_and_goes_on(self):
        other = self.tmp / "other"
        other.write_text("as it was")
        os.utime(other, (0, 0))
        (self.asked.parent / "watch-promote").symlink_to(other)
        (self.asked.parent / "hygiene.log").symlink_to(other)
        daemon = self.daemon()
        going = self.beside(daemon)
        time.sleep(0.5)
        (self.asked / "reload").touch()
        self.until((self.asked / "reload.reply").exists)
        daemon.kill()
        said = going.communicate(timeout=10)[1].splitlines()
        self.assertEqual(sorted(line.split(":")[1] for line in said), [" hygiene", " promote"])
        self.assertEqual((other.read_text(), other.stat().st_mtime), ("as it was", 0))
        self.assertEqual([line.rpartition(" ")[0] for line in self.noted()], ["rpc call live", "neomoon-promote "])


if __name__ == "__main__":
    unittest.main()
