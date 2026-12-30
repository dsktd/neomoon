"""Tests of container/mechanic/editor: what the operator in 2.0's sandbox may ask of the editor."""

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
        self.env = {**os.environ, "NEOMOON_SCREEN_JSON": str(table),"MECHANIC_DIR": str(self.tmp / "mechanic"), "PATH": f"{daemon.parent}:{os.environ['PATH']}"}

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
        self.assertEqual(self.ask("reload"), ("loaded\n", 0))
        self.assertEqual(self.ask("errors"), ("stable: loaded\ndev: loaded\n", 0))
        self.serve()  # nothing is asked any more
        # a slot by its id: the target `dev` is the slot that is not in use, which may be the stable one
        self.assertEqual(
            self.calls.read_text().splitlines(),
            ["rpc call live reload", "rpc call --target a errors list", "rpc call --target b errors list"],
        )

    def test_a_failed_call_fails_the_request(self):
        (self.tmp / "bad").touch()
        self.assertEqual(self.ask("reload"), ("loaded\n", 1))

    def test_other_names_and_what_is_in_a_request_are_nothing(self):
        (self.asked / "eval").write_text("(evil)")
        (self.asked / "reload").write_text("--target live files evil.el")
        self.serve()
        self.assertEqual(self.calls.read_text(), "rpc call live reload\n")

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
        self.assertTrue((away / "reload").exists())


if __name__ == "__main__":
    unittest.main()
