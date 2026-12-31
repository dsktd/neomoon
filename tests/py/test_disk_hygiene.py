"""bin/claude-disk-hygiene against a temp ~/claude: only orphaned and idle build dirs go."""

import isolate  # noqa: F401, I001
import fcntl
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
        out = self.run_clean("--apply")
        self.assertIn(f"removed {orphan} ", out)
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


if __name__ == "__main__":
    unittest.main()
