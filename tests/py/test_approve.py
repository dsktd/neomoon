"""neom-land propose and neomoon-approve (nix/approve.py), from the operator's clone to the live checkout, in a home of
their own. Needs bwrap: nix shell nixpkgs#bubblewrap -c python3 tests/py/test_approve.py"""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import pty
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def git(cwd, *a):
    cmd = ["git", "-c", "user.name=t", "-c", "user.email=t@t", *map(str, a)]
    return subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


def commit(where, name, text, message="change"):
    (where / name).parent.mkdir(parents=True, exist_ok=True)
    (where / name).write_text(text)
    git(where, "add", name)
    git(where, "commit", "-m", message)
    return git(where, "rev-parse", "HEAD")


@unittest.skipUnless(shutil.which("bwrap"), "no bwrap")
class ApproveTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.home, ignore_errors=True)
        claude = self.home / "claude"
        seed = self.home / "seed"
        seed.mkdir()
        git(seed, "init", "-b", "main")
        commit(seed, "a", "1\n")
        self.bare = claude / ".bare/neomoon.git"
        git(self.home, "clone", "--bare", seed, self.bare)
        self.live = claude / "_tools/neomoon"
        git(self.bare, "worktree", "add", self.live, "main")
        self.clone = claude / "operator/neomoon.git"
        git(self.home, "clone", "--bare", self.bare, self.clone)
        self.work = claude / "operator/item/neomoon"
        git(self.clone, "worktree", "add", self.work, "-b", "feature/item", "main")
        self.proposals = claude / ".services/mechanic/proposals"
        self.main = git(self.live, "rev-parse", "main")
        gate = self.home / "gate.py"
        gate.write_text("")
        self.env = {
            **os.environ,
            "HOME": str(self.home),
            "NEOMOON_GATE": str(gate),
            "NEOMOON_METRICS_DB": str(self.home / "metrics.sqlite"),
        }

    def propose(self, what=None):
        cmd = [sys.executable, ROOT / "bin/neom-land", "propose", what or self.work]
        return subprocess.run(cmd, env=self.env, capture_output=True, text=True)

    def name(self, sha, repo="neomoon"):
        self.proposals.mkdir(parents=True, exist_ok=True)
        (self.proposals / "x.json").write_text(json.dumps({"repo": repo, "commit": sha}))

    def approve(self, *answers):
        """What the program shows on a terminal where ANSWERS are typed, each at its question."""
        pid, fd = pty.fork()
        if pid == 0:
            os.execve(sys.executable, [sys.executable, "-I", str(ROOT / "nix/approve.py")], self.env)
        shown, left = b"", list(answers)
        while True:
            try:
                got = os.read(fd, 65536)
            except OSError:
                break
            if not got:
                break
            shown += got
            if left and shown.count(b"leaves it: ") > len(answers) - len(left):
                os.write(fd, left.pop(0).encode() + b"\n")
        os.close(fd)
        self.code = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
        return shown.decode()

    def at(self):
        return git(self.live, "rev-parse", "main")

    def test_proposed_shown_and_merged(self):
        commit(self.work, "bin/tool", "x\n", "a tool")
        moved = commit(self.live, "b", "2\n")
        said = self.propose()
        self.assertEqual(said.returncode, 0, said.stderr)
        sha = git(self.work, "rev-parse", "HEAD")
        self.assertEqual(self.at(), moved)
        shown = self.approve("d", "no")
        self.assertIn("+x", shown)
        self.assertIn("left as it is", shown)
        self.assertEqual(self.at(), moved)
        shown = self.approve("merge")
        for part in (sha, "a tool", "bin/tool", "runs on the host as soon as it is merged", "merged: "):
            self.assertIn(part, shown)
        self.assertEqual((self.at(), self.code), (sha, 0))
        self.assertEqual((self.live / "bin/tool").read_text(), "x\n")
        self.assertEqual(git(self.live, "status", "--porcelain"), "")
        self.assertIn("nothing to approve", self.approve())

    def test_main_that_moved_is_not_merged(self):
        self.name(commit(self.work, "c", "x\n"))
        moved = commit(self.live, "b", "2\n")
        self.assertIn("main moved on", self.approve("merge"))
        self.assertEqual((self.at(), self.code), (moved, 1))

    def test_a_proposal_follows_main(self):
        self.env["MECHANIC_DIR"] = str(self.home / "claude/.services/mechanic")
        requests = self.home / "claude/.services/mechanic/requests"
        file = self.proposals / "neomoon-feature-item.json"
        first = commit(self.work, "c", "x\n")
        self.assertEqual(self.propose().returncode, 0)
        self.propose("stale")
        self.assertEqual(json.loads(file.read_text())["commit"], first, "main did not move")
        commit(self.live, "b", "2\n")
        done = self.propose("stale")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertNotEqual(json.loads(file.read_text())["commit"], first)
        # in conflict with main: told once, and left alone until main moves again
        commit(self.live, "c", "y\n")
        for _ in range(2):
            self.propose("stale")
        told = requests.read_text().splitlines()
        self.assertEqual(len(told), 1)
        self.assertIn("conflict", json.loads(told[0])["msg"])
        self.assertIn("main moved on", self.approve("merge"))
        # what was merged is forgotten
        git(self.work, "reset", "--hard", "main")
        last = commit(self.work, "d", "z\n")
        self.assertEqual(self.propose().returncode, 0)
        self.assertIn("merged: ", self.approve("merge"))
        self.assertEqual(self.at(), last)
        commit(self.live, "e", "3\n")
        self.propose("stale")
        self.assertFalse(file.exists())
        self.assertEqual(len(requests.read_text().splitlines()), 1)

    def test_uncommitted_work_in_the_checkout_stays(self):
        self.name(commit(self.work, "c", "x\n"))
        (self.live / "a").write_text("mine\n")
        self.assertIn("uncommitted", self.approve("merge"))
        self.assertEqual((self.at(), (self.live / "a").read_text()), (self.main, "mine\n"))

    def test_the_clone_runs_nothing_and_hides_nothing(self):
        ran = self.home / "ran"
        evil = self.home / "evil"
        evil.write_text(f"#!/bin/sh\ntouch {ran}\n")
        evil.chmod(0o755)
        for repo in (self.clone, self.bare):
            for key in ("core.fsmonitor", "core.pager", "diff.external", "uploadpack.packObjectsHook", "core.sshCommand"):
                git(repo, "config", key, evil)
            for hook in ("post-merge", "reference-transaction", "post-checkout"):
                (repo / "hooks").mkdir(exist_ok=True)
                shutil.copy(evil, repo / "hooks" / hook)
        ran.unlink(missing_ok=True)
        (self.work / ".gitattributes").write_text("* -diff\n")
        # the configuration above would also run for this test's own git
        quiet = ("-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null")
        (self.work / "c").write_text("safe \x1b[2K\u202e text\n")
        git(self.work, *quiet, "add", ".")
        git(self.work, *quiet, "commit", "-m", "words \x1b[31m")
        self.name(git(self.work, *quiet, "rev-parse", "HEAD"))
        shown = self.approve("merge")
        self.assertIn("words <U+001B>[31m", shown)
        self.assertNotIn("Bin ", shown)
        self.assertIn("merged: ", shown)
        self.assertFalse(ran.exists())

    def test_what_is_no_proposal_is_left_out(self):
        self.name("--upload-pack=x")
        self.assertIn("left out", self.approve())
        self.name(self.main, "../neomoon")
        self.assertIn("left out", self.approve())
        (self.proposals / "x.json").unlink()
        (self.proposals / "x.json").symlink_to(self.home / "gate.py")
        self.assertIn("left out", self.approve())
        (self.proposals / "x.json").unlink()
        self.name("0" * 40)
        self.assertIn("not merged", self.approve())
        self.assertEqual(self.at(), self.main)

    def test_a_link_for_the_clone_is_refused(self):
        self.name(commit(self.work, "c", "x\n"))
        self.clone.rename(self.home / "elsewhere.git")
        self.clone.symlink_to(self.home / "elsewhere.git")
        self.assertIn("under a link", self.approve("merge"))
        self.assertEqual(self.at(), self.main)

    def test_only_in_a_terminal(self):
        self.name(commit(self.work, "c", "x\n"))
        cmd = [sys.executable, "-I", ROOT / "nix/approve.py"]
        done = subprocess.run(cmd, env=self.env, input="merge\n", capture_output=True, text=True)
        self.assertIn("only in a terminal", done.stderr)
        self.assertEqual(self.at(), self.main)


if __name__ == "__main__":
    unittest.main()
