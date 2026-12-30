"""container/services/host-commits/link.py: git between two repositories through a stand-in for the host's unit."""

import isolate  # noqa: F401, I001
import importlib.util
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

LINK = Path(__file__).resolve().parents[2] / "container/services/host-commits/link.py"
spec = importlib.util.spec_from_file_location("link", LINK)
link = importlib.util.module_from_spec(spec)
spec.loader.exec_module(link)


def git(cwd, *a):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


def copy(a, b):
    while data := a.recv(65536):
        b.sendall(data)
    b.shutdown(socket.SHUT_WR)


class Unit:
    """The unit of one host whose only other host is itself: it joins who fetches to who serves."""

    def __init__(self, path):
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(str(path))
        self.server.listen()
        self.waiting, self.came = [], threading.Event()
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        while True:
            try:
                c, _ = self.server.accept()
            except OSError:
                return
            request = link.answer(c)
            if request.get("serve"):
                self.waiting.append(c)
                self.came.set()
            elif "host" not in request:
                c.sendall(b'{"out": "desktop\\n"}\n{"exit": 0}\n')
                c.close()
            elif not self.waiting:
                c.sendall(b'{"refused": "no container serves its commits now"}\n')
                c.close()
            else:
                other = self.waiting.pop()
                other.sendall(b'{"from": "laptop"}\n')
                c.sendall(b'{"ok": true}\n')
                for pair in ((c, other), (other, c)):
                    threading.Thread(target=copy, args=pair, daemon=True).start()


class LinkTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.top = Path(tmp.name)
        self.repo = self.top / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "commit", "-q", "--allow-empty", "-m", "one")
        git(self.repo, "branch", "secret")
        (self.top / "remote-run").mkdir()
        self.unit = Unit(self.top / "remote-run/sock")
        self.addCleanup(self.unit.server.close)
        for p in (mock.patch.object(link, "REPO", self.repo), mock.patch.object(link, "SOCKET", self.top / "remote-run/sock"),
                  mock.patch.dict(os.environ, CLAUDE_SERVICES_DIR=str(self.top))):
            p.start()
            self.addCleanup(p.stop)

    def serve(self):
        self.unit.came.clear()
        threading.Thread(target=link.serve_one, daemon=True).start()
        self.assertTrue(self.unit.came.wait(10))

    def test_a_fetch_gets_main_and_sees_no_other_branch(self):
        self.serve()
        out = subprocess.run(["git", "-c", "protocol.ext.allow=always", "ls-remote", f"ext::{sys.executable} -I {LINK} pipe desktop", "refs/heads/*"],
                             capture_output=True, text=True, timeout=30)
        self.assertEqual([line.split()[1] for line in out.stdout.splitlines()], ["refs/heads/main"], out.stderr)

    def test_what_is_the_same_is_left_alone_and_a_host_that_is_off_is_no_news(self):
        self.serve()
        with mock.patch.object(link, "tell") as tell:
            got = link.take("desktop", {})
            self.assertEqual((got["state"], got["theirs"]), ("same", git(self.repo, "rev-parse", "main")))
            off = link.take("desktop", got)
            self.assertEqual(off["state"], "same")
            self.assertIn("no container serves", off["fetch"])
        tell.assert_not_called()

    def land(self, code, out="", err="", changes="container/emacs-next/a.el"):
        """link.take with a neom-land that ends so, and theirs one commit to CHANGES ahead of main; what it tells."""
        path = self.repo / changes
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("two")
        git(self.repo, "add", changes)
        git(self.repo, "commit", "-q", "-m", "two")
        theirs = git(self.repo, "rev-parse", "main")
        git(self.repo, "update-ref", "refs/remotes/hosts/desktop", theirs)
        git(self.repo, "reset", "-q", "--hard", "HEAD~1")
        real = subprocess.run

        def run(cmd, **kw):
            if "fetch" in cmd:
                return subprocess.CompletedProcess(cmd, 0, "", "")
            if "take" in cmd:
                return subprocess.CompletedProcess(cmd, code, out, err)
            return real(cmd, **kw)

        told = []
        with mock.patch.object(link.subprocess, "run", run), mock.patch.object(link, "tell", told.append):
            first = link.take("desktop", {})
            return first, link.take("desktop", first), told

    def test_editor_commits_that_came_in_are_named(self):
        _, _, told = self.land(0, out="took in 1 commit(s) from desktop\n")
        self.assertEqual(told[0], "join: took in 1 commit(s) from desktop, editor code: two")

    def test_other_commits_wake_nobody(self):
        first, _, told = self.land(0, out="took in 1 commit(s) from desktop\n", changes="core/a.rs")
        self.assertEqual((first["state"], told), ("joined", []))

    def test_a_conflict_is_told_once_and_not_tried_again(self):
        first, second, told = self.land(1, err="neom-land: conflict: conflict in x\nresolve it in y\n")
        self.assertEqual(told, ["join: conflict with desktop: conflict in x\nresolve it in y"])
        self.assertEqual((first["state"], second["state"]), ("conflict", "conflict"))

    def test_a_conflict_of_the_other_host_is_not_told(self):
        first, _, told = self.land(3, err="neom-land: theirs: conflict in x\n")
        self.assertEqual((first["state"], told), ("theirs", []))

    def test_no_unit_no_hosts(self):
        with mock.patch.object(link, "SOCKET", self.top / "none"):
            self.assertEqual(link.hosts(), [])
        self.assertEqual(link.hosts(), ["desktop"])

    def test_a_request_line_is_what_the_mechanics_watch_takes(self):
        with mock.patch.object(link, "REPO", LINK.parents[3]), mock.patch.dict(os.environ, MECHANIC_DIR=str(self.top / "mechanic")):
            link.tell("join: took in 1:\n" + "x" * 900)
        row = json.loads((self.top / "mechanic/requests").read_text())
        self.assertEqual((row["alarm"], len(row["msg"])), ("repair", 480))


if __name__ == "__main__":
    unittest.main()
