"""container/start-watch: a daemon without a socket is recorded, reported and killed; one with it is left alone."""

import isolate  # noqa: F401, I001
import os
import socket
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class StartWatch(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = Path(tmp.name)
        (self.d / "bin").mkdir()
        # a stand-in for the repair request: keeps what it reads
        (self.d / "bin/claude-mechanic-request").write_text(
            f"import sys\nopen({str(self.d / 'asked')!r}, 'a').write(sys.stdin.read())\n")
        self.daemon = subprocess.Popen(["sleep", "60"])
        self.addCleanup(self.daemon.wait)
        self.addCleanup(self.daemon.kill)

    def watch(self, wait="0.3"):
        return subprocess.run([sys.executable, "-I", str(ROOT / "container/start-watch"), str(self.daemon.pid),
                               str(self.d / "socket"), str(self.d)], capture_output=True, text=True, timeout=30,
                              env=dict(os.environ, NEOMOON_START_WAIT=wait, NEOMOON_LAUNCHER=str(self.d)))

    def test_a_hung_daemon_is_recorded_reported_and_killed(self):
        (self.d / "socket").write_text("")  # a leftover that takes no connection
        p = self.watch()
        self.assertEqual(self.daemon.wait(5), -15)
        [file] = self.d.glob("hung-2*.txt")
        text = file.read_text()
        self.assertIn("threads:", text)
        self.assertRegex(text, rf"(?m)^{self.daemon.pid} sleep S ")
        self.assertIn(str(file), p.stderr)
        self.assertIn(str(file), (self.d / "asked").read_text())
        self.assertEqual((self.d / "hung-count").read_text(), "1\n")

    def test_a_daemon_that_answers_is_left_alone(self):
        (self.d / "hung-count").write_text("2\n")
        with socket.socket(socket.AF_UNIX) as s:
            s.bind(str(self.d / "socket"))
            s.listen()
            self.assertEqual(self.watch().stderr, "")
        self.assertIsNone(self.daemon.poll())
        self.assertFalse((self.d / "hung-count").exists())
        self.assertFalse((self.d / "asked").exists())

    def test_a_daemon_that_ended_is_no_hang(self):
        self.daemon.kill()
        self.daemon.wait()
        self.watch(wait="20")
        self.assertEqual(list(self.d.glob("hung-*")), [])

    def test_the_slot_starts_it_before_the_daemon(self):
        run = (ROOT / "container/services/claude-neomacs/run").read_text()
        self.assertLess(run.index("/start-watch\" $$"), run.index('exec "$NEOMACS_BIN" -q'))


if __name__ == "__main__":
    unittest.main()
