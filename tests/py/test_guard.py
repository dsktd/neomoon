"""neomoon-guard (nix/guard.py): what it refuses, what it shows of a push, and that a yes pushes that and no more. In a
home of its own, to a bare repository there, with a made-up token. And what it writes down.
Needs bwrap and less: nix shell nixpkgs#bubblewrap nixpkgs#less nixpkgs#git -c python3 tests/py/test_guard.py"""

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
TOKEN = "made-up-token"
# in the target: writes down the arguments of every process that led to it
HOOK = f"""#!{sys.executable}
import json, os, pathlib
pid, seen = os.getpid(), []
while pid > 1:
    proc = pathlib.Path("/proc", str(pid))
    seen.append((proc / "cmdline").read_text().split("\\0")[:-1])
    pid = next(int(line.split()[1]) for line in (proc / "status").read_text().splitlines() if line.startswith("PPid:"))
pathlib.Path("seen.json").write_text(json.dumps(seen))
"""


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
        self.state = self.home / ".local/state/neomoon-guard"
        self.token = self.home / "token"
        self.token.write_text(TOKEN + "\n")
        self.token.chmod(0o600)
        self.list = self.home / "targets.json"
        self.targets()

    def targets(self, **more):
        entry = {
            "repo": "neomoon",
            "url": f"file://{self.target}",
            "branch": "main",
            "has": self.has,
            "token": str(self.token),
        }
        self.list.write_text(json.dumps({"origin": entry | more}))

    def refs(self):
        return git(self.target, "for-each-ref", "--format=%(refname) %(objectname)")

    def request(self, sha, **more):
        self.file.write_text(json.dumps({"kind": "push", "repo": "neomoon", "commit": sha, "to": "origin", **more}))

    def guard(self, *answers, early=b"", pushed=None):
        """What the program shows on a terminal where ANSWERS are typed, each at its question, and EARLY before it starts.
        The target then has PUSHED, or what it had."""
        after = f"refs/heads/main {pushed}" if pushed else self.refs()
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
        self.assertEqual(self.refs(), after)
        self.assertNotIn(TOKEN, shown.decode())
        return shown.decode()

    def audit(self):
        return [json.loads(line) for line in (self.state / "audit.jsonl").read_text().splitlines()]

    def refused(self, why, asked=False):
        shown = self.guard("push")
        self.assertIn(f"refused: {why}", shown)
        self.assertEqual(QUESTION.decode() in shown, asked)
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

    def test_the_list_is_the_hosts(self):
        self.list = self.home / "claude/targets.json"
        self.targets()
        self.request(commit(self.work, "c", "x\n"))
        self.assertIn("where containers can write", self.guard("push"))

    def test_a_target_that_would_leak_its_token_is_refused(self):
        self.request(commit(self.work, "c", "x\n"))
        inside = self.home / "claude/token"
        inside.write_text(TOKEN)
        inside.chmod(0o600)
        for more in (
            {"url": f"https://user:{TOKEN}@example.invalid/x"},
            {"url": "http://example.invalid/x"},
            {"url": "ext::sh"},
            {"branch": "main:other"},
            {"branch": "+main"},
            {"token": str(self.home / "none")},
            {"token": str(self.home)},
            {"token": str(inside)},
        ):
            with self.subTest(more):
                self.targets(**more)
                self.assertIn("is no list of targets", self.guard("push"))
        self.targets()
        self.token.chmod(0o640)
        self.assertIn("is no list of targets", self.guard("push"))

    def test_a_remote_that_moved_is_refused(self):
        self.request(commit(self.work, "c", "x\n"))
        # the one moves it on, the other to where a push would still be a fast-forward
        other = commit(self.home / "seed", "b", "2\n")
        git(self.home / "seed", "push", self.target, "main")
        self.refused(f"the target moved, its main is at {other}", asked=True)
        git(self.target, "update-ref", "refs/heads/main", self.has)
        self.has = commit(self.work, "d", "y\n")
        self.targets()
        self.request(commit(self.work, "e", "z\n"))
        self.refused("the target moved", asked=True)

    def test_no_branch_is_made(self):
        self.request(commit(self.work, "c", "x\n"))
        git(self.target, "update-ref", "refs/heads/x/refs/heads/main", self.has)
        git(self.target, "update-ref", "-d", "refs/heads/main")
        self.refused("the target has no branch main", asked=True)

    def test_a_yes_pushes_that_commit_and_shows_no_one_the_token(self):
        hook = self.target / "hooks/pre-receive"
        hook.parent.mkdir(exist_ok=True)
        hook.write_text(HOOK)
        hook.chmod(0o755)
        sha = commit(self.work, "c", "x\n")
        self.request(sha)
        commit(self.work, "later", "not asked for\n")
        self.assertIn("pushed", self.guard("push", pushed=sha))
        self.assertEqual(self.code, 0)
        seen = json.loads((self.target / "seen.json").read_text())
        self.assertNotIn(TOKEN, json.dumps(seen))
        push = next(args for args in seen if "push" in args)
        self.assertFalse([arg for arg in push if arg.startswith(("+", "--force", "-f"))])
        # a file:// target asks for no token, so ask git, set up as it was for the push, what it would send to another
        ask = [*push[: push.index("push")], "credential", "fill"]
        env = {"PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}
        want = "protocol=https\nhost=example.invalid\n\n"
        got = subprocess.run(ask, input=want, env=env, check=True, capture_output=True, text=True).stdout
        self.assertIn(f"password={TOKEN}\n", got)

    def test_nothing_is_pushed_that_cannot_be_recorded(self):
        self.request(commit(self.work, "c", "x\n"))
        other = self.home / "other"
        for name in ("audit.jsonl", "results", "results/x.json"):
            for there in (True, False):
                with self.subTest(name, there=there):
                    shutil.rmtree(self.state, ignore_errors=True)
                    (self.state / name).parent.mkdir(parents=True)
                    if there:
                        other.mkdir() if name == "results" else other.write_text("mine")
                    (self.state / name).symlink_to(other)
                    self.assertIn("cannot be recorded", self.guard("push"))
                    self.assertEqual(self.code, 1)
                    self.assertEqual(other.exists(), there)
                    if other.is_dir():
                        self.assertEqual(list(other.iterdir()), [])
                        other.rmdir()
                    elif there:
                        self.assertEqual(other.read_text(), "mine")
                        other.unlink()

    def test_records_what_became_of_each_request(self):
        sha = commit(self.work, "c", "x\n")
        self.request(sha, to="elsewhere")
        self.guard()
        self.request(sha)
        self.guard("no")
        hook = self.target / "hooks/pre-receive"
        hook.parent.mkdir(exist_ok=True)
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        self.assertIn("failed: git failed", self.guard("push"))
        hook.unlink()
        self.guard("push", pushed=sha)
        lines = self.audit()
        self.assertEqual(
            [line["outcome"] for line in lines], ["refused", "left", "pushing", "failed", "pushing", "pushed"]
        )
        self.assertIn("no such target", lines[0]["why"])
        last = lines[-1]
        want = {"request": "x.json", "commit": sha, "to": "origin", "url": f"file://{self.target}", "branch": "main"}
        self.assertEqual(last | want | {"over": self.has}, last)
        self.assertEqual(json.loads((self.state / "results/x.json").read_text()), last)
        for file in (self.state / "audit.jsonl", self.state / "results/x.json"):
            self.assertEqual(file.stat().st_mode & 0o777, 0o600)
            self.assertNotIn(TOKEN, file.read_text())

    def test_a_tag_is_no_commit(self):
        # its own words would go out unseen
        sha = commit(self.work, "c", "x\n")
        for of in (sha, self.has):
            with self.subTest(of):
                git(self.work, "tag", "-f", "-a", "-m", "hidden", "t", of)
                self.request(git(self.work, "rev-parse", "refs/tags/t"))
                self.refused("not a commit")

    def test_a_name_makes_no_line_of_its_own(self):
        forged = "\npush neomoon to forged"
        commit(self.work, f"gone{forged}", "x\n")
        git(self.work, "rm", "-r", ".")
        self.request(commit(self.work, f"there{forged}", "x\n"))
        self.file.rename(self.file.with_name(f"name{forged}.json"))
        shown = self.guard("no")
        self.assertIn("left as it is", shown)
        for name in ("gone", "there", "name"):
            self.assertIn(f"{name}<U+000A>push neomoon to forged", shown)
        self.assertNotIn(forged, shown)

    def test_shows_what_else_a_commit_holds(self):
        commit(self.work, "c", "x\n")
        head, words = git(self.work, "cat-file", "commit", "HEAD").split("\n\n", 1)
        made = self.home / "made"
        made.write_text(f"{head}\nextra smuggled\n\n{words}\n")
        self.request(git(self.work, "hash-object", "-t", "commit", "-w", made))
        self.assertIn("extra smuggled", self.guard("d", "no"))

    def test_shows_all_that_goes_out(self):
        commit(self.work, "secret", "hidden\n", "words \x1b[31m")
        git(self.work, "rm", "secret")
        git(self.work, "commit", "-m", "second")
        sha = commit(self.work, ".github/workflows/ci.yml", "on: push\n", "third")
        self.request(sha)
        shown = self.guard("d", "push", pushed=sha)
        for part in (
            f"push neomoon to origin: file://{self.target}, branch main",
            f"commit {sha}",
            f"over {self.has}",
            "words <U+001B>[31m",
            "third",
            "runs at GitHub as soon as it is pushed: .github/workflows/ci.yml",
            "in the commits, but not in the end result: secret",
            "+hidden",
            git(self.work, "log", "-1", "--format=author %an <%ae>"),
            f"pushed {sha} to origin",
        ):
            self.assertIn(part, shown)
        self.assertEqual(self.code, 0)


if __name__ == "__main__":
    unittest.main()
