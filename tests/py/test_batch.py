# First: the bus and HOME go to temp dirs (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# The check of a commit: fails where the file `bad` is, once where `flaky` is, and says that the disk is full where
# `full` is. While `hold` is there, another merge comes in.
CHECK = """#!/bin/sh
echo "$1 $2" >>"$T/ran"
if [ -e "$T/hold" ]; then rm "$T/hold"; echo x >"$REPO/late"; git -C "$REPO" add late; git -C "$REPO" commit -qm late; git -C "$REPO" commit -qm "plugin 0.0.9" --allow-empty; fi
git -C "$REPO" cat-file -e "$2:full" 2>/dev/null && { echo "error: No space left on device"; exit 1; }
git -C "$REPO" cat-file -e "$2:bad" 2>/dev/null && { echo "> Could not resolve host"; exit 1; }
git -C "$REPO" cat-file -e "$2:flaky" 2>/dev/null && [ ! -e "$T/flaked" ] && { touch "$T/flaked"; exit 1; }
exit 0
"""


class BatchTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.repo = self.tmp / "repo"
        self.repo.mkdir()
        (self.tmp / "check").write_text(CHECK)
        (self.tmp / "sent").write_text("")
        (self.tmp / "neomoond").write_text('#!/bin/sh\necho "$@" >>"$T/sent"\n')
        (self.tmp / "backlog").write_text('#!/bin/sh\ncase $2 in *-*) id=$2 ;; *) id=TASK-$2 ;; esac\necho "# $id - Title of $2"\necho "Assignee: @manager"\n')
        for name in ("check", "neomoond", "backlog"):
            (self.tmp / name).chmod(0o755)
        self.env = {**os.environ, "T": str(self.tmp), "REPO": str(self.repo), "PATH": f"{self.tmp}:{os.environ['PATH']}",
                    "NEOMOOND": str(self.tmp / "neomoond"), "NEOMOON_BATCH_CHECK": str(self.tmp / "check"),
                    "NEOMOON_MERGE_QUEUE": str(self.tmp / "mq"), "NEOMOON_METRICS_DB": str(self.tmp / "metrics.sqlite"),
                    **{f"GIT_{r}_{k}": "t@t" for r in ("AUTHOR", "COMMITTER") for k in ("NAME", "EMAIL")}}  # fmt: skip
        self.env.pop("BACKLOG_CWD", None)
        self.git("init", "-qb", "main")
        self.merge("start")
        self.batch("test")

    def git(self, *a):
        return subprocess.run(["git", "-C", self.repo, *a], env=self.env, check=True, capture_output=True, text=True).stdout.strip()

    def merge(self, name, body=""):
        (self.repo / name).write_text(name)
        self.git("add", name)
        self.git("commit", "-qm", name, "-m", body)
        self.git("commit", "-qm", "plugin 0.0.1", "--allow-empty")

    def batch(self, *a):
        p = subprocess.run([ROOT / "dev/batch", *a], env=self.env, capture_output=True, text=True); sys.stderr.write(p.stderr); return p.stdout

    def sent(self):
        return (self.tmp / "sent").read_text().splitlines()

    def passed(self):
        return self.git("rev-parse", "tested")

    def test_pass_moves_the_ref_and_takes_what_came_in_meanwhile(self):
        self.merge("a", "Task: 5, WOW-9")
        (self.tmp / "hold").touch()
        self.batch("test")
        self.assertEqual(self.passed(), self.git("rev-parse", "main"))
        self.assertEqual(self.git("log", "-1", "--format=%s", "tested^"), "late")
        self.assertEqual(self.batch("changes", "main~5", "main"), "Title of 5\nTitle of WOW-9\n1 other commit\n")

    def test_the_merge_that_broke_it_is_named_and_its_owner_told_once(self):
        before = self.passed()
        self.merge("a")
        self.merge("bad", "Task: 5")
        self.merge("c")
        self.batch("test")
        self.merge("d")
        self.batch("test")
        self.assertEqual(self.passed(), before)
        self.assertEqual(len(self.sent()), 1, self.sent())
        self.assertIn("send manager batch the merge 'bad'", self.sent()[0])
        self.assertRegex(self.batch("status"), r"4 waiting.*home broken by 'bad'")

    def test_flaky_passes(self):
        self.merge("flaky")
        self.batch("test")
        self.assertEqual(self.passed(), self.git("rev-parse", "main"))
        self.assertEqual(self.sent(), [])

    def test_could_not_test_moves_nothing_and_blames_nobody(self):
        before = self.passed()
        self.merge("full")
        self.batch("test")
        self.assertEqual((self.passed(), self.sent()), (before, []))
        self.assertIn("could not test: home: No space left", self.batch("status"))


if __name__ == "__main__":
    unittest.main()
