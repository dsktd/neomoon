"""The state of the Manager's container as JSON: agents, services, the host's look, the running game.

    serve.py [port]

GET /status.json on 127.0.0.1 (Grafana's page Health), and the same in the file status.json beside this script every
30 s, for readers in other containers. A source that fails is an {"error"} in its place.
Environment: CLAUDE_SERVICES_DIR (default ~/claude/.services).
"""

import json
import os
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# run.nu starts this with python3 -I, which leaves the script's own directory off sys.path
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import host

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8421
SERVICES = os.environ.get("CLAUDE_SERVICES_DIR") or os.path.expanduser(
    "~/claude/.services"
)
SCAN = os.environ.get("CLAUDE_SERVICES_SCAN") or "/run/claude-services"
SOURCE_ERRORS = (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError)
_cache = {}
_lock = threading.Lock()


def cached(key, ttl, fn):
    """fn() -> data, or raises; failures are cached for a short while too, so a broken source is not retried per request."""
    with _lock:
        hit = _cache.get(key)
        if hit and time.time() - hit[0] < (ttl if hit[1] is None else min(ttl, 15)):
            return hit[2] if hit[1] is None else {"error": hit[1]}
        try:
            val, err = fn(), None
        except SOURCE_ERRORS as e:  # a failing source is shown, not fatal
            val, err = None, f"{type(e).__name__}: {e}"[:200]
        _cache[key] = (time.time(), err, val)
        return val if err is None else {"error": err}


def run(*cmd, timeout=15):
    return subprocess.run(
        cmd, capture_output=True, text=True, timeout=timeout, check=True
    ).stdout


def agents():
    out = json.loads(run("claude", "agents", "--json"))
    now = time.time()
    return [
        {
            "name": a.get("name") or a.get("id"),
            "status": a.get("state") or a.get("status"),
            "kind": a.get("kind"),
            "model": a.get("model"),
            "age_s": int(now - a["startedAt"] / 1000) if a.get("startedAt") else None,
        }
        for a in out
    ]


def alive(name):
    """Whether runit's supervisor for the service reports it up, as `claude-services list` does: a pid-and-cwd test missed services whose run script changes directory. One that 2.0 runs says so in `pid` (core/neomoon/sandbox/service.sh)."""
    try:
        with open(os.path.join(SERVICES, name, "pid")) as f:
            if f.read().strip() == "2.0":
                return True
    except OSError:
        pass
    try:
        with open(os.path.join(SCAN, name, "supervise", "stat")) as f:
            return f.read().strip() == "run"
    except OSError:
        return False


def services():
    out = []
    for name in sorted(os.listdir(SERVICES)):
        d = os.path.join(SERVICES, name)
        if not os.access(os.path.join(d, "run"), os.X_OK):
            continue

        def read(f, d=d):
            try:
                return open(os.path.join(d, f)).read()
            except OSError:
                return ""

        port = next(
            (
                l.split("=", 1)[1].strip()
                for l in read("env").splitlines()
                if l.startswith("PORT=")
            ),
            "",
        )
        if alive(name):
            state = "running"
        else:
            state = (
                "disabled" if os.path.exists(os.path.join(d, "disabled")) else "stopped"
            )
        out.append({"name": name, "port": port or None, "state": state})
    return out


def game():
    """The host service's look for a running game, null on a host that does not look (lib/games.nu)."""
    with open(os.path.join(SERVICES, "host/status.json")) as f:
        return json.load(f).get("game")


def gather():
    return {
        "now": int(time.time()),
        "agents": cached("agents", 10, agents),
        "services": cached("services", 0, services),
        "host": cached("host", 10, host.host),
        "game": cached("game", 3, game),
    }


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        route = self.path.split("?")[0]
        if route != "/status.json":
            self.send_error(404)
            return
        body = json.dumps(gather()).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        pass


def write_loop(path, every=30):
    """status.json for readers in other containers, which cannot reach this port."""
    while True:
        try:
            tmp = f"{path}.tmp"
            with open(tmp, "w") as f:
                json.dump(gather(), f)
            os.replace(tmp, path)
        except Exception:  # noqa: BLE001,S110
            pass  # the sampler must outlive any gather() failure
        time.sleep(every)


if __name__ == "__main__":
    threading.Thread(
        target=write_loop,
        args=(os.path.join(os.path.dirname(os.path.abspath(__file__)), "status.json"),),
        daemon=True,
    ).start()
    class Server(ThreadingHTTPServer):
        def handle_error(self, request, client_address):
            # A browser that closes its tab mid-reply is not an error worth a traceback
            if not isinstance(sys.exc_info()[1], (BrokenPipeError, ConnectionResetError)):
                super().handle_error(request, client_address)

    Server(("127.0.0.1", PORT), Handler).serve_forever()
