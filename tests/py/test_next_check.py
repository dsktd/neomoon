"""bin/neomoon-next-check static: the size caps, the timer, file-read, writer and app rules of the new tree."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "bin/neomoon-next-check"
CAPS = {"total": 100, "modules": {"nm-a.el": 10, "neomoon-core.el": 10, "neomoon-link.el": 10}}


def tree(files, caps=CAPS):
    tmp = tempfile.TemporaryDirectory()
    root = Path(tmp.name)
    (root / "tests").mkdir()
    (root / "container/emacs-next").mkdir(parents=True)
    (root / "container/emacs-next/caps.json").write_text(json.dumps(caps))
    for rel, text in files.items():
        path = root / "container/emacs-next" / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    return tmp, root


def check(files, caps=CAPS):
    tmp, root = tree(files, caps)
    with tmp:
        p = subprocess.run([sys.executable, SCRIPT, root, "static"], capture_output=True, text=True)
    return p.returncode, p.stdout


class NextCheck(unittest.TestCase):
    def test_clean_tree_passes(self):
        code, out = check({"nm-a.el": "(defun nm-a ())\n",
                           "neomoon-core.el": "(run-at-time 1 nil #'ignore)\n(insert-file-contents f)\n(neomoon-state-load k d)\n"})
        self.assertEqual((code, out.strip()), (0, ""))

    def test_the_relayed_documents_are_the_gateways(self):
        relay = 'docRe = regexp.MustCompile(`\\A(tasks|look|session/[a-z]{1,3})\\z`)\n'
        source = '(defconst neomoon-source-docs\n  \'(("tasks" :what "t" :relay t)\n    ("look" :what "l" :relay t)\n    ("usage" :what "u")))\n'
        for table, want in ((source, 0), (source.replace('("look" :what "l" :relay t)', ""), 1)):
            tmp, root = tree({"neomoon-core.el": table, "nm-a.el": "(defun nm-a ())\n"}, CAPS)
            with tmp:
                (root / "container/neomoon-gateway").mkdir(parents=True)
                (root / "container/neomoon-gateway/relay.go").write_text(relay)
                p = subprocess.run([sys.executable, SCRIPT, root, "static"], capture_output=True, text=True)
            self.assertEqual(p.returncode, want, p.stdout)
            if want:
                self.assertIn("differ from docRe", p.stdout)

    def test_a_module_over_its_cap_fails(self):
        code, out = check({"nm-a.el": "x\n" * 11})
        self.assertEqual(code, 1)
        self.assertIn("nm-a.el: 11 lines, over its cap 10", out)

    def test_a_module_without_a_cap_fails(self):
        code, out = check({"nm-new.el": "x\n"})
        self.assertEqual(code, 1)
        self.assertIn("no cap", out)

    def test_the_total_is_gated(self):
        code, out = check({"nm-a.el": "x\n" * 5, "neomoon-core.el": "x\n" * 5}, dict(CAPS, total=8))
        self.assertEqual(code, 1)
        self.assertIn("over the core gate 8", out)

    def test_apps_do_not_count_in_the_total(self):
        code, _ = check({"nm-a.el": "x\n" * 5, "apps/nm-big.el": "x\n" * 500}, dict(CAPS, total=8))
        self.assertEqual(code, 0)

    def test_timers_only_in_the_core(self):
        for call in ("run-with-timer 1 nil f", "run-at-time 0 nil f", "run-with-idle-timer 1 nil f"):
            code, out = check({"nm-a.el": f"(defun f () ({call}))\n"})
            self.assertEqual(code, 1, call)
            self.assertIn("nm-a.el:1: a timer outside neomoon-core.el", out)
        code, _ = check({"nm-a.el": ";; (run-with-timer 1 nil f) is not allowed\n"})
        self.assertEqual(code, 0)

    def test_an_app_may_not_make_a_timer_either(self):
        code, out = check({"apps/nm-x.el": "(run-with-timer 1 nil f)\n"})
        self.assertEqual(code, 1)
        self.assertIn("apps/nm-x.el:1: a timer", out)

    def test_no_file_reads_outside_the_reader_modules(self):
        code, out = check({"nm-a.el": "(with-temp-buffer (insert-file-contents f))\n"})
        self.assertEqual(code, 1)
        self.assertIn("insert-file-contents outside neomoon-core.el", out)
        code, _ = check({"neomoon-core.el": "(insert-file-contents f)\n"})
        self.assertEqual(code, 0)

    def test_the_boot_reads_its_own_files_and_no_other_device_file_does(self):
        code, _ = check({"remote/nm-boot.el": "(insert-file-contents-literally f)\n"})
        self.assertEqual(code, 0)
        code, out = check({"remote/neomoon-remote.el": "(insert-file-contents f)\n"})
        self.assertEqual(code, 1)
        self.assertIn("remote/neomoon-remote.el:1: insert-file-contents outside", out)

    def test_files_are_written_only_by_the_core_writer(self):
        for call in ("(write-region a nil f)", "(with-temp-file f (insert a))"):
            code, out = check({"apps/nm-x.el": f"(defun g () {call})\n"})
            self.assertEqual(code, 1, call)
            self.assertIn("apps/nm-x.el:1: write-region or with-temp-file outside neomoon-core.el", out)
        for files in ({"neomoon-core.el": "(write-region a nil f)\n"},
                      {"remote/nm-boot.el": "(write-region a nil f)\n"},
                      {"nm-a.el": "(write-region a nil f t) ; writes: append (a log)\n"}):
            self.assertEqual(check(files)[0], 0, files)

    def test_only_the_feeders_write_the_replica(self):
        code, out = check({"nm-a.el": "(neomoon-state-apply k 'set p v)\n"})
        self.assertEqual(code, 1)
        self.assertIn("only neomoon-core and neomoon-link write the replica", out)
        code, _ = check({"neomoon-link.el": "(neomoon-state-apply k 'set p v)\n"})
        self.assertEqual(code, 0)

    def test_core_never_requires_an_app(self):
        code, out = check({"nm-a.el": "(require 'nm-wisp)\n", "apps/nm-wisp.el": "(provide 'nm-wisp)\n"})
        self.assertEqual(code, 1)
        self.assertIn("core requires the app nm-wisp", out)
        code, _ = check({"apps/nm-wisp.el": "(require 'nm-a)\n", "nm-a.el": "(provide 'nm-a)\n"})
        self.assertEqual(code, 0)

    def test_the_renamed_files_keep_the_nm_files_rights(self):
        caps = dict(CAPS, modules={**CAPS["modules"], "neomoon-core.el": 10, "neomoon-link.el": 10})
        code, out = check({"neomoon-core.el": "(run-at-time 1 nil f)\n(insert-file-contents f)\n(neomoon-state-apply k)\n"}, caps)
        self.assertEqual((code, out.strip()), (0, ""))
        code, out = check({"neomoon-link.el": "(neomoon-state-drop k)\n"}, caps)
        self.assertEqual((code, out.strip()), (0, ""))
        code, out = check({"nm-a.el": "(neomoon-state-load k d)\n"}, caps)
        self.assertEqual(code, 1)
        self.assertIn("only neomoon-core and neomoon-link write the replica", out)
        code, _ = check({"remote/neomoon-remote-boot.el": "(insert-file-contents-literally f)\n"})
        self.assertEqual(code, 0)

    def test_the_relayed_documents_are_read_from_the_renamed_core_too(self):
        relay = 'docRe = regexp.MustCompile(`\\A(tasks|session/[a-z]{1,3})\\z`)\n'
        table = '(defconst neomoon-source-docs\n  \'(("look" :what "l" :relay t)))\n'
        tmp, root = tree({"neomoon-core.el": table}, dict(CAPS, modules={"neomoon-core.el": 10}))
        with tmp:
            (root / "container/neomoon-gateway").mkdir(parents=True)
            (root / "container/neomoon-gateway/relay.go").write_text(relay)
            p = subprocess.run([sys.executable, SCRIPT, root, "static"], capture_output=True, text=True)
        self.assertEqual(p.returncode, 1, p.stdout)
        self.assertIn("neomoon-core.el: the relayed documents", p.stdout)

    def test_the_apps_have_no_cap(self):
        code, _ = check({"apps/nm-x.el": "x\n" * 500, "remote/nm-r.el": "x\n" * 50}, dict(CAPS, apps=10))
        self.assertEqual(code, 0)
    def test_the_count_of_nm_names_only_falls(self):
        def run(count, files, tests):
            tmp, root = tree(files)
            with tmp:
                (root / "container/emacs-next/nm-names.json").write_text(json.dumps({"count": count}))
                (root / "tests/el-next").mkdir(parents=True)
                for rel, text in tests.items():
                    (root / "tests/el-next" / rel).write_text(text)
                p = subprocess.run([sys.executable, SCRIPT, root, "static"], capture_output=True, text=True)
            return p.returncode, p.stdout
        files = {"nm-a.el": "(defun nm-a () (nm-b))\n(defun neomoon-c ())\n"}
        tests = {"nm-a-test.el": "(nm-a)\n(nm-a)\n(nm-t)\n"}  # a name used twice is one name
        self.assertEqual(run(3, files, tests)[0], 0)
        self.assertEqual(run(4, files, tests)[0], 0)
        code, out = run(2, files, tests)
        self.assertEqual(code, 1)
        self.assertIn("3 distinct nm- names", out)
        self.assertIn("over the 2", out)

    def test_home_paths_fail(self):
        code, out = check({"nm-a.el": '(defvar d "/home/x/y")\n'})
        self.assertEqual(code, 1)
        self.assertIn("/home/ path", out)


if __name__ == "__main__":
    unittest.main()
