"""claude-services drain, with a fake runit: a running service's `drain` is asked before a restart or a stop."""

import isolate  # noqa: F401, I001
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from test_services_refresh import SH, SV


class Drain(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        r = self.r = Path(tmp.name)
        (r / "bin").mkdir()
        for n in ("sv", "runsvdir", "chpst"):
            self.script(r / "bin" / n, SV)
        # queue and slow run, off does not, other is another container's
        for n in ("queue", "slow", "off", "other"):
            self.script(r / "svc" / n / "drain", f'echo "{n} $1" >>{r}/asked\n[ {n} != slow ]\n')
            self.script(r / "svc" / n / "run", "exec sleep 1\n")
            (r / "scan" / n / "supervise").mkdir(parents=True)
            os.mkfifo(r / "scan" / n / "supervise/ok")
            if n != "off":
                (r / "scan" / n / "up").touch()
        (r / "svc/other/only").write_text("editor\n")
        self.env = {**os.environ, "PATH": f"{r}/bin:{os.environ['PATH']}", "CLAUDE_SERVICES_DIR": str(r / "svc"),
                    "CLAUDE_SERVICES_SCAN": str(r / "scan"), "CLAUDE_SERVICES_TASKS": "", "SVLOG": str(r / "sv.log"),
                    "CLAUDE_ROLE": "manager"}

    def script(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text if text.startswith("#!") else f"#!/bin/sh\n{text}")
        path.chmod(0o755)

    def cs(self, *a):
        return subprocess.run(["sh", str(SH), *a], env=self.env, capture_output=True, text=True, timeout=30).returncode

    def asked(self):
        return (self.r / "asked").read_text().splitlines()

    def test_every_running_service_here_is_asked(self):
        self.assertEqual(self.cs("drain", "5"), 1)  # slow did not get there
        self.assertEqual(self.asked(), ["queue 5", "slow 5"])

    def test_a_stop_notes_what_it_cuts(self):
        self.cs("stop", "queue")
        self.assertEqual(self.asked(), ["queue 0"])

    def test_only_seconds_or_off(self):
        self.assertEqual(self.cs("drain", "off"), 1)
        self.assertEqual(self.cs("drain", "soon"), 2)
        self.assertEqual(self.asked(), ["queue off", "slow off"])


if __name__ == "__main__":
    unittest.main()
