"""container/shims/on: what it asks the host's socket, and what it makes of the answer."""

import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

ON = Path(__file__).resolve().parents[2] / "container/shims/on"


class On(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        (Path(self.tmp.name) / "remote-run").mkdir()

    def on(self, *args, answer=None):
        """Run `on ARGS`; with ANSWER a host that says those lines. The result and what was asked."""
        asked = []
        if answer is not None:
            server = socket.socket(socket.AF_UNIX)
            self.addCleanup(server.close)
            server.bind(f"{self.tmp.name}/remote-run/sock")
            server.listen()

            def serve():
                conn, _ = server.accept()
                with conn:
                    asked.append(json.loads(conn.makefile().readline()))
                    conn.sendall("".join(json.dumps(a) + "\n" for a in answer).encode())

            thread = threading.Thread(target=serve, daemon=True)
            thread.start()
        done = subprocess.run([sys.executable, ON, *args], capture_output=True, text=True, timeout=20,
                              env={**os.environ, "CLAUDE_SERVICES_DIR": self.tmp.name})
        return done, asked

    def test_output_and_exit_code_are_the_commands(self):
        done, asked = self.on("desktop", "systemctl", "is-active", "x y",
                              answer=[{"out": "ä 1\n"}, {"err": "oh\n"}, {"out": "2\n"}, {"exit": 3}])
        self.assertEqual(asked, [{"host": "desktop", "argv": ["systemctl", "is-active", "x y"]}])
        self.assertEqual((done.returncode, done.stdout, done.stderr), (3, "ä 1\n2\n", "oh\n"))

    def test_a_refusal_says_why(self):
        done, _ = self.on("desktop", "rm", "x", answer=[{"refused": "rm is not on the read list"}])
        self.assertEqual((done.returncode, done.stdout), (125, ""))
        self.assertIn("rm is not on the read list", done.stderr)

    def test_a_connection_that_ends_early_is_no_success(self):
        done, _ = self.on("desktop", "uptime", answer=[{"out": "half"}])
        self.assertEqual(done.returncode, 125)

    def test_nothing_set_up(self):
        done, _ = self.on("desktop", "uptime")
        self.assertEqual(done.returncode, 125)
        self.assertIn("the user sets it up", done.stderr)

    def test_a_host_alone_is_no_command(self):
        done, _ = self.on("desktop")
        self.assertEqual(done.returncode, 125)


if __name__ == "__main__":
    unittest.main()
