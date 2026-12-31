"""bin/neomoon-promote: the good ref of the new tree moves forward only, and only when the checks pass."""

import isolate  # noqa: F401, I001
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
import unittest.mock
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
        (self.svc / "claude-neomacs-b").mkdir()
        (self.svc / "editor/dev").symlink_to("../claude-neomacs-b")
        self.sock = self.svc / "claude-neomacs-b/socket"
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

    def test_a_fresh_install_starts_with_its_commit_good(self):
        self.tree_result = "never asked"
        self.assertEqual(pr.first(self.repo, self.svc)[0], 0)
        self.assertEqual(self.good(), self.shas[2])
        self.assertEqual(git(self.svc / "editor/good", "rev-parse", "HEAD"), self.shas[2])
        self.assertIn("first start", (self.svc / "editor/good.log").read_text())
        self.commit("4")
        self.assertEqual(pr.first(self.repo, self.svc), (0, ""))
        # a good checkout that was deleted comes back at the good commit, not at main
        shutil.rmtree(self.svc / "editor/good")
        self.assertEqual(pr.first(self.repo, self.svc)[0], 0)
        self.assertEqual(git(self.svc / "editor/good", "rev-parse", "HEAD"), self.shas[2])

    def red(self, sha, *lines):
        """What neom-land knows of main's gate."""
        cache = self.svc / "neomoon/merge-queue/baseline.cache"
        cache.parent.mkdir(parents=True, exist_ok=True)
        head = git(self.repo, "rev-parse", "main")  # looked at again there
        cache.write_text(json.dumps({"sha": head, "lines": lines, "since": sha}))

    def test_a_main_known_to_be_red_is_refused_until_a_landing_passes(self):
        self.red(self.shas[1], "a.sh: sh -n: bad")
        code, msg = pr.promote("main", 0, repo=self.repo, svc=self.svc, reason="hotfix")
        self.assertEqual((code, self.good()), (1, None))
        self.assertIn("a.sh: sh -n: bad", msg)
        self.assertEqual(self.run_promote(self.shas[1])[0], 1)
        self.assertEqual(self.run_promote(self.shas[0])[0], 0)  # from before it
        self.red(self.shas[2])
        self.assertEqual(self.run_promote()[0], 0)

    def test_what_is_not_on_main_has_its_own_checks(self):
        self.tree_result = "next-check: size"
        git(self.repo, "checkout", "-q", "-b", "side")
        self.commit("side")
        code, msg = pr.promote("side", 0, repo=self.repo, svc=self.svc, reason="hotfix")
        self.assertEqual((code, self.good()), (1, None))
        self.assertIn("next-check", msg)
        self.assertFalse((self.svc / "editor/good").exists())

    def test_a_stall_since_the_dev_slot_started_fails(self):
        ts = time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(time.time() + 5))
        self.errors.write_text(json.dumps({"ts": ts, "kind": "stall", "slot": "b", "message": "stall of 2s"}) + "\n")
        code, msg = self.run_promote()
        self.assertEqual((code, self.good()), (1, None))
        self.assertIn("stall", msg)

    def test_another_slot_or_kind_does_not_count(self):
        ts = time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(time.time() + 5))
        self.errors.write_text(json.dumps({"ts": ts, "kind": "stall", "slot": "a"}) + "\n"
                               + json.dumps({"ts": ts, "kind": "warning", "slot": "b"}) + "\n")
        self.assertEqual(self.run_promote()[0], 0)

    def test_an_unhandled_error_from_before_the_start_does_not_count_again(self):
        def rec(after, ident, kind="unhandled"):
            ts = time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(time.time() + after))
            return json.dumps({"ts": ts, "kind": kind, "slot": "b", "id": ident}) + "\n"

        self.errors.write_text(rec(-90000, "old") + rec(5, "old") + rec(5, "new"))
        self.assertIn("logged 1 ", self.run_promote()[1])
        self.errors.write_text(rec(-90000, "old", "stall") + rec(5, "old", "stall"))
        self.assertEqual(self.run_promote()[0], 1)
        self.errors.write_text(rec(-90000, "old") + rec(5, "old"))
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
        (self.svc / "claude-neomacs").mkdir()
        (self.svc / "claude-neomacs/socket").write_text("")
        (self.svc / "editor/active").symlink_to("../claude-neomacs")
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
        self.assertEqual(self.calls[-1], (["--target", "live"], ["good", "apply"]))
        self.assertIn("slot stable: taken live", msg)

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
        self.assertEqual(self.calls[-1], (["--target", "live"], ["good", "apply"]))
        self.assertIn("slot stable: taken live", msg)

    def test_no_running_promoted_slot_says_so(self):
        (self.svc / "claude-neomacs/socket").unlink()
        _, msg = pr.promote("main", 0, repo=self.repo, svc=self.svc, reason="t")
        self.assertIn("no promoted slot is running", msg)
        self.assertEqual(self.calls, [])

    def test_a_third_promoted_slot_takes_it_by_name(self):
        screen = json.loads((ROOT / "container/screen.json").read_text())
        screen["slots"].append({"name": "calm", "id": "calm", "service": "claude-neomacs-calm", "bus": "calm", "code": "good"})
        (self.svc / "screen.json").write_text(json.dumps(screen))
        self.addCleanup(os.environ.pop, "NEOMOON_SCREEN_JSON", None)
        os.environ["NEOMOON_SCREEN_JSON"] = str(self.svc / "screen.json")
        (self.svc / "claude-neomacs-calm").mkdir()
        (self.svc / "claude-neomacs-calm/socket").write_text("")
        pr.promote("main", 0, repo=self.repo, svc=self.svc, reason="t")
        self.assertEqual(self.calls[-1], (["--target", "calm"], ["good", "apply"]))

    def test_a_promoted_slot_never_soaks_the_candidate(self):
        # the user is in DEV: editor/dev names the stable slot, which runs the good checkout
        for link, to in (("active", "claude-neomacs-b"), ("dev", "claude-neomacs")):
            (self.svc / "editor" / link).unlink()
            (self.svc / "editor" / link).symlink_to("../" + to)
        self.assertEqual(pr.dev_slot(self.svc), ("b", self.svc / "claude-neomacs-b"))


class AutoTests(unittest.TestCase):
    """--auto: the timer promotes what the dev slot runs, once it has soaked, and alarms once per failure."""

    def setUp(self):
        PromoteTests.setUp(self)
        self.alarms = []
        self.taken = True
        for name, fake in (("alarm", lambda msg: self.alarms.append(msg) or self.taken),
                           ("rpc", lambda target, words: (0, "done"))):
            self.addCleanup(setattr, pr, name, getattr(pr, name))
            setattr(pr, name, fake)
        self.sha = self.edit("one")

    commit = PromoteTests.commit
    good = PromoteTests.good
    red = PromoteTests.red

    def edit(self, text):
        """Commit a change of the editor tree."""
        (self.repo / "container/emacs-next").mkdir(parents=True, exist_ok=True)
        return self.commit(f"container/emacs-next/{text}.el")

    def auto(self, minutes=11):
        """The timer's run, MINUTES after the dev slot started (whole seconds: a commit has no finer time)."""
        at = time.time() + 2
        os.utime(self.sock, (at, at))
        self.at = at
        return self.again(minutes)

    def again(self, minutes=11):
        real = time.time
        pr.time.time = lambda: self.at + minutes * 60
        try:
            return pr.auto(repo=self.repo, svc=self.svc)
        finally:
            pr.time.time = real

    def later(self, text):
        """A commit of the editor tree an hour after the dev slot's start."""
        with unittest.mock.patch.dict(os.environ, {"GIT_COMMITTER_DATE": f"@{int(time.time()) + 3600} +0000"}):
            return self.edit(text)

    def reload(self, text="ok "):
        """The dev slot loaded main, two hours after its start."""
        health = self.sock.parent / "health"
        health.write_text(text)
        os.utime(health, (self.at + 7200,) * 2)

    def test_what_landed_after_the_start_waits_for_a_reload(self):
        two = self.later("two")
        self.auto()
        self.assertEqual(self.good(), self.sha)
        self.reload("ok files neomoon-x.el")
        self.assertEqual(self.again(131), (0, ""))
        self.reload()
        self.assertEqual(self.again(125), (0, ""))  # still soaking
        code, msg = self.again(131)
        self.assertEqual((code, self.good()), (0, two), msg)

    def test_the_dev_slots_commit_not_mains_is_promoted(self):
        self.later("two")
        code, msg = self.auto()
        self.assertEqual((code, self.good()), (0, self.sha), msg)
        self.assertEqual(self.alarms, [])
        self.assertEqual(self.again(), (0, ""))

    def test_a_commit_that_came_after_the_start_has_not_soaked_however_old_it_is(self):
        """Inbox #32: made elsewhere at 01:32, here at 10:43, and the slot runs since 10:11."""
        self.auto()
        git(self.repo, "checkout", "-q", "-b", "elsewhere")
        two = self.edit("two")   # its date is before the slot's start
        git(self.repo, "checkout", "-q", "main")
        with unittest.mock.patch.dict(os.environ, {"GIT_COMMITTER_DATE": f"@{int(self.at) + 3600} +0000"}):
            git(self.repo, "merge", "-q", "--ff-only", "elsewhere")
        self.assertEqual(self.again(70), (0, ""))
        self.assertEqual(self.good(), self.sha)
        code, msg = pr.promote(two, 0, repo=self.repo, svc=self.svc)
        self.assertEqual((code, self.good()), (1, self.sha))
        self.assertIn("before main had the candidate", msg)
        self.reload()
        code, msg = self.again(131)
        self.assertEqual((code, self.good()), (0, two), msg)

    def test_a_new_publish_replaces_the_good_one(self):
        """A publish is one parentless commit: the host's main is reset to it."""
        self.auto()
        git(self.repo, "checkout", "-q", "--orphan", "publish")
        sha = self.edit("two")
        git(self.repo, "branch", "-f", "main", sha)
        code, msg = self.auto()
        self.assertEqual((code, self.good()), (0, sha), msg)
        self.assertIn("a new publish", (self.svc / "editor/good.log").read_text())

    def test_a_main_beside_the_good_commit_alarms_once(self):
        """A publish on top of an older one: stable must not stay behind without a word."""
        base = git(self.repo, "rev-parse", self.sha + "^").strip()
        self.auto()
        git(self.repo, "checkout", "-q", "-B", "main", base)
        self.edit("two")
        code, msg = self.auto()
        self.assertEqual((code, self.good()), (1, self.sha), msg)
        self.assertIn("--replace", self.alarms[0])
        self.assertEqual(self.again(), (0, ""))
        self.assertEqual(len(self.alarms), 1)

    def test_silent_when_main_is_older_than_the_good_commit(self):
        self.later("two")
        self.auto()
        git(self.repo, "branch", "-f", "nm-good", "main")
        self.assertEqual(self.auto(), (0, ""))
        self.assertEqual(self.alarms, [])

    def test_silent_while_soaking(self):
        self.assertEqual(self.auto(9), (0, ""))
        self.assertIsNone(self.good())

    def test_silent_when_the_editor_did_not_change(self):
        self.auto()
        was = self.good()
        self.commit("other")
        self.assertEqual(self.auto(), (0, ""))
        self.assertEqual(self.good(), was)

    def test_a_failure_alarms_once_until_the_dev_slot_restarts(self):
        self.red(self.sha, "size")
        self.assertEqual(self.auto()[0], 1)
        self.assertEqual(self.again(), (0, ""))
        self.assertEqual(len(self.alarms), 1)
        self.assertIn("size", self.alarms[0])
        self.red(self.sha)
        self.at += 60
        os.utime(self.sock, (self.at, self.at))
        self.assertEqual(self.again()[0], 0)
        self.assertEqual(self.good(), self.sha)

    def test_a_lock_that_a_killed_promote_left_alarms(self):
        self.auto()
        two = self.edit("two")
        (self.repo / ".git/worktrees/good/index.lock").touch()
        self.assertEqual(self.auto()[0], 1)
        self.assertIn("index.lock", self.alarms[0])
        self.assertNotEqual(self.good(), two)

    def test_an_alarm_that_did_not_go_out_is_sent_again(self):
        self.red(self.sha, "size")
        self.taken = False
        self.auto()
        self.again()
        self.assertEqual(len(self.alarms), 2)

    def test_a_needed_restart_alarms(self):
        (self.svc / "claude-neomacs").mkdir()
        (self.svc / "claude-neomacs/socket").write_text("")
        pr.rpc = lambda target, words: (1, "refused")
        self.assertEqual(self.auto()[0], 0)
        self.assertIn("needs a restart", self.alarms[0])


if __name__ == "__main__":
    unittest.main()
