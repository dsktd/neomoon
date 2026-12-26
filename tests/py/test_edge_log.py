"""The edge's access log keeps no request header but the browser's name, in old lines and new."""

import json
import os
import shutil
import socket
import subprocess
import tempfile
import time
import unittest
import urllib.request
from pathlib import Path

EDGE = Path(__file__).resolve().parents[2] / "container" / "claude-edge"
PRINT = (
    "import sys\nfrom importlib.machinery import SourceFileLoader\n"
    "m = SourceFileLoader('edge', sys.argv[1]).load_module()\n"
    "print('{\\n\\tadmin off\\n' + m.HITS_LOG + '}\\nhttp://127.0.0.1:' + sys.argv[2] + ' {\\n' + m.LOG_HITS + '\\trespond ok\\n}')"
)


class EdgeLog(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name) / "services" / "edge"
        self.dir.mkdir(parents=True)
        self.log = self.dir / "access.log"
        self.env = os.environ | {
            "HOME": tmp.name,
            "CLAUDE_SERVICES_DIR": str(self.dir.parent),
            "NEOMOON_EDGE_DOMAIN": "example.org",
        }

    def edge(self, *args, **env):
        cmd = ["python3", "-I", str(EDGE), *args]
        return subprocess.run(cmd, env=self.env | env, capture_output=True, text=True, check=True).stdout

    def test_scrub_takes_the_headers_out_and_the_counts_stay(self):
        line = {
            "ts": time.time(),
            "status": 200,
            "request": {
                "method": "GET",
                "host": "app.share.example.org",
                "uri": "/",
                "remote_ip": "abcd",
                "client_ip": "abcd",
                "headers": {"User-Agent": ["Firefox"], "X-Session": ["hunter2"]},
            },
        }
        (self.dir / "sites").mkdir()
        (self.dir / "sites" / "app.json").write_text(json.dumps({"host": "app.share.example.org", "app": 9}))
        self.log.write_text(json.dumps(line, separators=(",", ":")) + "\nhalf a line, hunter2\n")
        self.edge("scrub", NEOMOON_EDGE_DOMAIN="")
        text = self.log.read_text()
        self.assertNotIn("hunter2", text)
        self.assertEqual(json.loads(text)["user_agent"], "Firefox")
        self.assertEqual(self.log.stat().st_mode & 0o777, 0o600)
        self.assertIn("app.share.example.org", self.edge("stats"))
        self.edge("scrub")
        self.assertEqual(self.log.read_text(), text)

    @unittest.skipUnless(shutil.which("caddy"), "no caddy")
    def test_caddy_logs_no_header_but_the_browser(self):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        conf = self.dir / "Caddyfile"
        conf.write_text(
            subprocess.run(
                ["python3", "-c", PRINT, str(EDGE), str(port)], env=self.env, capture_output=True, text=True, check=True
            ).stdout
        )
        caddy = subprocess.Popen(
            ["caddy", "run", "--adapter", "caddyfile", "--config", str(conf)], env=self.env, stderr=subprocess.DEVNULL
        )
        self.addCleanup(caddy.wait)
        self.addCleanup(caddy.terminate)
        req = urllib.request.Request(
            f"http://127.0.0.1:{port}/?q=hunter2", headers={"User-Agent": "Firefox", "X-Session": "hunter2", "Cookie": "hunter2"}
        )
        for _ in range(100):
            try:
                urllib.request.urlopen(req, timeout=5).read()
                break
            except OSError:
                time.sleep(0.1)
        for _ in range(50):
            if self.log.exists() and self.log.read_text().endswith("\n"):
                break
            time.sleep(0.1)
        text = self.log.read_text()
        self.assertNotIn("hunter2", text)
        entry = json.loads(text.splitlines()[0])
        self.assertEqual(entry["user_agent"], "Firefox")
        self.assertNotIn("headers", entry["request"])


if __name__ == "__main__":
    unittest.main()
