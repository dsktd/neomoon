"""container/services/take-in/take.py: what the link fetched into its own repository comes into main. `neom-land` is a
stand-in (its own tests: test_land_take.py)."""

import isolate  # noqa: F401, I001
import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

TAKE = Path(__file__).resolve().parents[2] / "container/services/take-in/take.py"
spec = importlib.util.spec_from_file_location("take", TAKE)
take = importlib.util.module_from_spec(spec)
spec.loader.exec_module(take)


def git(cwd, *a):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


class TakeIn(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.top = Path(tmp.name)
        self.repo, self.link = self.top / "repo", self.top / "host-commits"
        self.repo.mkdir()
        self.link.mkdir()
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "commit", "-q", "--allow-empty", "-m", "one")
        for name, value in {"REPO": self.repo, "LINK": self.link}.items():
            p = mock.patch.object(take, name, value)
            p.start()
            self.addCleanup(p.stop)

    def fetched(self, changes):
        """The link has fetched one commit to CHANGES from the host desktop."""
        git(self.top, "clone", "-q", "--bare", str(self.repo), str(self.link / "hosts.git"))
        work = self.top / "work"
        git(self.top, "clone", "-q", str(self.repo), str(work))
        (work / changes).parent.mkdir(parents=True)
        (work / changes).write_text("two")
        git(work, "add", changes)
        git(work, "commit", "-q", "-m", "two")
        git(work, "push", "-q", str(self.link / "hosts.git"), "main:refs/heads/desktop")
        (self.link / "state.json").write_text(json.dumps({"desktop": {"fetched": 1}, "asleep": {"fetch": "off"}, "../x": {}}))
        return git(work, "rev-parse", "main")

    def land(self, code, out="", err="", changes="container/emacs-next/a.el", heard=True):
        """Two rounds with a neom-land that ends so; the state after each, what it told, and how often it was run."""
        theirs = self.fetched(changes)
        real, told, ran = subprocess.run, [], []

        def run(cmd, **kw):
            if "take" in cmd:
                ran.append(cmd[2:4])
                return subprocess.CompletedProcess(cmd, code, out, err)
            return real(cmd, **kw)

        with mock.patch.object(take.subprocess, "run", run), mock.patch.object(take, "tell", lambda msg: told.append(msg) or heard):
            first = take.pass_over({})
            second = take.pass_over(first)
        self.assertEqual(list(first), ["desktop"])  # the one that is there
        self.assertEqual(git(self.repo, "rev-parse", "refs/remotes/hosts/desktop"), theirs)
        self.assertEqual(ran[0], ["take", "desktop"])
        return first["desktop"], second["desktop"], told, len(ran)

    def test_editor_commits_that_came_in_are_named(self):
        _, _, told, _ = self.land(0, out="took in 1 commit(s) from desktop\n")
        self.assertEqual(told[0], "join: took in 1 commit(s) from desktop, editor code: two")

    def test_other_commits_wake_nobody(self):
        first, _, told, _ = self.land(0, out="took in 1 commit(s) from desktop\n", changes="core/a.rs")
        self.assertEqual((first["state"], told), ("joined", []))

    def test_a_conflict_is_told_once_and_not_tried_again(self):
        first, second, told, ran = self.land(1, err="neom-land: conflict: conflict in x\nresolve it in y\n")
        self.assertEqual(told, ["join: conflict with desktop: conflict in x\nresolve it in y"])
        self.assertEqual((first["state"], second["state"], ran), ("conflict", "conflict", 1))
        self.assertEqual(second["told"], second["theirs"])

    def test_a_conflict_that_nobody_heard_of_is_not_noted_as_told(self):
        _, second, _, _ = self.land(1, err="neom-land: conflict: conflict in x\n", heard=False)
        self.assertNotIn("told", second)

    def test_a_conflict_of_the_other_host_is_not_told(self):
        first, _, told, _ = self.land(3, err="neom-land: theirs: conflict in x\n")
        self.assertEqual((first["state"], told), ("theirs", []))

    def test_without_the_links_repository_there_is_nothing_to_do(self):
        self.assertEqual(take.pass_over({"desktop": {"state": "same"}}), {"desktop": {"state": "same"}})

    def test_a_long_join_is_told_cut(self):
        door = self.top / "neomoond"
        door.write_text(f'#!/bin/sh\nprintf "%s\\n" "$3" "$4" "$5" >{self.top}/sent\n')
        door.chmod(0o755)
        with mock.patch.object(take, "BIN", TAKE.parents[3] / "bin"), mock.patch.dict(os.environ, NEOMOOND=str(door)):
            take.tell("join: took in 1:\n" + "x" * 900)
        to, alarm, msg = (self.top / "sent").read_text().splitlines()
        self.assertEqual((to, alarm, len(msg)), ("mechanic", "repair", 480))


if __name__ == "__main__":
    unittest.main()
