"""bin/claude-disk-hygiene against a temp ~/claude: only orphaned and idle build dirs go."""

import isolate  # noqa: F401, I001
import contextlib
import fcntl
import io
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from loadbin import load

BIN = Path(__file__).resolve().parents[2] / "bin/claude-disk-hygiene"

class CargoBuildDirs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / ".services/mechanic").mkdir(parents=True)
        (self.root / "live/repo").mkdir(parents=True)

    def bdir(self, name, src_ws, age_hours):
        d = self.root / ".build/cargo" / name[:2] / name[2:]
        (d / "debug/deps").mkdir(parents=True)
        (d / "debug/.cargo-lock").write_text("")
        (d / "debug/deps/blob").write_text("x" * 100)
        if src_ws:
            (d / "debug/deps/crate-1.d").write_text(
                f"{d}/debug/deps/crate-1: {self.root}/{src_ws}/repo/src/lib.rs\n"
            )
        t = time.time() - age_hours * 3600
        for p in [d, *d.rglob("*")]:
            os.utime(p, (t, t))
        return d

    def run_clean(self, *args, root=None):
        env = {**os.environ, "CLAUDE_DIR": str(root or self.root)}
        return subprocess.run(
            [str(BIN), "clean", *args], env=env, capture_output=True, text=True, check=True
        ).stdout

    def test_orphan_and_idle_pruned_live_recent_kept(self):
        orphan = self.bdir("aa11111111111111", "gone", 3)
        idle = self.bdir("bb22222222222222", "live", 100)
        live = self.bdir("cc33333333333333", "live", 3)
        fresh = self.bdir("dd44444444444444", "gone", 0.1)
        runs = self.root / ".services/host/clean.jsonl"
        runs.parent.mkdir()
        runs.write_text('{"ts": 1}\n' * 500)
        out = self.run_clean("--apply")
        self.assertIn(f"removed {orphan} ", out)
        lines = runs.read_text().splitlines()
        self.assertEqual(len(lines), 400)
        run = json.loads(lines[-1])
        self.assertAlmostEqual(run.pop("ts"), time.time(), delta=60)
        self.assertGreaterEqual(run.pop("seconds"), 0)
        self.assertEqual(run, {"freed": int(out.split()[-4]), "worktrees_removed": 0, "worktrees_kept": 0})
        self.assertIn("orphaned", out)
        self.assertFalse(orphan.exists())
        self.assertFalse(orphan.parent.exists())  # the empty prefix dir goes too
        self.assertFalse(idle.exists())
        self.assertTrue(live.exists())
        self.assertTrue(fresh.exists())
        self.assertIn("changed within the last hour", out)

    def test_a_worktree_is_known_by_each_of_its_paths(self):
        """The editor's sandbox has ~/claude as a link to the host's folder; what was built elsewhere names either."""
        link = self.root.parent / f"{self.root.name}-link"
        link.symlink_to(self.root)
        self.addCleanup(link.unlink)
        pairs = []
        for n, other in enumerate((self.root, "/home/role/claude", link)):
            live, orphan = self.bdir(f"a{n}11111111111111", None, 3), self.bdir(f"b{n}11111111111111", None, 3)
            pairs.append((live, orphan))
            old = (time.time() - 3 * 3600,) * 2
            for d, sources in ((live, [(self.root if other == link else link, "gone"), (other, "live")]), (orphan, [(other, "gone")])):
                for i, (root, ws) in enumerate(sources):
                    (d / f"debug/deps/crate-{i}.d").write_text(f"x: {root}/{ws}/repo/src/lib.rs\n")
                    os.utime(d / f"debug/deps/crate-{i}.d", old)
                os.utime(d / "debug/deps", old)
        used = self.bdir("cc11111111111111", "gone", 3)
        at_work = subprocess.Popen(["sleep", "60"], cwd=used)
        self.addCleanup(at_work.wait)
        self.addCleanup(at_work.kill)
        self.run_clean("--apply", root=link)
        for live, orphan in pairs:
            self.assertEqual((live.exists(), orphan.exists()), (True, False))
        self.assertTrue(used.exists())
        # a sandbox that has only parts of ~/claude cannot write the folder itself, nor tell what is gone
        at_work.kill()
        at_work.wait()
        self.root.chmod(0o500)
        self.addCleanup(self.root.chmod, 0o700)
        self.run_clean("--apply", root=link)
        self.assertTrue(used.exists())

    def test_a_second_clean_and_a_planted_link_remove_nothing(self):
        orphan = self.bdir("aa11111111111111", "gone", 3)
        base = self.root / ".build/cargo"
        fd = os.open(base, os.O_RDONLY)
        fcntl.flock(fd, fcntl.LOCK_EX)
        self.assertIn("another clean", self.run_clean("--apply"))
        self.assertFalse((self.root / ".services/host/clean.jsonl").exists())
        os.close(fd)
        base.rename(self.root / "elsewhere")
        base.symlink_to(self.root / "elsewhere")
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_clean("--apply")
        self.assertTrue((self.root / "elsewhere" / orphan.relative_to(base)).exists())

    def test_what_changes_after_the_checks_deletes_nothing_elsewhere_or_in_use(self):
        first, second = self.bdir("aa11111111111111", "gone", 3), self.bdir("bb11111111111111", "gone", 3)
        base, away = self.root / ".build/cargo", self.root / "work"
        (away / first.name).mkdir(parents=True)
        hygiene = load("hygiene", BIN)
        real = hygiene.remove

        def late(fd, path):
            (second / "debug/deps/new").touch()  # a build begins while the first one is deleted
            first.parent.rename(base / "moved")
            first.parent.symlink_to(away)
            with self.assertRaises(OSError):
                real(fd, path)

        with mock.patch.dict(os.environ, {"CLAUDE_DIR": str(self.root)}), mock.patch.object(hygiene, "remove", late):
            hygiene.clean(True)
        self.assertTrue((away / first.name).exists())
        self.assertTrue(second.exists())

    def test_dry_run_deletes_nothing(self):
        orphan = self.bdir("aa11111111111111", "gone", 3)
        out = self.run_clean()
        self.assertIn(f"would remove {orphan} ", out)
        self.assertTrue(orphan.exists())

    def test_held_lock_kept(self):
        orphan = self.bdir("aa11111111111111", "gone", 3)
        fd = os.open(orphan / "debug/.cargo-lock", os.O_RDONLY)
        self.addCleanup(os.close, fd)
        fcntl.flock(fd, fcntl.LOCK_EX)
        out = self.run_clean("--apply")
        self.assertIn("a build lock is held", out)
        self.assertTrue(orphan.exists())

    def test_allowlisted_kept(self):
        keep = self.bdir("aa11111111111111", "gone", 100)
        for root in (self.root, "/home/role/claude"):
            (self.root / ".services/mechanic/build-allow").write_text(f"# keep\n{root}/.build/cargo/aa/*\n")
            self.assertIn("kept by build-allow", self.run_clean("--apply"))
            self.assertTrue(keep.exists())

    def test_idle_hours_flag(self):
        d = self.bdir("aa11111111111111", None, 10)
        self.run_clean("--apply")
        self.assertTrue(d.exists())
        self.run_clean("--apply", "--build-idle-hours", "5")
        self.assertFalse(d.exists())


class Worktrees(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(os.path.realpath(tmp.name)) / "claude"
        self.repo = self.root / ".bare/r.git"
        env = {"CLAUDE_DIR": str(self.root), "XDG_CONFIG_HOME": str(self.root.parent / "config"),
               "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t.invalid",
               "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t.invalid"}
        patched = mock.patch.dict(os.environ, env)
        patched.start()
        self.addCleanup(patched.stop)
        self.repo.mkdir(parents=True)
        self.git(self.repo, "init", "-q", "--bare", "-b", "main")
        seed = self.worktree("seed", "--orphan", "-b", "main")
        (seed / ".gitignore").write_text("target/\nruns/\nresult\n")
        self.commit(seed, ".gitignore")
        self.git(self.repo, "worktree", "remove", str(seed))
        seed.parent.rmdir()
        self.hygiene = load("hygiene", BIN)

    def git(self, where, *args):
        subprocess.run(["git", "-C", str(where), *args], check=True, capture_output=True)

    def worktree(self, name, *args):
        path = self.root / name / "repo"
        self.git(self.repo, "worktree", "add", "-q", *(args or ("-b", name.replace("/", "-"))), str(path),
                 *(() if "--orphan" in args or "--detach" in args else ("main",)))
        return path

    def commit(self, wt, name):
        (wt / name).touch(exist_ok=True)
        self.git(wt, "add", name)
        self.git(wt, "commit", "-qm", name)

    def age(self, days=3):
        t = (time.time() - days * 86400,) * 2
        for p in [self.root, *self.root.rglob("*")]:
            os.utime(p, t, follow_symlinks=False)

    def clean(self, apply=True, whole=True):
        out = io.StringIO()
        with mock.patch.object(self.hygiene, "sees_all", lambda: whole), contextlib.redirect_stdout(out):
            self.hygiene.clean_worktrees(apply)
        return out.getvalue()

    def test_only_finished_worktrees_go(self):
        landed = self.worktree("landed")
        self.commit(landed, "a")
        (landed / "target").mkdir()
        (landed / "target/out").write_text("ignored")
        (landed / "result").symlink_to("/nix/store/x")
        # a landing rebases: main has the patch under another commit
        main = self.root / "seed/repo"
        self.git(self.repo, "worktree", "add", "-q", str(main), "main")
        self.commit(main, "other")
        self.git(main, "cherry-pick", "--allow-empty", "landed")
        self.git(self.repo, "worktree", "remove", str(main))
        main.parent.rmdir()
        role = self.worktree("operator/item")
        beside = self.worktree("beside")
        (beside.parent / "notes").write_text("mine")
        kept = {}
        kept["commits that are not on main"] = self.worktree("unlanded")
        self.commit(kept["commits that are not on main"], "b")
        dirty = self.worktree("dirty")
        (dirty / ".gitignore").write_text("changed\n")
        untracked = self.worktree("untracked")
        (untracked / "new").write_text("")
        hidden = self.worktree("hidden")
        self.git(hidden, "update-index", "--assume-unchanged", ".gitignore")
        kept["detached head"] = self.worktree("detached", "--detach")
        kept["locked"] = self.worktree("locked")
        self.git(self.repo, "worktree", "lock", str(kept["locked"]))
        kept["holds a repository of its own"] = self.worktree("nested")
        (kept["holds a repository of its own"] / "target/clone/.git").mkdir(parents=True)
        kept["under _tools"] = self.worktree("_tools/own")
        kept["ignored files that are not build output"] = self.worktree("results")
        (kept["ignored files that are not build output"] / "runs").mkdir()
        (kept["ignored files that are not build output"] / "runs/1.json").write_text("the only copy")
        kept["under .build"] = self.worktree(".build/own", "-b", "own")
        kept["a process has it open"] = self.worktree("used")
        at_work = subprocess.Popen(["sleep", "60"], cwd=kept["a process has it open"])
        self.addCleanup(at_work.wait)
        self.addCleanup(at_work.kill)
        again = self.worktree("committed")
        self.age()
        for admin in (self.repo / "worktrees").iterdir():  # as any `git status` does
            os.utime(admin)
            os.utime(admin / "index")
        kept["changed within 2 days"] = self.worktree("recent")
        (self.repo / "worktrees" / (again / ".git").read_text().strip().rpartition("/")[2] / "logs/HEAD").touch()

        finished = (landed, role, beside)
        self.assertEqual(self.clean(apply=False).count("would remove worktree "), 3)
        self.assertIn("removes none", self.clean(whole=False))
        self.assertTrue(all(p.exists() for p in finished))

        out = self.clean()
        for p in finished:
            self.assertIn(f"removed worktree {p}\n", out)
            self.assertFalse(p.exists())
        self.assertFalse(landed.parent.exists())
        self.assertFalse(role.parent.exists())
        self.assertTrue((self.root / "operator").is_dir())
        self.assertTrue((beside.parent / "notes").exists())
        for why, p in [*kept.items(), ("uncommitted or untracked", dirty), ("uncommitted or untracked", untracked),
                       ("told to pass over", hidden), ("changed within 2 days", again)]:
            self.assertRegex(out, f"keep worktree {p}: .*{why}")
            self.assertTrue(p.exists(), why)

    def test_a_config_that_runs_programs_and_a_planted_git_file_keep(self):
        planted, filtered = self.worktree("planted"), self.worktree("filtered")
        (planted / ".git").write_text(f"gitdir: {self.root}/elsewhere\n")
        self.git(self.repo, "config", "filter.x.clean", "false")
        self.age()
        out = self.clean()
        self.assertIn(f"keep worktree {planted}: its .git and the repository do not name each other", out)
        self.assertIn(f"keep worktree {filtered}: the repository's config has filter.x.clean", out)

    def test_a_host_without_the_folders(self):
        with mock.patch.dict(os.environ, {"CLAUDE_DIR": str(self.root / "none")}):
            self.assertEqual(self.clean(), "")

    def test_idle_projects_are_listed_not_removed(self):
        for name in ("old", "operator/older", "new", "design/x"):
            (self.root / name).mkdir(parents=True)
        self.age(61)
        os.utime(self.root / "new")
        with mock.patch.dict(os.environ, {"CLAUDE_DIR": str(self.root)}):
            found = self.hygiene.idle_projects()
        self.assertEqual(found, [str(self.root / "old"), str(self.root / "operator/older")])


if __name__ == "__main__":
    unittest.main()
