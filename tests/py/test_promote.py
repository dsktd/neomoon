"""bin/neomoon-promote: the good ref of the new tree moves forward only, and only when the checks pass."""

import isolate  # noqa: F401, I001
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

from loadbin import load

ROOT = Path(__file__).resolve().parents[2]
pr = load("neomoon_promote", ROOT / "bin/neomoon-promote")


def git(cwd, *a):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], cwd=cwd, check=True,
                          capture_output=True, text=True).stdout.strip()


class PromoteTests(unittest.TestCase):
    def setUp(self):
        self.repo = Path(tempfile.mkdtemp())
        self.svc = Path(tempfile.mkdtemp())
        git(self.repo, "init", "-q", "-b", "main")
        self.shas = [self.commit(n) for n in "123"]
        (self.svc / "editor").mkdir()
        (self.svc / "emacs").mkdir()
        (self.svc / "claude-neomacs").mkdir()
        (self.svc / "editor/dev").symlink_to("../claude-neomacs")
        self.sock = self.svc / "claude-neomacs/socket"
        self.sock.write_text("")
        self.errors = self.svc / "emacs/errors.jsonl"
        self.tree_result = None
        pr.tree_failure = lambda tree: self.tree_result

    def commit(self, name):
        (self.repo / name).write_text(name)
        git(self.repo, "add", name)
        git(self.repo, "commit", "-q", "-m", name)
        return git(self.repo, "rev-parse", "HEAD")

    def run_promote(self, rev="main", soak=0):
        return pr.promote(rev, soak, repo=self.repo, svc=self.svc)

    def good(self):
        p = subprocess.run(["git", "-C", str(self.repo), "rev-parse", "-q", "--verify", pr.REF], capture_output=True, text=True)
        return p.stdout.strip() or None

    def test_a_pass_moves_the_ref_and_makes_the_checkout(self):
        code, _ = self.run_promote()
        self.assertEqual((code, self.good()), (0, self.shas[2]))
        self.assertEqual(git(self.svc / "editor/good", "rev-parse", "HEAD"), self.shas[2])
        self.assertIn("->", (self.svc / "editor/good.log").read_text())

    def test_it_moves_forward_and_never_back(self):
        self.run_promote(self.shas[1])
        self.assertEqual(self.run_promote(self.shas[2])[0], 0)
        self.assertEqual(git(self.svc / "editor/good", "rev-parse", "HEAD"), self.shas[2])
        code, msg = self.run_promote(self.shas[0])
        self.assertEqual((code, self.good()), (1, self.shas[2]))
        self.assertIn("forward", msg)

    def test_a_failed_tree_check_changes_nothing(self):
        self.tree_result = "next-check: size"
        code, msg = self.run_promote()
        self.assertEqual((code, self.good()), (1, None))
        self.assertIn("next-check", msg)
        self.assertFalse((self.svc / "editor/good").exists())

    def test_a_stall_since_the_dev_slot_started_fails(self):
        ts = time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(time.time() + 5))
        self.errors.write_text(json.dumps({"ts": ts, "kind": "stall", "slot": "a", "message": "stall of 2s"}) + "\n")
        code, msg = self.run_promote()
        self.assertEqual((code, self.good()), (1, None))
        self.assertIn("stall", msg)

    def test_another_slot_or_kind_does_not_count(self):
        ts = time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(time.time() + 5))
        self.errors.write_text(json.dumps({"ts": ts, "kind": "stall", "slot": "b"}) + "\n"
                               + json.dumps({"ts": ts, "kind": "warning", "slot": "a"}) + "\n")
        self.assertEqual(self.run_promote()[0], 0)

    def test_the_dev_slot_must_have_soaked(self):
        code, msg = self.run_promote(soak=10)
        self.assertEqual(code, 1)
        self.assertIn("of 10 minutes", msg)

    def test_a_dev_slot_older_than_the_commit_fails(self):
        old = time.time() - 3600
        os.utime(self.sock, (old, old))
        code, msg = self.run_promote()
        self.assertEqual(code, 1)
        self.assertIn("before", msg)

    def test_no_dev_socket_fails(self):
        self.sock.unlink()
        self.assertEqual(self.run_promote()[0], 1)

    def test_unknown_revision(self):
        self.assertEqual(self.run_promote("nope")[0], 2)


class LivePromoteTests(unittest.TestCase):
    """A promote reaches the running stable slot: live reload, or a restart when files went."""

    commit = PromoteTests.commit

    def setUp(self):
        PromoteTests.setUp(self)
        (self.svc / "claude-neomacs/stable").write_text("")
        (self.svc / "editor/active").symlink_to("../claude-neomacs")
        (self.svc / "editor/dev").unlink()
        (self.svc / "claude-neomacs-b").mkdir()
        (self.svc / "editor/dev").symlink_to("../claude-neomacs-b")
        self.calls = []
        pr.rpc = lambda target, words: (self.calls.append((target, words)) or (0, "((state . \"done\"))"))

    def test_replace_takes_a_non_descendant_and_logs_why(self):
        pr.promote(self.shas[2], 0, repo=self.repo, svc=self.svc, reason="t")
        git(self.repo, "checkout", "-q", "-b", "side", self.shas[1])
        side = self.commit("side")
        self.assertEqual(pr.promote(side, 0, repo=self.repo, svc=self.svc, reason="t")[0], 1)
        code, _ = pr.promote(side, 0, repo=self.repo, svc=self.svc, reason="t", replace="main supersedes")
        self.assertEqual(code, 0)
        self.assertIn("replaces: main supersedes", (self.svc / "editor/good.log").read_text())

    def test_no_soak_skips_the_soak_and_logs_the_reason(self):
        code, _ = pr.promote("main", 10, repo=self.repo, svc=self.svc, reason="hotfix stall")
        self.assertEqual(code, 0)
        self.assertIn("no soak: hotfix stall", (self.svc / "editor/good.log").read_text())

    def test_the_active_stable_slot_reloads_live(self):
        pr.promote(self.shas[1], 0, repo=self.repo, svc=self.svc, reason="t")
        code, msg = pr.promote(self.shas[2], 0, repo=self.repo, svc=self.svc, reason="t")
        self.assertEqual(code, 0)
        self.assertEqual(self.calls[-1], ("live", ["good", "apply"]))
        self.assertIn("stable slot a: taken live", msg)

    def test_a_removed_file_asks_for_a_restart_and_does_not_reload(self):
        (self.repo / "container/emacs-next").mkdir(parents=True)
        (self.repo / "container/emacs-next/nm-x.el").write_text(";; x\n")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-q", "-m", "x")
        first = git(self.repo, "rev-parse", "HEAD")
        pr.promote(first, 0, repo=self.repo, svc=self.svc, reason="t")
        git(self.repo, "rm", "-q", "container/emacs-next/nm-x.el")
        git(self.repo, "commit", "-q", "-m", "rm")
        self.calls.clear()
        code, msg = pr.promote("main", 0, repo=self.repo, svc=self.svc, reason="t")
        self.assertEqual(code, 0)
        self.assertEqual(self.calls, [])
        self.assertIn("needs a restart", msg)

    def test_a_renamed_device_file_still_reloads_live(self):
        (self.repo / "container/emacs-next/phone").mkdir(parents=True)
        (self.repo / "container/emacs-next/phone/nm-p.el").write_text(";; p\n")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-q", "-m", "p")
        pr.promote("main", 0, repo=self.repo, svc=self.svc, reason="t")
        git(self.repo, "mv", "container/emacs-next/phone/nm-p.el", "container/emacs-next/phone/neomoon-p.el")
        git(self.repo, "commit", "-q", "-m", "mv")
        self.calls.clear()
        code, msg = pr.promote("main", 0, repo=self.repo, svc=self.svc, reason="t")
        self.assertEqual(code, 0)
        self.assertEqual(self.calls[-1], ("live", ["good", "apply"]))
        self.assertIn("stable slot a: taken live", msg)

    def test_no_running_stable_slot_says_so(self):
        (self.svc / "claude-neomacs/stable").unlink()
        _, msg = pr.promote("main", 0, repo=self.repo, svc=self.svc, reason="t")
        self.assertIn("no stable slot is running", msg)
        self.assertEqual(self.calls, [])
