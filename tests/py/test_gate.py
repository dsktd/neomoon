"""bin/neom-gate: the Python tests it runs and the path check of container/emacs."""

import shutil
import subprocess
import sys
import tempfile

import tmpsafe  # noqa: F401, I001
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[2]
BIN = HERE / "bin/neom-gate"

def git(cwd, *a):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


class PyTestsGateTests(unittest.TestCase):
    """The gate runs the tree's tests/py/test_*.py, one process each, and names a failing file."""

    OK = "import unittest\nclass T(unittest.TestCase):\n    def test_a(self): pass\nunittest.main()\n"

    def setUp(self):
        self.repo = Path(tempfile.mkdtemp()) / "repo"
        (self.repo / "container").mkdir(parents=True)
        (self.repo / "tests/py").mkdir(parents=True)
        for f in ("entrypoint.sh", "start.sh"):
            (self.repo / "container" / f).write_text("#!/bin/sh\n")

    def put(self, name, body):
        (self.repo / "tests/py" / f"test_{name}.py").write_text(body)

    def gate(self):
        return subprocess.run([sys.executable, BIN, self.repo], capture_output=True, text=True)

    def test_a_failing_test_file_fails_the_gate(self):
        self.put("ok", self.OK)
        self.put("bad", "import unittest\nclass T(unittest.TestCase):\n    def test_b(self): self.fail('boom')\nunittest.main()\n")
        r = self.gate()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertRegex(r.stdout, r"(?m)^tests/py/test_bad\.py: failed")
        self.assertIn("boom", r.stdout)
        self.assertNotIn("test_ok", r.stdout)

    def test_passing_tests_pass_the_gate(self):
        self.put("ok", self.OK)
        r = self.gate()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_the_gate_and_land_tests_are_not_run(self):
        # test_gate runs the gate itself and test_land lands for a minute: running them here would recurse or crawl
        self.put("gate", "raise SystemExit(1)\n")
        self.put("land", "raise SystemExit(1)\n")
        r = self.gate()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class PathGateTests(unittest.TestCase):
    """The user-name and /home/ check of container/emacs, fed a bad file and a good one."""

    def tree(self, text):
        repo = Path(tempfile.mkdtemp()) / "repo"
        (repo / "container/emacs").mkdir(parents=True)
        for f in ("entrypoint.sh", "start.sh"):
            (repo / "container" / f).write_text("#!/bin/sh\n")
        (repo / "container/emacs/fonts.conf").write_text(text)
        return repo

    def gate(self, repo):
        return subprocess.run([sys.executable, BIN, repo], capture_output=True, text=True)

    def test_a_home_path_is_refused_with_its_place(self):
        r = self.gate(self.tree('ok\n(setq d "/home/someone/claude")\n'))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertRegex(r.stdout, r"(?m)^container/emacs/fonts\.conf:2: a user name or /home/ path")

    def test_a_user_name_is_refused(self):
        r = self.gate(self.tree("owner purplg\n"))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("container/emacs/fonts.conf:1:", r.stdout)

    def test_a_clean_file_passes(self):
        r = self.gate(self.tree('(setq d (neomoon-root-file "x"))\n'))
        self.assertEqual((r.returncode, r.stdout), (0, ""), r.stderr)


@unittest.skipUnless(shutil.which("nu"), "nu is not installed")
class ImporterGateTests(unittest.TestCase):
    def test_deleting_a_module_fails_its_untouched_importer(self):
        repo = Path(tempfile.mkdtemp()) / "repo"
        for d in ("container", "bin", "lib"):
            (repo / d).mkdir(parents=True)
        for f in ("entrypoint.sh", "start.sh"):
            (repo / "container" / f).write_text("#!/bin/sh\n")
        (repo / "lib/mod.nu").write_text("export def f [] { 1 }\n")
        (repo / "bin/tool").write_text("#!/usr/bin/env nu\nuse ../lib/mod.nu\nmod f\n")
        git(repo, "init", "-q", "-b", "main")
        git(repo, "add", ".")
        git(repo, "commit", "-qm", "base")
        git(repo, "checkout", "-qb", "work")
        git(repo, "rm", "-q", "lib/mod.nu")
        r = subprocess.run([sys.executable, BIN, repo, "fast"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("bin/tool: nu-check failed", r.stdout)


if __name__ == "__main__":
    unittest.main()
