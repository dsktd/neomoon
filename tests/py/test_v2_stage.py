"""nix/v2-stage.py: what it takes out of a clone that a sandbox can write, and what it keeps of a build. In a home of its
own with a stand-in for nix; the units, the lock and a real Nix are in nix/v2-trial-check.nix.
Needs bwrap: nix shell nixpkgs#bubblewrap nixpkgs#git -c python3 tests/py/test_v2_stage.py"""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

STAGE = Path(__file__).resolve().parents[2] / "nix/v2-stage.py"
# `set.json` beside it: the host's settings, and the builds that fail. It writes down each build, and what it sees
# that is not its own
NIX = f"""#!{os.path.realpath(sys.executable)} -I
import json, os, pathlib, sys
here, args = pathlib.Path(__file__).parent, sys.argv[1:]
told = json.loads((here / "set.json").read_text())
if "config" in args:
    print(told[args[-1]])
    sys.exit()
hidden = here.parents[5] / "secret", here.parents[1] / "result.json", pathlib.Path("/etc/group"), pathlib.Path("/nix/var/nix/db")
seen = [str(path) for path in hidden if path.exists()]
with open(here / "builds", "a") as file:
    file.write(json.dumps([args[-1], seen]) + "\\n")
if any(args[-1].endswith(name) for name in told["red"]):
    sys.exit(1)
if "--out-link" in args:
    os.symlink("/nix", args[args.index("--out-link") + 1])
"""


def git(cwd, *a):
    cmd = ["git", "-c", "user.name=t", "-c", "user.email=t@t", *map(str, a)]
    return subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


@unittest.skipUnless(shutil.which("bwrap"), "no bwrap")
class StageTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.home, ignore_errors=True)
        (self.home / "secret").write_text("the user's")
        self.clone = self.home / "claude/.bare/neomoon.git"
        self.work = self.home / "work"
        git(self.home, "init", "-b", "main", self.work)
        self.staging = self.home / ".local/state/neomoon-v2/staging"
        self.bin = self.staging / "home/bin"
        self.bin.mkdir(parents=True)
        (self.bin / "nix").write_text(NIX)
        (self.bin / "nix").chmod(0o755)
        self.host()
        self.first = self.land("first")
        git(self.home, "clone", "--bare", self.work, self.clone)

    def host(self, red=(), **more):
        told = {"sandbox": "true", "sandbox-fallback": "false", "red": red, **more}
        (self.bin / "set.json").write_text(json.dumps(told))

    def land(self, name):
        (self.work / "a").write_text(name)
        git(self.work, "add", "a")
        git(self.work, "commit", "-m", name)
        if self.clone.exists():
            git(self.work, "push", "--force", self.clone, "main")
        return git(self.work, "rev-parse", "HEAD")

    def stage(self, code=0):
        """What the program says; and `self.said`, its result."""
        env = {**os.environ, "HOME": str(self.home), "PATH": f"{self.bin}:{os.environ['PATH']}"}
        done = subprocess.run([sys.executable, "-I", STAGE, self.clone], env=env, capture_output=True, text=True)
        self.assertEqual(done.returncode, code, done.stderr)
        file = self.staging / "result.json"
        self.said = json.loads(file.read_text()) if file.exists() else None
        self.assertFalse((self.staging.parent / "generations").exists())
        return done.stdout + done.stderr

    def builds(self):
        file = self.bin / "builds"
        return [json.loads(line) for line in file.read_text().splitlines()] if file.exists() else []

    def roots(self):
        return [p.name for p in (self.staging / "roots").iterdir()]

    def test_what_passed_is_kept_and_not_built_again(self):
        self.stage()
        self.assertEqual(self.said["tried"]["result"], "passed")
        self.assertEqual((self.said["staged"]["commit"], self.said["staged"]["package"]), (self.first, "/nix"))
        self.assertEqual(self.roots(), [self.first])
        # both of that commit, and the evaluation sees nothing that is not its own
        self.assertEqual([(self.first in what, seen) for what, seen in self.builds()], [(True, [])] * 2)
        self.stage()
        self.assertEqual(len(self.builds()), 2)

    def test_a_red_one_stages_nothing(self):
        self.stage()
        second = self.land("second")
        for red, why in ((["-tests"], "tests failed"), (["#neomoon-v2^out"], "package failed")):
            with self.subTest(why):
                self.host(red=red)
                self.stage(code=1)
                self.assertEqual((self.said["tried"]["commit"], self.said["tried"]["result"]), (second, why))
                self.assertEqual(self.said["staged"]["commit"], self.first)
                self.assertEqual(self.roots(), [self.first])

    def test_nothing_is_built_without_nixs_sandbox(self):
        for more in ({"sandbox": "false"}, {"sandbox": "relaxed"}, {"sandbox-fallback": "true"}):
            with self.subTest(more):
                self.host(**more)
                self.assertIn("nothing is built", self.stage(code=1))
                self.assertEqual(self.builds(), [])

    def test_main_may_go_back(self):
        self.land("second")
        self.stage()
        git(self.work, "reset", "--hard", self.first)
        third = self.land("third")
        self.stage()
        self.assertEqual(self.said["staged"]["commit"], third)

    def test_the_clones_configuration_runs_nothing(self):
        ran = self.home / "ran"
        evil = self.home / "evil"
        evil.write_text(f"#!/bin/sh\ntouch {ran}\nexit 1\n")
        evil.chmod(0o755)
        for name in os.listdir(self.clone / "hooks") + ["reference-transaction", "post-index-change"]:
            shutil.copy(evil, self.clone / "hooks" / name.removesuffix(".sample"))
        # git fetches what is missing from a remote that promised it, with a program that the configuration names
        for key, value in (
            ("core.fsmonitor", evil),
            ("core.pager", evil),
            ("core.sshCommand", evil),
            ("remote.origin.url", self.work),
            ("remote.origin.promisor", "true"),
            ("remote.origin.uploadpack", evil),
        ):
            git(self.clone, "config", key, value)
        self.stage()
        self.assertEqual(self.said["staged"]["commit"], self.first)
        gone = "1" * 40
        (self.clone / "refs/heads/main").write_text(f"{gone}\n")
        # it is a trap: git by itself runs the program
        subprocess.run(["git", "-C", self.clone, "cat-file", "-e", gone], capture_output=True)
        self.assertTrue(ran.exists())
        ran.unlink()
        self.assertIn("git failed", self.stage(code=1))
        self.assertFalse(ran.exists())


if __name__ == "__main__":
    unittest.main()
