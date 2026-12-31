"""haiku: one short Claude Haiku call for Neomoon, made with the Claude sign-in of the manager's container.

Neomoon's container has no Claude sign-in, so this runs in the manager's, or in a sandbox of 2.0 that has
taken over that sign-in (core/neomoon/sandbox/service.py), and the
Neomoon (and the Neomoon gateway, for a phone) asks it over the Unix socket HAIKU_DIR/sock,
HTTP, one request:

    POST /   {"prompt": "...", "system": "..."}    (system optional; body at most 8 KB)
    200      {"text": "...", "latency_ms": n}
    4xx/5xx  {"error": "one printable line"}

Nothing else is answered: another method, path, key or type is refused, as is a request past
HAIKU_RATE (default 30) a minute. The model is fixed.

The call is made by Claude Code (`claude -p`, HAIKU_CLAUDE names the program), so with the
sign-in it finds in its home and nothing of it in here. The turns of one process share their
context, so each request gets a process of its own, which answers it and ends: no request sees
another's text. It runs without tools, customizations or a stored session, in the empty
directory HAIKU_DIR/empty, and Neomoon's hooks skip it (NEOMOON_ASK); the request goes in on
stdin, never in the arguments. The request's `system` leads the user turn as an <instructions> block. The model
thinks before it answers and Claude Code caps thinking and answer together (CLI_TOKENS);
an answer cut at that cap is returned as far as it got. A process that has not answered in
HAIKU_TIMEOUT (default 20) seconds is killed. While one runs the file HAIKU_DIR/busy is locked: it may be
renewing the sign-in, and whoever stops this waits for it.

Of an answer only the text leaves; of an error only its status.

Every container of the user shares ~/claude and the uid, so any role can ask: the limits above
are what a caller gets. The log has one line per request: size, status and
milliseconds; never a prompt or a reply. One more says that the sign-in has ended.
"""

import collections
import fcntl
import json
import os
import socketserver
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler
from pathlib import Path

DIR = Path(os.environ.get("HAIKU_DIR") or Path(__file__).resolve().parent)
RATE = int(os.environ.get("HAIKU_RATE", "30"))
CLAUDE = os.environ.get("HAIKU_CLAUDE", "claude")
TIMEOUT = float(os.environ.get("HAIKU_TIMEOUT", "20"))  # seconds Claude Code has for one answer
CLI_TOKENS = 3000  # thinking and answer together: a widget repair takes up to 1500
CLI_SYSTEM = (
    "You answer one short request from a text editor. When the message opens with an "
    "<instructions> block, follow it exactly. Give the answer only: no preamble, no questions."
)
MODEL = "claude-haiku-5-5"
MAX_BODY = 8192
FIELDS = {"system", "prompt"}


class Reject(Exception):
    def __init__(self, status, reason):
        super().__init__(reason)
        self.status, self.reason = status, reason


def validate(raw):
    """The request in the bytes RAW as (system, prompt), or Reject."""
    try:
        req = json.loads(raw)
    except ValueError:  # bad JSON, or not UTF-8
        raise Reject(400, "request is not JSON") from None
    if not isinstance(req, dict):
        raise Reject(400, "request is not an object")
    if extra := sorted(set(req) - FIELDS):
        raise Reject(400, f"unknown field {extra[0]!r:.40}")
    prompt, system = req.get("prompt"), req.get("system", "")
    if not isinstance(prompt, str) or not prompt.strip():
        raise Reject(400, "prompt is a non-empty string")
    if not isinstance(system, str):
        raise Reject(400, "system is a string")
    return system, prompt


class Rate:
    """At most LIMIT calls in any PER seconds."""

    def __init__(self, limit, per=60.0, now=time.monotonic):
        self.limit, self.per, self.now = limit, per, now
        self.lock = threading.Lock()
        self.times = collections.deque()

    def take(self):
        with self.lock:
            t = self.now()
            while self.times and t - self.times[0] >= self.per:
                self.times.popleft()
            if len(self.times) >= self.limit:
                return False
            self.times.append(t)
            return True


def line(text):
    """TEXT as one printable line of at most 200 characters."""
    return "".join(c for c in str(text) if c.isprintable()).strip()[:200]


def spawn():
    """A new process waiting for its one request on stdin, or Reject."""
    argv = [CLAUDE, "-p", "--model", MODEL, "--tools", "", "--system-prompt", CLI_SYSTEM]
    argv += ["--no-session-persistence", "--safe-mode", "--strict-mcp-config", "--disable-slash-commands"]
    argv += ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
    env = {k: v for k, v in os.environ.items() if not k.startswith("ANTHROPIC_")}
    env |= {"NEOMOON_ASK": "1", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": str(CLI_TOKENS)}
    try:
        return subprocess.Popen(
            argv, cwd=DIR / "empty", env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
        )
    except OSError:
        raise Reject(503, "Claude Code cannot be started here") from None


def ask(system, prompt):
    """The model's text for PROMPT under SYSTEM, or Reject."""
    proc = spawn()
    text = f"<instructions>\n{system}\n</instructions>\n\n{prompt}" if system else prompt
    turn = {"type": "user", "message": {"role": "user", "content": text}}
    late = threading.Event()
    timer = threading.Timer(TIMEOUT, lambda: (late.set(), proc.kill()))
    timer.start()
    said, result = [], None
    try:
        proc.stdin.write(json.dumps(turn).encode() + b"\n")
        proc.stdin.flush()
        for raw in proc.stdout:
            try:
                event = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(event, dict):
                continue
            message = event.get("message")
            message = message if isinstance(message, dict) else {}
            if event.get("type") == "assistant" and message.get("model") != "<synthetic>":
                blocks = message.get("content")
                said += [b.get("text", "") for b in blocks or [] if isinstance(b, dict) and b.get("type") == "text"]
            elif event.get("type") == "user":  # Claude Code's own turn: the answer hit the cap
                break
            elif event.get("type") == "result":
                result = event
                break
    except OSError:
        pass
    finally:
        timer.cancel()
        end(proc)
    if late.is_set():
        raise Reject(504, f"Claude Code gave no answer in {TIMEOUT:g} s")
    if result is None and said:
        return "".join(said)
    if result is None or result.get("is_error") or not isinstance(result.get("result"), str):
        status = result.get("api_error_status") if result else None
        if status == 401:
            print('haiku: error: the Claude sign-in has ended (docs/operating.md, "A service in 2.0")', flush=True)
        raise Reject(502, line(f"Claude Code gave an error {status if type(status) is int else ''}"))
    if not result["result"]:
        raise Reject(502, "Claude Code gave no text")
    return result["result"]


def end(proc):
    """Kill and reap the process PROC and close its pipes."""
    proc.kill()
    proc.wait()
    for pipe in (proc.stdin, proc.stdout):
        try:
            pipe.close()
        except OSError:  # what could not be written to it any more
            pass


class Handler(BaseHTTPRequestHandler):
    """POST / only; each POST is one line of the log: size, status and milliseconds."""

    timeout = 10  # a caller that sends nothing
    server_version, sys_version = "haiku", ""

    def log_message(self, *_):
        pass

    def address_string(self):
        return "unix"

    def answer(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        t0, size, status = time.monotonic(), 0, 200
        try:
            if self.path != "/":
                raise Reject(404, "the one endpoint is POST /")
            try:
                size = int(self.headers.get("Content-Length", ""))
            except ValueError:
                raise Reject(411, "Content-Length is needed") from None
            if not 0 <= size <= MAX_BODY:
                raise Reject(413, f"request over {MAX_BODY} bytes")
            system, prompt = validate(self.rfile.read(size))
            if not self.server.rate.take():
                raise Reject(429, f"over {self.server.rate.limit} requests a minute")
            with open(DIR / "busy", "a") as busy:
                fcntl.flock(busy, fcntl.LOCK_SH)
                text = ask(system, prompt)
            self.answer(200, {"text": text, "latency_ms": round((time.monotonic() - t0) * 1000)})
        except Reject as no:
            status = no.status
            self.close_connection = True
            self.answer(status, {"error": no.reason})
        finally:
            print(f"{size}b {status} {round((time.monotonic() - t0) * 1000)}ms", flush=True)


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True


def main():
    (DIR / "empty").mkdir(exist_ok=True)
    path = DIR / "sock"
    path.unlink(missing_ok=True)
    old = os.umask(0o177)  # the socket is its owner's only
    try:
        server = Server(str(path), Handler)
    finally:
        os.umask(old)
    server.rate = Rate(RATE)
    print(f"haiku: listening on {path}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
