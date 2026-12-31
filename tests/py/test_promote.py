"""bin/neomoon-promote: main's editor code is checked, loaded and only then good; what fails goes back, wherever it is cut off."""

import isolate  # noqa: F401, I001
import json
import os
import shutil
import socket
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from loadbin import load

ROOT = Path(__file__).resolve().parents[2]
pr = load("neomoon_promote", ROOT / "bin/neomoon-promote")
gate = load("neom_gate", ROOT / "bin/neom-gate")
FILE = "container/emacs-next/neomoon-x.el"


def git(cwd, *a):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], cwd=cwd, check=True,
                          capture_output=True, text=True).stdout.strip()


class Cut(BaseException):
    """A kill."""


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.repo, self.svc = self.tmp / "repo", self.tmp / "svc"
        for folder in (self.repo, self.svc / "editor", self.svc / "claude-neomacs"):
            folder.mkdir(parents=True)
        git(self.repo, "init", "-q", "-b", "main")

    def land(self, text, name=FILE):
        (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
        (self.repo / name).write_text(text)
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", text[:20])
        return git(self.repo, "rev-parse", "HEAD")


class PassTests(Base):
    """The editor is a stand-in: it runs the text its checkout had at its last load, and cannot load a `bad` one."""

    def setUp(self):
        super().setUp()
        self.good_file = self.svc / "editor/good" / FILE
        self.checked, self.alarms, self.bus, self.answers, self.old_code = [], [], True, True, False
        self.refuse, self.errors = None, []
        sock = self.enterContext(socket.socket(socket.AF_UNIX))
        sock.bind(str(self.svc / "claude-neomacs/socket"))
        sock.listen(4096)
        fakes = {"rpc": self.rpc, "neomacs": lambda svc: "neomacs", "alarm": lambda said: self.bus and not self.alarms.append(said),
                 "load_failure": lambda program, old, sha, repo: self.checked.append((old, sha)) or self.refuse}
        for name, fake in fakes.items():
            self.enterContext(mock.patch.object(pr, name, fake))
        self.one = self.land("one")
        pr.first(self.svc, repo=self.repo)
        self.start()

    def start(self):
        self.runs, self.errors = self.good_file.read_text(), []

    def rpc(self, target, words):
        self.assertEqual(target, ["--target", "a"])
        if not self.answers:
            return 1, "timeout"
        if words == ["live", "result"]:
            return 0, json.dumps({"errors": self.errors, "verify": "errors" if self.errors else "ok"})
        if words == ["good", "apply"]:
            text = self.good_file.read_text()
            self.errors = ["neomoon-x.el: boom"] if "bad" in text else []
            self.runs = text if not self.errors else "half " + text
            return (1, "failed: boom") if self.errors and not self.old_code else (0, "done")
        return 0, "up"

    def take(self):
        return pr.take(self.svc, self.repo)

    def ref(self, name=pr.REF):
        return pr.commit(name, self.repo)

    def held(self):
        return pr.held(self.svc)

    def settled(self, sha, text):
        """The ref, the checkout and the running code are one."""
        self.assertEqual((self.ref(), git(self.svc / "editor/good", "rev-parse", "HEAD")), (sha, sha))
        self.assertEqual((self.good_file.read_text(), self.runs), (text, text))
        self.assertFalse((self.svc / "editor/loading").exists())

    def test_new_code_is_checked_loaded_and_then_good(self):
        two = self.land("two")
        code, said = self.take()
        self.assertEqual((code, self.checked), (0, [(self.one, two)]), said)
        self.settled(two, "two")
        self.assertEqual(self.ref(pr.BEFORE), self.one)
        self.assertIn(f"{self.one[:12]} -> {two[:12]} loaded", (self.svc / "editor/good.log").read_text())
        self.land("docs", "docs/x.md")
        self.assertEqual(self.take(), (0, ""))
        self.settled(two, "two")
        self.assertEqual(self.alarms, [])

    def test_what_the_check_refuses_never_reaches_the_editor_and_wakes_once(self):
        self.refuse = "check, reload: slots changed"
        two = self.land("two")
        self.bus = False
        self.assertEqual(self.take()[0], 1)
        self.settled(self.one, "one")
        self.bus = True  # the alarm that did not go out goes with the next pass
        for _ in range(3):
            self.assertEqual(self.take()[0], 0)
        self.assertEqual((len(self.alarms), len(self.checked), self.held()), (1, 1, (two, "")))
        self.assertIn("slots changed", self.alarms[0])
        self.refuse = None
        three = self.land("three")
        self.take()
        self.settled(three, "three")
        self.assertEqual(self.held(), (None, ""))

    def test_a_load_error_puts_the_old_code_back(self):
        for self.old_code in (False, True):  # an editor from before this says that such a load went well
            with self.subTest(old_code=self.old_code):
                self.alarms.clear()
                bad = self.land(f"bad {self.old_code}")
                self.assertEqual(self.take()[0], 1)
                self.settled(self.one, "one")
                self.assertEqual(self.take()[0], 0)
                self.assertEqual((len(self.alarms), self.held()), (1, (bad, "")))
                self.assertIn("boom", self.alarms[0])
                self.assertNotIn("restart", self.alarms[0])

    def test_a_way_back_that_fails_says_restart_and_does_none(self):
        self.land("bad")
        real = pr.apply
        with mock.patch.object(pr, "apply", lambda slots: real(slots) or "stable: stuck"):
            self.assertEqual(self.take()[0], 1)
        self.assertEqual(self.ref(), self.one)
        self.assertEqual(len(self.alarms), 1)
        self.assertIn("restart needed", self.alarms[0])

    def test_a_pass_that_is_cut_off_anywhere_is_repaired_by_the_next(self):
        steps = ("git", "rpc", "write", "alarm")
        for text in ("two", "bad"):
            for late in (False, True):
                left = 0
                while True:
                    left += 1
                    count = 0

                    def cutting(real):
                        def step(*args, **more):
                            nonlocal count
                            count += 1
                            if count == left and not late:
                                raise Cut
                            said = real(*args, **more)
                            if count == left:
                                raise Cut
                            return said
                        return step

                    good, runs = self.ref(), self.runs
                    self.alarms.clear()
                    new = self.land(f"{text} {late} {left}")
                    with self.subTest(text=text, late=late, step=left):
                        with mock.patch.multiple(pr, **{name: cutting(getattr(pr, name)) for name in steps}):
                            try:
                                self.take()
                            except Cut:
                                pass
                        # what git leaves when it is killed at its work
                        own = pr.git_dir(self.svc, self.repo)[1]
                        (own / "index.lock").touch()
                        if (self.svc / "editor/loading").exists():
                            self.good_file.write_text("half a file")
                        self.take()
                        self.take()
                        if text == "bad":
                            self.settled(good, runs)
                            self.assertEqual((self.held(), len(self.alarms) >= 1), ((new, ""), True))
                        else:
                            self.settled(new, (self.repo / FILE).read_text())
                            self.assertEqual(self.alarms, [])
                    if count < left:  # it went to its end
                        break
                self.assertGreater(left, 12)

    def test_a_start_after_a_cut_off_has_the_good_code(self):
        two = self.land("bad")
        with mock.patch.object(pr, "apply", side_effect=Cut), self.assertRaises(Cut):
            self.take()
        self.assertEqual(git(self.svc / "editor/good", "rev-parse", "HEAD"), two)
        (self.svc / "editor/good/container/emacs-next/neomoon-stray.el").write_text("(boom)")
        pr.first(self.svc, repo=self.repo)
        self.start()
        self.assertEqual(self.runs, "one")
        self.assertFalse((self.svc / "editor/good/container/emacs-next/neomoon-stray.el").exists())

    def test_two_dead_starts_go_back_one_commit_and_no_further(self):
        two = self.land("two")
        self.take()
        slot = self.svc / "claude-neomacs"
        for dead in (0, 1):
            (slot / "hung-count").write_text(f"{dead}\n")
            self.assertEqual(pr.first(self.svc, slot, self.repo), (0, ""))
            self.assertEqual(self.ref(), two)
        (slot / "hung-count").write_text("2\n")
        self.assertIn("never answered", pr.first(self.svc, slot, self.repo)[1])
        self.start()
        self.settled(self.one, "one")
        self.assertEqual((len(self.alarms), self.held()), (1, (two, "")))
        (slot / "hung-count").write_text("3\n")
        self.assertEqual(pr.first(self.svc, slot, self.repo), (0, ""))  # the code is not why
        self.take()
        self.settled(self.one, "one")
        three = self.land("three")
        self.take()
        self.settled(three, "three")

    def test_back_by_hand_holds_until_newer_editor_code(self):
        self.assertEqual(pr.back(self.svc, self.repo)[0], 1)  # there is none before the first
        self.land("two")
        self.take()
        self.assertEqual(pr.back(self.svc, self.repo)[0], 0)
        self.settled(self.one, "one")
        self.land("docs", "docs/x.md")
        self.assertIn("held", self.take()[1])
        self.settled(self.one, "one")
        three = self.land("three")
        self.take()
        self.settled(three, "three")
        self.assertEqual(self.alarms, [])

    def test_a_fresh_install_and_a_deleted_checkout(self):
        self.assertIn("first start", (self.svc / "editor/good.log").read_text())
        self.land("two")
        shutil.rmtree(self.svc / "editor/good")
        pr.first(self.svc, repo=self.repo)  # at the good commit, not at main
        self.settled(self.one, "one")

    def test_a_main_known_to_be_red_waits(self):
        two = self.land("two")
        cache = self.svc / "neomoon/merge-queue/baseline.cache"
        cache.parent.mkdir(parents=True)
        cache.write_text(json.dumps({"sha": two, "lines": ["a.sh: sh -n: bad"], "since": two}))
        self.assertIn("a.sh: sh -n: bad", self.take()[1])
        self.settled(self.one, "one")
        cache.write_text(json.dumps({"sha": two, "lines": [], "since": two}))
        self.take()
        self.settled(two, "two")

    def test_a_main_without_a_common_past_is_taken(self):
        git(self.repo, "checkout", "-q", "--orphan", "publish")
        sha = self.land("published")
        git(self.repo, "branch", "-f", "main", sha)
        self.take()
        self.settled(sha, "published")

    def test_an_editor_that_ends_before_the_load_did_not_take_it(self):
        self.land("two")
        self.enterContext(mock.patch.object(pr, "running", mock.Mock(side_effect=[pr.running(self.svc), [], []])))
        with mock.patch.object(self, "answers", True), mock.patch.object(pr, "put", side_effect=[None, None]):
            with mock.patch.object(pr, "rpc", lambda target, words: (words[0] == "good", "noserver")):
                self.assertEqual(self.take()[0], 1)
        self.assertEqual(self.ref(), self.one)
        self.assertEqual(self.take(), (0, "no editor with good code runs"))

    def test_an_editor_that_does_not_answer_is_left_alone(self):
        self.land("two")
        self.answers = False
        self.assertIn("no answer from stable", self.take()[1])
        self.assertEqual((self.checked, self.alarms), ([], []))
        self.answers = True
        self.settled(self.one, "one")

    def test_a_removed_file_is_said_once(self):
        self.land("x", "container/emacs-next/apps/neomoon-gone.el")
        self.take()
        git(self.repo, "rm", "-q", "container/emacs-next/apps/neomoon-gone.el")
        two = self.land("two")
        self.take()
        self.settled(two, "two")
        self.assertEqual(len(self.alarms), 1)
        self.assertIn("neomoon-gone.el", self.alarms[0])

    def test_nothing_in_the_folder_leads_git_or_a_write_elsewhere(self):
        other = self.tmp / "other"
        git(self.tmp, "init", "-q", str(other))
        (other / FILE).parent.mkdir(parents=True)
        (other / FILE).write_text("mine")
        git(other, "add", "-A")
        git(other, "commit", "-q", "-m", "mine")
        mine, was = git(other, "rev-parse", "HEAD"), (self.svc / "editor/good/.git").read_text()

        def untouched():
            self.take()
            self.assertEqual(((other / FILE).read_text(), git(other, "rev-parse", "HEAD")), ("mine", mine))
            self.assertEqual(git(other, "status", "--porcelain"), "")
            (self.svc / "editor/held").unlink(missing_ok=True)

        two = self.land("two")
        (self.svc / "editor/good/.git").write_text(f"gitdir: {other}/.git\n")
        untouched()
        (self.svc / "editor/good/.git").write_text(was)
        for name in ("loading", "held", "good.log"):
            (self.svc / "editor" / name).unlink(missing_ok=True)
            (self.svc / "editor" / name).symlink_to(other / FILE)
            with self.subTest(link=name), mock.patch.object(pr, "alarm", lambda said: True):
                try:
                    untouched()
                except OSError:
                    self.assertEqual((other / FILE).read_text(), "mine")
            (self.svc / "editor" / name).unlink(missing_ok=True)
        (self.svc / "editor/good").rename(self.tmp / "away")
        (self.svc / "editor/good").symlink_to(other)
        untouched()
        (self.svc / "editor/good").unlink()
        (self.tmp / "away").rename(self.svc / "editor/good")
        self.take()
        self.take()
        self.settled(two, "two")
        # a hook of the repository does not run
        hook = self.repo / ".git/hooks/post-checkout"
        hook.parent.mkdir(exist_ok=True)
        hook.write_text(f"#!/bin/sh\ntouch {self.tmp}/hooked\n")
        hook.chmod(0o755)
        self.land("three")
        self.take()
        self.assertFalse((self.tmp / "hooked").exists())


class CommandTests(Base):
    def test_it_waits_for_no_other_and_needs_a_neomacs(self):
        env = {**os.environ, "NEOMOON_SERVICES": str(self.svc)}
        env.pop("NEOMOON_SITE_LISP", None)

        def run(*words):
            p = subprocess.run(["python3", "-I", ROOT / "bin/neomoon-promote", *words], env=env, capture_output=True, text=True, timeout=60)
            return p.returncode, p.stdout, p.stderr

        self.assertEqual(run("--auto"), (0, "", ""))
        self.assertIn("no Neomacs here", run()[1])
        self.assertEqual(run("--soak", "0")[0], 2)
        with open(self.svc / "editor/good.lock") as lock:
            pr.fcntl.flock(lock, pr.fcntl.LOCK_EX)
            self.assertEqual(run("--auto"), (0, "", ""))
            self.assertEqual(run()[:2], (1, "another one is running\n"))


class CheckTests(Base):
    """The check itself, with the suite's Emacs in the place of the slot's Neomacs, on this tree."""

    def setUp(self):
        super().setUp()
        try:
            self.emacs = gate.suite_emacs(ROOT)
        except gate.NoEmacs as why:
            self.skipTest(str(why))
        shutil.copytree(ROOT / "container/emacs-next", self.repo / "container/emacs-next")
        shutil.copy(ROOT / "container/screen.json", self.repo / "container/screen.json")
        self.old = self.land("old", "container/x")

    def check(self, name, was, now):
        """What the check says when WAS is NOW in the file NAME of the tree, "" for its end."""
        file = self.repo / "container/emacs-next" / name
        text = file.read_text()
        self.assertTrue(was in text)
        sha = self.land(text.replace(was, now, 1) if was else text + now, f"container/emacs-next/{name}")
        said = pr.load_failure(self.emacs, self.old, sha, self.repo)
        self.land(text, f"container/emacs-next/{name}")
        return said

    def test_what_a_running_editor_or_a_start_cannot_take_is_refused(self):
        self.assertIsNone(self.check("apps/neomoon-board.el", "", "\n;; harmless\n"))
        slots = "name reads nodes draw keys args)"
        # a slot more, though nothing reads it yet
        self.assertIn("neomoon-view--def: its slots changed", self.check("neomoon-view.el", slots, slots[:-1] + " extra)"))
        self.assertIn("void: neomoon-nowhere", self.check("apps/neomoon-board.el", "", "\n(neomoon-nowhere)\n"))
        self.assertIn("neomoon-nowhere", self.check("apps/neomoon-board.el", "", "\n(defun neomoon-board-rows (&rest _) (neomoon-nowhere))\n"))
        said = self.check("apps/neomoon-board.el", "", "\n(unless neomoon--started (error \"only at a start\"))\n")
        self.assertRegex(said, "fresh start: .*only at a start")


if __name__ == "__main__":
    unittest.main()
