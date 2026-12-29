"""The edge at a boot: up while a site or page is published, else off as shipped."""

import json
import os
import shutil
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

CONTAINER = Path(__file__).resolve().parents[2] / "container"


class EdgeBoot(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "services"
        self.edge = self.root / "edge"
        self.edge.mkdir(parents=True)
        self.env = {k: v for k, v in os.environ.items() if k != "CLAUDE_ROLE"} | {
            "HOME": tmp.name,
            "CLAUDE_SERVICES_DIR": str(self.root),
            "CLAUDE_SERVICES_SCAN": str(Path(tmp.name) / "scan"),
            "CLAUDE_SERVICES_BUNDLED": str(Path(tmp.name) / "bundle"),
            "CLAUDE_SERVICES_DELAY": "0",
            "NEOMOON_EDGE_DOMAIN": "example.org",
        }

    def write(self, path, data):
        path = self.root / path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data))

    def wanted(self, **env):
        cmd = ["python3", "-I", str(CONTAINER / "claude-edge"), "wanted"]
        return subprocess.run(cmd, env=self.env | env).returncode == 0

    def test_a_site_or_an_unexpired_page(self):
        self.assertFalse(self.wanted())
        page = "shares/pages-meta/x.json"
        self.write(page, {"expires": time.time() - 5})
        self.assertFalse(self.wanted())
        for expires in (time.time() + 60, None):
            self.write(page, {"expires": expires})
            self.assertTrue(self.wanted())
        (self.root / page).unlink()
        self.write("edge/sites/app.json", {"host": "app.share.example.org", "app": 9})
        self.assertTrue(self.wanted())
        self.assertFalse(self.wanted(NEOMOON_EDGE_DOMAIN=""))

    def test_the_test_host_only_while_mapped(self):
        def config():
            cmd = ["python3", "-I", str(CONTAINER / "claude-edge"), "config"]
            subprocess.run(cmd, env=self.env | {"PATH": "/nonexistent"}, executable=shutil.which("python3"), check=True)
            return (self.edge / "Caddyfile").read_text()

        self.assertNotIn("test.example.org", config())
        self.write("edge/test-route.json", {"port": 9, "expires": time.time() + 60})
        self.assertIn("test.example.org:8444 {", config())
        self.write("edge/test-route.json", {"port": 9, "expires": time.time() - 5})
        self.assertNotIn("test.example.org", config())

    def end(self):
        """The supervisor start-all left, and what it runs."""
        scan = self.env["CLAUDE_SERVICES_SCAN"].encode()
        for p in Path("/proc").glob("[0-9]*"):
            try:
                args = (p / "cmdline").read_bytes().split(b"\0")
            except OSError:
                continue
            if b"runsvdir" in args[0] and scan in args:
                subprocess.run(["sv", "-w", "5", "exit", f"{scan.decode()}/edge"], capture_output=True)
                os.kill(int(p.name), signal.SIGHUP)

    @unittest.skipUnless(shutil.which("runsvdir"), "no runit")
    def test_start_all(self):
        for name in ("edge", "other"):
            (self.root / name).mkdir(exist_ok=True)
            run = self.root / name / "run"
            run.write_text("#!/bin/sh\nexec sleep 60\n")
            run.chmod(0o755)
            (self.root / name / "disabled").touch()
        cs = ["sh", str(CONTAINER / "services.sh")]

        def started():
            r = subprocess.run([*cs, "start-all"], env=self.env, capture_output=True, text=True)
            return [n for n in ("edge", "other") if f" {n} " in r.stdout]

        self.addCleanup(self.end)
        self.assertEqual(started(), [])
        self.write("edge/sites/app.json", {"host": "app.share.example.org", "app": 9})
        self.assertEqual(started(), ["edge"])


if __name__ == "__main__":
    unittest.main()
