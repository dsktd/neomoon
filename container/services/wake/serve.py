"""wake: start a stopped project service on its first request, answer with a reloading page.

The proxy routes /<name>/... of a stopped service that has a `project` file here (header
X-Wake: <name>). Only such names are started, never a `disabled` one; the start runs detached,
and the proxy's route switches to the service once it is up, so the reload lands there.
Every 5 minutes it runs `claude-services idle-stop`, which stops the project services whose
project went idle.
"""

import html
import os
import re
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NAME = re.compile(r"[a-z0-9_-]+")


def wakeable(name):
    d = os.path.join(ROOT, name)
    return (NAME.fullmatch(name) and os.path.isfile(os.path.join(d, "project"))
            and not os.path.exists(os.path.join(d, "disabled")))


class Wake(BaseHTTPRequestHandler):
    def do_GET(self):
        name = self.headers.get("X-Wake", "")
        if not wakeable(name):
            self.send_error(404, "not a project service")
            return
        subprocess.Popen(["claude-services", "start", name], start_new_session=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL)
        n = html.escape(name)
        body = (f'<!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="2">'
                f"<title>Starting {n}</title><p>Starting {n}; this page reloads.</p>").encode()
        self.send_response(503)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Retry-After", "2")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_POST = do_GET

    def log_message(self, fmt, *args):
        pass


def idle_stop():
    while True:
        time.sleep(300)
        subprocess.run(["claude-services", "idle-stop"], stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)


if __name__ == "__main__":
    threading.Thread(target=idle_stop, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Wake).serve_forever()
