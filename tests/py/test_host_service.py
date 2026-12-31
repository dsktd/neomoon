"""container/host-service: installing the declared units as services, and one run of such a service."""

import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

TOOL = Path(__file__).resolve().parents[2] / "container/host-service"


class HostService(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.root = self.dir / "services"
        self.requests = self.root / "host/requests"
        self.requests.mkdir(parents=True)
        (self.root / "host/results").mkdir()
        (self.dir / "scan/tool").mkdir(parents=True)
        (self.dir / "bin").mkdir()
        stub = self.dir / "bin/claude-services"
        stub.write_text(f'#!/bin/sh\necho "$@" >>{self.dir}/calls\n')
        stub.chmod(0o755)
        self.config = self.dir / "config.json"
        self.env = {**os.environ, "NEOMOON_CONFIG": str(self.config), "CLAUDE_SERVICES_DIR": str(self.root), "HOST_SERVICE_EVERY": "0.05",
                    "CLAUDE_SERVICES_SCAN": str(self.dir / "scan"), "PATH": f"{self.dir}/bin:{os.environ['PATH']}"}

    def declare(self, *names):
        self.config.write_text(json.dumps({"host_services": {n: {"unit": f"{n}.target"} for n in names}}))
        return subprocess.run([sys.executable, "-I", TOOL, "install", self.root], env=self.env, capture_output=True, text=True, check=True).stdout

    def host_says(self, state):
        (self.root / "host/status.json").write_text(json.dumps({"ts": time.time() + 1, "services": {"tool": state}}))

    def start(self):
        run = subprocess.Popen([sys.executable, "-I", TOOL, "run", "tool"], env=self.env, stdout=subprocess.PIPE, text=True)
        self.addCleanup(run.stdout.close)
        self.addCleanup(run.wait)
        self.addCleanup(run.kill)
        self.assertIn("start it", run.stdout.readline())
        return run

    def asked(self):
        return sorted(json.loads(f.read_text())["args"]["action"] for f in self.requests.glob("*.json"))

    def end(self, run):
        run.send_signal(signal.SIGTERM)
        self.assertEqual(run.wait(5), 0)

    def test_a_declared_unit_is_a_service_that_waits_to_be_started(self):
        self.declare("tool")
        self.assertTrue(os.access(self.root / "tool/run", os.X_OK))
        (self.root / "tool/disabled").unlink()  # the user wants it at every start
        self.declare("tool")
        self.assertFalse((self.root / "tool/disabled").exists())
        self.declare()
        self.assertFalse((self.root / "tool/run").exists())

    def test_a_service_of_that_name_is_left_alone(self):
        (self.root / "tool").mkdir()
        (self.root / "tool/run").write_text("mine")
        self.assertIn("another service", self.declare("tool"))
        self.assertEqual((self.root / "tool/run").read_text(), "mine")

    def test_a_stop_ends_the_unit_and_a_container_that_ends_does_not(self):
        run = self.start()
        self.host_says("active")
        self.assertIn("it runs", run.stdout.readline())
        self.end(run)
        self.assertEqual(self.asked(), ["start"])
        run = self.start()
        (self.dir / "scan/tool/stopping").touch()
        self.end(run)
        self.assertEqual(self.asked(), ["start", "start", "stop"])

    def test_a_unit_stopped_on_the_host_stops_the_service(self):
        run = self.start()
        self.host_says("inactive")  # still so while its parts start
        time.sleep(0.2)
        self.host_says("active")
        self.assertIn("it runs", run.stdout.readline())
        self.host_says("inactive")
        self.assertIn("inactive on the host", run.stdout.readline())
        for _ in range(100):
            if (self.dir / "calls").exists() and (self.dir / "calls").read_text():
                break
            time.sleep(0.05)
        self.assertEqual((self.dir / "calls").read_text(), "stop tool\n")

    def test_a_refusal_is_told(self):
        run = self.start()
        ident = next(self.requests.glob("*.json")).stem
        (self.root / f"host/results/{ident}.json").write_text(json.dumps({"ok": False, "text": "refused: no such service"}))
        self.assertIn("refused: no such service", run.stdout.readline())

    def test_a_role_without_the_supervisor_asks_and_is_told_the_hosts_answer(self):
        for ok, text in ((True, "start tool.target"), (False, "refused: no such service")):
            with self.subTest(text):
                ask = subprocess.Popen([sys.executable, "-I", TOOL, "ask", "tool", "start"], env=self.env, stdout=subprocess.PIPE, text=True)
                self.addCleanup(ask.stdout.close)
                self.addCleanup(ask.kill)
                for _ in range(100):
                    if waiting := list(self.requests.glob("*.json")):
                        break
                    time.sleep(0.05)
                self.assertEqual(json.loads(waiting[0].read_text())["args"], {"action": "start", "name": "tool"})
                result = self.root / f"host/results/{waiting[0].name}"
                waiting[0].unlink()  # as the host takes it
                result.write_text(json.dumps({"state": "running"}))
                time.sleep(0.2)
                self.assertIsNone(ask.poll())
                result.write_text(json.dumps({"state": "done", "ok": ok, "text": text}))
                self.assertEqual(ask.wait(5), 0 if ok else 1)
                self.assertIn(text, ask.stdout.read())


if __name__ == "__main__":
    unittest.main()
