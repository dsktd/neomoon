"""bin/neom-gate: the old name may not exist in the new Emacs tree or its tests (any case)."""

import isolate  # noqa: F401, I001
import subprocess
import tempfile
import unittest
from pathlib import Path

from loadbin import load

ROOT = Path(__file__).resolve().parents[2]
gate = load("neom_gate", ROOT / "bin/neom-gate")
OLD = "ho" + "mun"  # this file itself is outside the new tree, but keep the word out of greps anyway


def git(cwd, *a):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], cwd=cwd, check=True,
                          capture_output=True, text=True).stdout.strip()


class NoOldNameTests(unittest.TestCase):
    def setUp(self):
        self.repo = Path(tempfile.mkdtemp())
        git(self.repo, "init", "-q", "-b", "main")

    def add(self, rel, text):
        path = self.repo / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        git(self.repo, "add", rel)

    def test_a_clean_tree_passes(self):
        self.add("container/emacs-next/nm-a.el", "(defun nm-a ())\n")
        self.add("tests/el-next/nm-a-test.el", "(ert-deftest nm-a ())\n")
        self.assertEqual(gate.no_old_name(self.repo), [])

    def test_any_case_in_either_tree_fails(self):
        for rel, text in (("container/emacs-next/apps/nm-b.el", f";; {OLD}\n"),
                          ("tests/el-next/nm-c-test.el", f"(x \"{OLD.upper()}_KEY\")\n"),
                          ("container/emacs-next/nm-d.el", f"(y '{OLD.capitalize()}d)\n")):
            self.add(rel, text)
        bad = gate.no_old_name(self.repo)
        self.assertEqual(len(bad), 3)
        self.assertIn("nm-b.el:1", bad[0])
        self.assertIn("may not exist in the new tree", bad[0])

    def test_the_old_tree_and_other_files_are_not_judged(self):
        self.add("container/emacs/neomoon-old.el", f";; {OLD}\n")
        self.add("bin/tool", f"{OLD}\n")
        self.assertEqual(gate.no_old_name(self.repo), [])

    def test_the_real_new_tree_is_clean(self):
        self.assertEqual(gate.no_old_name(ROOT), [])


if __name__ == "__main__":
    unittest.main()
