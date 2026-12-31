"""bin/neom-land take: two hosts' mains become one, whichever host does it, and a conflict has one resolver."""

import isolate  # noqa: F401, I001
import json
import os
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

BIN = Path(__file__).resolve().parents[2] / "bin/neom-land"
PLUGIN = "container/channels/neomoon/.claude-plugin/plugin.json"
GATE = "import sys, pathlib\nbad = (pathlib.Path(sys.argv[1]) / 'fail').exists()\nprint('broken' if bad else '')\nsys.exit(bad)\n"


def git(cwd, *a, when=None):
    env = {**os.environ, **({"GIT_COMMITTER_DATE": f"@{when} +0000"} if when else {})}
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], cwd=cwd, check=True, capture_output=True, text=True, env=env).stdout.strip()


class Host:
    """A host: its repository, on main, and what neom-land needs beside it."""

    def __init__(self, top, name, clone=None):
        self.name, self.dir = name, top / name
        self.repo = self.dir / "repo"
        self.dir.mkdir()
        if clone:
            git(top, "clone", "-q", clone.repo, self.repo)
        else:
            self.repo.mkdir()
            git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "config", "user.name", "t")
        git(self.repo, "config", "user.email", "t@t")
        (self.dir / "gate.py").write_text(GATE)
        self.env = {**os.environ, "REPO": str(self.repo), "LEASE_FILE": str(self.dir / "lease"), "NEOMOON_JOINS": str(self.dir / "joins"),
                    "NEOMOON_MERGE_QUEUE": str(self.dir / "mq"), "NEOMOON_METRICS_DB": str(self.dir / "metrics.sqlite"),
                    "NEOMOON_GATE": str(self.dir / "gate.py"), "NEOMOON_MAIN_RED_QUIET": "1"}

    def commit(self, when, version=None, **files):
        for name, text in files.items():
            (self.repo / name).write_text(text)
        if version:
            f = self.repo / PLUGIN
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_text(json.dumps({"name": "neomoon", "version": version, "description": "x"}, indent=2) + "\n")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", " ".join(files) or "v", when=when)

    def take(self, other):
        git(self.repo, "fetch", "-q", other.repo, f"+main:refs/remotes/hosts/{other.name}")
        return self.land("take", other.name)

    def land(self, *a):
        return subprocess.run([BIN, *a], env=self.env, capture_output=True, text=True, timeout=60)

    def head(self):
        return git(self.repo, "rev-parse", "main")

    def read(self, name):
        return git(self.repo, "show", f"main:{name}")

    def version(self):
        return json.loads(self.read(PLUGIN))["version"]


class TakeTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.a = Host(Path(tmp.name), "laptop")
        self.a.commit(100, "0.1.1", shared="1\n")
        self.b = Host(Path(tmp.name), "desktop", clone=self.a)

    def ok(self, r):
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def test_a_host_that_only_lags_goes_forward(self):
        self.b.commit(200, "0.1.2", x="x")
        self.assertIn("took in 1 commit(s) from desktop", self.ok(self.a.take(self.b)))
        self.assertEqual(self.a.head(), self.b.head())
        self.assertIn("nothing new", self.ok(self.b.take(self.a)))

    def test_both_hosts_make_the_same_join_and_are_done(self):
        self.a.commit(200, "0.1.2", mine="a")
        self.b.commit(300, "0.1.4", theirs="b")
        # neither has seen the other's join
        a, b = self.a.head(), self.b.head()
        self.ok(self.a.take(self.b))
        git(self.b.repo, "fetch", "-q", self.a.repo, f"+{a}:refs/remotes/hosts/laptop")
        self.ok(self.b.land("take", "laptop"))
        self.assertEqual(self.a.head(), self.b.head())
        self.assertEqual((self.a.read("mine"), self.a.read("theirs"), self.a.version()), ("a", "b", "0.1.5"))
        self.assertEqual(set(git(self.a.repo, "log", "-1", "--format=%P").split()), {a, b})
        self.assertFalse((self.a.dir / "joins/desktop").exists())
        self.assertFalse((self.a.dir / "lease").exists())

    def test_a_squashed_publish_is_known_by_its_tree(self):
        self.a.commit(200, "0.1.2", shared="1\n2\n")
        # the desktop follows a publish: a commit without a history that has main's tree, and goes on from it
        squash = git(self.a.repo, "commit-tree", "main^{tree}", "-m", "publish")
        git(self.b.repo, "fetch", "-q", self.a.repo, squash)
        git(self.b.repo, "reset", "-q", "--hard", squash)
        self.b.commit(300, "0.1.3", shared="1\n2\nb\n")
        self.a.commit(400, "0.1.3", other="a")
        self.ok(self.a.take(self.b))
        self.assertEqual((self.a.read("shared"), self.a.read("other")), ("1\n2\nb", "a"))

    def test_a_conflict_is_resolved_by_the_host_that_landed_last(self):
        self.b.commit(200, "0.1.2", shared="b\n")
        self.a.commit(300, "0.1.2", shared="a\n")
        before = self.a.head(), self.b.head()
        r = self.b.take(self.a)
        self.assertEqual(r.returncode, 3)
        self.assertIn("laptop landed last", r.stderr)
        self.assertFalse((self.b.dir / "joins/laptop").exists())
        r = self.a.take(self.b)
        self.assertEqual(r.returncode, 1)
        self.assertIn("conflict in shared", r.stderr)
        self.assertEqual((self.a.head(), self.b.head()), before)
        self.assertEqual(self.a.take(self.b).returncode, 4)
        # main moves on while somebody resolves it
        self.a.commit(400, "0.1.3", later="a")
        wt = self.a.dir / "joins/desktop/neomoon"
        (wt / "shared").write_text("a and b\n")
        git(wt, "add", "-A")
        git(wt, "commit", "-q", "--no-edit")
        self.ok(self.a.land("join/desktop"))
        self.assertEqual((self.a.read("shared"), self.a.read("later")), ("a and b", "a"))
        # the other host goes forward to it, and the worktree of the join does not stay in the way
        self.ok(self.b.take(self.a))
        self.assertEqual(self.a.head(), self.b.head())
        self.b.commit(500, "0.1.9", more="b")
        self.ok(self.a.take(self.b))
        self.assertEqual(self.a.head(), self.b.head())

    def test_a_join_that_fails_the_gate_leaves_main_alone(self):
        self.a.commit(200, "0.1.2", x="a")
        self.b.commit(300, "0.1.2", fail="b")
        before = self.a.head()
        r = self.a.take(self.b)
        self.assertEqual(r.returncode, 3)
        self.assertIn("broken", r.stderr)
        self.assertEqual(self.a.head(), before)

    def test_a_join_whose_process_died_is_made_again(self):
        self.b.commit(200, "0.1.2", x="x")
        git(self.a.repo, "fetch", "-q", self.b.repo, "+main:refs/remotes/hosts/desktop")
        git(self.a.repo, "worktree", "add", "-q", "-b", "join/desktop", self.a.dir / "joins/desktop/neomoon", "hosts/desktop")
        (self.a.dir / "lease").write_text(json.dumps({"holder": "manager", "since": int(time.time()), "scope": "take in desktop"}))
        self.b.commit(300, "0.1.3", y="y")
        # a landing of another role is not stopped by what it left, nor is the join
        git(self.a.repo, "worktree", "add", "-q", "-b", "feat", self.a.dir / "feat")
        (self.a.dir / "feat/z").write_text("z")
        git(self.a.dir / "feat", "add", "z")
        git(self.a.dir / "feat", "commit", "-q", "-m", "z")
        self.ok(self.a.land("feat", "wait", "0", "as", "mechanic"))
        self.ok(self.a.take(self.b))
        self.assertEqual((self.a.read("x"), self.a.read("y"), self.a.read("z")), ("x", "y", "z"))
        self.assertFalse((self.a.dir / "lease").exists())

    def test_a_join_that_is_cut_off_in_its_gate_is_made_again(self):
        self.a.commit(200, "0.1.2", mine="a")
        self.b.commit(300, "0.1.2", theirs="b")
        git(self.a.repo, "fetch", "-q", self.b.repo, "+main:refs/remotes/hosts/desktop")
        gate = self.a.dir / "gate.py"
        gate.write_text(f"import pathlib, time\npathlib.Path({str(self.a.dir / 'gating')!r}).touch()\ntime.sleep(60)\n")
        p = subprocess.Popen([BIN, "take", "desktop"], env=self.a.env, start_new_session=True)
        until = time.monotonic() + 20
        while not (self.a.dir / "gating").exists() and time.monotonic() < until:
            time.sleep(0.05)
        os.killpg(p.pid, signal.SIGKILL)  # as the end of a sandbox does
        p.wait()
        gate.write_text(GATE)
        git(self.a.repo, "worktree", "lock", self.a.dir / "joins/desktop/neomoon")  # as git leaves one that it was still making
        self.ok(self.a.land("take", "desktop"))
        self.assertEqual((self.a.read("mine"), self.a.read("theirs")), ("a", "b"))
        self.assertFalse((self.a.dir / "joins/desktop").exists())

    def test_what_is_no_host_is_refused(self):
        self.assertEqual(self.a.land("take", "../x").returncode, 2)
        self.assertEqual(self.a.land("take", "nowhere").returncode, 1)


if __name__ == "__main__":
    unittest.main()
