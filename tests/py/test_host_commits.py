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
        self.dotfiles = self.top / "dotfiles"  # none until a test makes one
        (self.top / "remote-run").mkdir()
        self.unit = Unit(self.top / "remote-run/sock")
        self.addCleanup(self.unit.server.close)
        for p in (mock.patch.object(link, "REPO", self.repo), mock.patch.object(link, "SERVICES", self.top),
                  mock.patch.object(link, "DOTFILES", self.dotfiles),
                  mock.patch.object(link, "SOCKET", self.top / "remote-run/sock"),
                  mock.patch.dict(os.environ, CLAUDE_SERVICES_DIR=str(self.top))):
            p.start()
            self.addCleanup(p.stop)

    def serve(self, there=link):
        self.unit.came.clear()
        threading.Thread(target=there.serve_one, daemon=True).start()
        self.assertTrue(self.unit.came.wait(10))

    def offering(self):
        """Make dotfiles on a branch of their own; its commit."""
        git(self.top, "init", "-q", "-b", "mine", str(self.dotfiles))
        git(self.dotfiles, "commit", "-q", "--allow-empty", "-m", "dots")
        git(self.dotfiles, "branch", "private")
        git(self.dotfiles, "pack-refs", "--all")
        return git(self.dotfiles, "rev-parse", "mine")

    def test_a_host_is_shown_main_and_the_dotfiles_and_nothing_else(self):
        self.offering()
        self.serve()
        out = subprocess.run(["git", "-c", "protocol.ext.allow=always", "ls-remote", f"ext::{sys.executable} -I {LINK} pipe desktop"],
                             capture_output=True, text=True, timeout=30)
        self.assertEqual(sorted(line.split()[1] for line in out.stdout.splitlines()),
                         ["HEAD", "refs/dotfiles/head", "refs/heads/main"], out.stderr)

    def test_the_dotfiles_arrive_and_an_older_one_offers_main_alone(self):
        offered = self.offering()
        there = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(there)
        there.REPO, there.SOCKET, there.DOTFILES = self.repo, link.SOCKET, self.dotfiles
        self.serve(there)
        self.assertNotIn("fetch", link.fetch("desktop", {}))
        # the host's user reads the dotfiles' commits from there
        self.assertEqual(git(self.dotfiles, "ls-remote", str(link.fetched()), "refs/dotfiles/*").split(), [offered, "refs/dotfiles/desktop"])

        there.SHOWN = ["-c", "transfer.hideRefs=refs/", "-c", "transfer.hideRefs=!refs/heads/main"]
        self.serve(there)
        self.assertEqual(link.fetch("desktop", {})["theirs"], git(self.repo, "rev-parse", "main"))
        self.assertFalse((link.fetched() / "refs/dotfiles/desktop").exists())

    def test_a_fetch_goes_into_the_links_own_repository_and_the_clone_stays_as_it_was(self):
        before = sorted(str(p) for p in self.repo.rglob("*"))
        self.serve()
        got = link.fetch("desktop", {})
        theirs = git(self.repo, "rev-parse", "main")
        self.assertEqual((got["theirs"], git(link.fetched(), "rev-parse", "refs/heads/desktop")), (theirs, theirs))
        off = link.fetch("desktop", got)
        self.assertEqual(off["theirs"], theirs)
        self.assertIn("no container serves", off["fetch"])
        self.assertEqual(sorted(str(p) for p in self.repo.rglob("*")), before)

    def test_new_commits_are_kept_there_until_someone_takes_them(self):
        other = self.top / "other"
        git(self.top, "clone", "-q", str(self.repo), str(other))
        git(other, "commit", "-q", "--allow-empty", "-m", "two")
        there = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(there)
        there.REPO, there.SOCKET = other, link.SOCKET
        self.serve(there)
        self.assertEqual(link.fetch("desktop", {})["theirs"], git(other, "rev-parse", "main"))
        self.assertEqual(git(link.fetched(), "log", "--format=%s", "desktop"), "two\none")
        git(self.repo, "fetch", "-q", str(link.fetched()), "desktop")  # as take-in does
        self.assertEqual(git(self.repo, "log", "--format=%s", "FETCH_HEAD"), "two\none")

    def test_a_round_begins_with_an_empty_repository_and_says_what_it_fetched(self):
        there = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(there)
        there.REPO, there.SOCKET = self.repo, link.SOCKET
        self.serve(there)
        old = link.fetched() / "refs/heads/retired"
        old.write_text("x")
        with mock.patch.object(link, "threading"), mock.patch.object(link.time, "sleep", side_effect=SystemExit), self.assertRaises(SystemExit):
            link.loop()
        state = json.loads((self.top / "host-commits/state.json").read_text())
        self.assertEqual((list(state), state["desktop"]["theirs"]), (["desktop"], git(self.repo, "rev-parse", "main")))
        self.assertTrue((link.fetched() / "refs/heads/desktop").exists())
        self.assertFalse(old.exists())

    def test_nothing_that_the_clone_names_is_run(self):
        ran = self.top / "ran"
        for key in ("core.fsmonitor", "core.alternateRefsCommand", "uploadpack.packObjectsHook", "core.sshCommand", "gc.recentObjectsHook"):
            git(self.repo, "config", key, f"touch {ran}")
        git(self.repo, "config", "core.hooksPath", str(self.top / "hooks"))
        (self.top / "hooks").mkdir()
        for name in ("reference-transaction", "pre-auto-gc", "post-checkout"):
            (self.top / "hooks" / name).write_text(f"#!/bin/sh\ntouch {ran}\n")
            (self.top / "hooks" / name).chmod(0o755)
        self.serve()
        self.assertNotIn("fetch", link.fetch("desktop", {}))
        self.assertFalse(ran.exists())

    def test_main_is_found_in_a_worktree_of_a_bare_clone_and_when_it_is_packed(self):
        main = git(self.repo, "rev-parse", "main")
        git(self.top, "clone", "-q", "--bare", str(self.repo), str(self.top / "bare"))
        git(self.top / "bare", "worktree", "add", "-q", str(self.top / "tree"), "secret")
        git(self.top / "bare", "pack-refs", "--all")
        with mock.patch.object(link, "REPO", self.top / "tree"):
            self.assertEqual((link.clone(), link.main()), ((self.top / "bare").resolve(), main))

    def test_no_unit_no_hosts(self):
        with mock.patch.object(link, "SOCKET", self.top / "none"):
            self.assertEqual(link.hosts(), [])
        self.assertEqual(link.hosts(), ["desktop"])


if __name__ == "__main__":
    unittest.main()
