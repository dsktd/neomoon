"""container/neomacs-metrics: what a minute of an editor's counters becomes in the metrics store."""

import isolate  # noqa: F401, I001
import copy
import http.server
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

from loadbin import load

SCRIPT = Path(__file__).resolve().parents[2] / "container/neomacs-metrics"
nm = load("neomacs_metrics", SCRIPT)
FRAME = {"presents": 100, "frame_p95_us": 8000, "frame_p99_us": 16000, "max_commit_to_present_us": 41000,
         "demand_reasons": {"redisplay": 90, "expose": 10, "video": 0}}
REPORT = {"frame": FRAME, "gc": {"collections": 5, "live_bytes": 3 * 2**20}}


class Rows(unittest.TestCase):
    def test_a_minute_is_the_change_of_the_counters(self):
        later = copy.deepcopy(REPORT)
        later["frame"].update(presents=160, demand_reasons={"redisplay": 150, "expose": 10, "video": 0})
        later["gc"]["collections"] = 7
        a, b = ({"at": at, "cpu": cpu, "rss": 500.0, "metrics": m} for at, cpu, m in ((0, 10.0, REPORT), (60, 16.0, later)))
        got = {(n, labels.get("reason")): v for n, v, labels in nm.rows("dev", a, b)}
        self.assertEqual(got, {("emacs_rss_mb", None): 500.0, ("emacs_cpu_pct", None): 10.0, ("emacs_heap_mb", None): 3.0,
                               ("emacs_frame_p95_ms", None): 8.0, ("emacs_frame_p99_ms", None): 16.0, ("emacs_frame_max_ms", None): 41.0,
                               ("emacs_gcs", None): 2, ("emacs_frames", None): 60, ("emacs_frame_reason", "redisplay"): 60})
        # the first sample has no rates; without a server only the process is there
        self.assertEqual({n for n, _, _ in nm.rows("dev", None, {**a, "metrics": None})}, {"emacs_rss_mb"})

    def test_it_samples_while_the_editor_lives_and_ends_with_it(self):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(json.dumps(REPORT).encode())

            def log_message(self, *_):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        with tempfile.TemporaryDirectory() as d:
            db = Path(d) / "metrics.sqlite"
            editor = subprocess.Popen(["sleep", "30"])
            sampler = subprocess.Popen([sys.executable, "-I", str(SCRIPT), str(editor.pid), str(server.server_port), "/x/claude-neomacs"],
                                       env={**os.environ, "NEOMOON_METRICS_DB": str(db), "NEOMACS_METRICS_EVERY": "0.1"})
            try:
                time.sleep(1)
                editor.kill()
                editor.wait()
                self.assertEqual(sampler.wait(5), 0)
            finally:
                editor.kill()
                sampler.kill()
                sampler.wait()
            with sqlite3.connect(db) as con:
                rows = dict(con.execute("select name, labels from metrics"))
            self.assertEqual(json.loads(rows["emacs_heap_mb"]), {"daemon": "stable"})
            self.assertIn("emacs_cpu_pct", rows)


class Start(unittest.TestCase):
    def test_the_service_starts_it_before_the_editor_with_its_port(self):
        run = (SCRIPT.parent / "services/claude-neomacs/run").read_text()
        self.assertLess(run.index("export NEOMACS_DIAGNOSTICS_PORT"), run.index("/neomacs-metrics\" $$"))
        self.assertLess(run.index("/neomacs-metrics\" $$"), run.index('exec "$NEOMACS_BIN" -q'))


if __name__ == "__main__":
    unittest.main()
