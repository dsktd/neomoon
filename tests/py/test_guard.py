"""neomoon-guard (nix/guard.py): what it refuses, what it shows of a push, and that it pushes nothing. In a home of its
own. Needs bwrap and less: nix shell nixpkgs#bubblewrap nixpkgs#less -c python3 tests/py/test_guard.py"""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import pty
import shutil
import subprocess
import sys
import tempfile
import termios
import unittest
from pathlib import Path

GUARD = Path(__file__).resolve().parents[2] / "nix/guard.py"
QUESTION = b"leaves it: "


def git(cwd, *a):
    cmd = ["git", "-c", "user.name=t", "-c", "user.email=t@t", *map(str, a)]
    return subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


def commit(where, name, text, message="change"):
    (where / name).parent.mkdir(parents=True, exist_ok=True)
    (where / name).write_text(text)
    git(where, "add", name)
    git(where, "commit", "-m", message)
    return git(where, "rev-parse", "HEAD")


@unittest.skipUnless(shutil.which("bwrap"), "no bwrap")
class GuardTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.home, ignore_errors=True)
        seed = self.home / "seed"
        seed.mkdir()
        git(seed, "init", "-b", "main")
        self.has = commit(seed, "a", "1\n")
        self.target = self.home / "target.git"
        git(self.home, "clone", "--bare", seed, self.target)
        self.clone = self.home / "claude/operator/neomoon.git"
        git(self.home, "clone", "--bare", seed, self.clone)
        self.work = self.home / "claude/operator/item/neomoon"
        git(self.clone, "worktree", "add", self.work, "-b", "feature/item", "main")
        self.file = self.home / "claude/.services/guard/requests/x.json"
        self.file.parent.mkdir(parents=True)
        self.list = self.home / "targets.json"
        self.targets()

    def targets(self, **more):
        entry = {"repo": "neomoon", "url": f"file://{self.target}", "branch": "main", "has": self.has, **more}
        self.list.write_text(json.dumps({"origin": entry}))

    def request(self, sha, **more):
        self.file.write_text(json.dumps({"kind": "push", "repo": "neomoon", "commit": sha, "to": "origin", **more}))

    def guard(self, *answers, early=b""):
        """What the program shows on a terminal where ANSWERS are typed, each at its question, and EARLY before it starts."""
        pid, fd = pty.fork()
        if pid == 0:
            # high enough that less shows all and ends
            termios.tcsetwinsize(0, (300, 120))
            sys.stdin.readline() if early else None
            env = {**os.environ, "HOME": str(self.home), "TERM": "xterm"}
            os.execve(sys.executable, [sys.executable, "-I", str(GUARD), str(self.list)], env)
        if early:
            os.write(fd, b"start\n" + early)
        shown, asked = b"", 0
        while True:
            try:
                got = os.read(fd, 65536)
            except OSError:
                break
            if not got:
                break
            shown += got
            if asked < len(answers) and shown.count(QUESTION) > asked:
                os.write(fd, answers[asked].encode() + b"\n")
                asked += 1
        os.close(fd)
        self.code = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
        self.assertEqual(git(self.target, "rev-parse", "main"), self.has, "it pushes nothing")
        return shown.decode()

    def refused(self, why):
        shown = self.guard("push")
        self.assertIn(f"refused: {why}", shown)
        self.assertNotIn(QUESTION.decode(), shown)
        self.assertEqual(self.code, 1)

    def test_a_request_that_is_not_one_is_refused(self):
        sha = commit(self.work, "c", "x\n")
        for more, why in (
            ({"to": "elsewhere"}, "no such target"),
            ({"to": f"file://{self.target}"}, "no such target"),
            ({"to": ["origin"]}, "a request holds only text"),
            ({"repo": "dotfiles"}, "origin does not take dotfiles"),
            ({"repo": "../neomoon"}, "origin does not take"),
            ({"kind": "run"}, "no such kind"),
            ({"url": "file:///x"}, "a request has"),
            ({"commit": sha[:12]}, "commit is not"),
            ({"commit": "main"}, "commit is not"),
            ({"commit": sha + "\n"}, "commit is not"),
            ({"commit": "--all"}, "commit is not"),
        ):
            with self.subTest(more):
                self.request(sha, **more)
                self.refused(why)
        for body, why in (("[" * 4096, "not JSON"), ("{", "not JSON"), ("[]", "a request has")):
            with self.subTest(body[:3]):
                self.file.write_text(body)
                self.refused(why)
        self.request(sha)
        self.file.write_text(self.file.read_text().ljust(4097))
        self.refused("longer than")

    def test_only_a_regular_file_is_read(self):
        self.request(commit(self.work, "c", "x\n"))
        real = self.file.rename(self.home / "real.json")
        self.file.symlink_to(real)
        self.refused("cannot be read")
        self.file.unlink()
        os.mkfifo(self.file)
        self.refused("not a regular file")
        self.file.unlink()
        self.file.mkdir()
        self.refused("cannot be read")
        self.file.rmdir()
        folder = self.file.parent.rename(self.home / "requests")
        real.rename(folder / "x.json")
        self.file.parent.symlink_to(folder)
        self.assertIn("under a link", self.guard("push"))

    def test_the_commit_is_whole_and_on_top_of_the_target(self):
        self.request("0" * 40)
        self.refused("git failed")
        self.request(self.has)
        self.refused("origin is at that commit already")
        git(self.work, "checkout", "--orphan", "other")
        self.request(commit(self.work, "c", "x\n"))
        self.refused("it is not on top")
        git(self.work, "checkout", "feature/item")
        sha = commit(self.work, "c", "gone\n")
        blob = git(self.work, "rev-parse", "HEAD:c")
        (self.clone / "objects" / blob[:2] / blob[2:]).unlink()
        self.request(sha)
        self.refused("git failed")

    def test_only_in_a_terminal(self):
        self.request(commit(self.work, "c", "x\n"))
        env = {**os.environ, "HOME": str(self.home)}
        cmd = [sys.executable, "-I", GUARD, self.list]
        done = subprocess.run(cmd, env=env, input="push\n", capture_output=True, text=True)
        self.assertIn("only in a terminal", done.stderr)

    def test_what_was_typed_before_the_question_is_no_answer(self):
        self.request(commit(self.work, "c", "x\n"))
        shown = self.guard("no", early=b"push\n")
        self.assertIn("left as it is", shown)
        self.assertNotIn("not built", shown)

    def test_the_list_is_the_hosts(self):
        self.list = self.home / "claude/targets.json"
        self.targets()
        self.request(commit(self.work, "c", "x\n"))
        self.assertIn("where containers can write", self.guard("push"))

    def test_shows_all_that_goes_out_and_pushes_nothing(self):
        commit(self.work, "secret", "hidden\n", "words \x1b[31m")
        git(self.work, "rm", "secret")
        git(self.work, "commit", "-m", "second")
        sha = commit(self.work, ".github/workflows/ci.yml", "on: push\n", "third")
        self.request(sha)
        shown = self.guard("d", "push")
        for part in (
            f"push neomoon to origin: file://{self.target}, branch main",
            f"commit {sha}",
            f"over {self.has}",
            "words <U+001B>[31m",
            "third",
            "runs at GitHub as soon as it is pushed: .github/workflows/ci.yml",
            "in the commits, but not in the end result: secret",
            "+hidden",
            git(self.work, "log", "-1", "--format=Author: %an <%ae>"),
            "pushing is not built yet: nothing was pushed",
        ):
            self.assertIn(part, shown)
        self.assertEqual(self.code, 0)


if __name__ == "__main__":
    unittest.main()
