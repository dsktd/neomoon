"""haiku: one short Claude Haiku call for Neomoon, made with this container's Claude sign-in.

Neomoon's container has no Claude sign-in, so this runs in the manager's container and the
Neomoon (and the Neomoon gateway, for a phone) asks it over the Unix socket HAIKU_DIR/sock,
HTTP, one request:

    POST /   {"kind": "actions"|"complete"|"explain", "prompt": "...", "system": "..."}
                                             (system optional; body at most 8 KB)
    200      {"text": "...", "latency_ms": n}
    4xx/5xx  {"error": "one printable line"}

Nothing else is answered: another method, path, key or type is refused, as is a request past
HAIKU_RATE (default 30) a minute. The model is fixed.

The call is made by Claude Code (`claude -p`, HAIKU_CLAUDE names the program), so with the
sign-in of this container and nothing of it in here. A process takes about half a second to
start and the turns of one process share their context, so HAIKU_POOL (default 1) processes
are started ahead, each answers one request and ends, and its replacement starts at once: no
request sees another's text. They run without tools, customizations or a stored session, in
the empty directory HAIKU_DIR/empty, and Neomoon's hooks skip them (NEOMOON_ASK); the request goes in on stdin, never in the
arguments. The request's `system` leads the user turn as an <instructions> block. The model
thinks before it answers and Claude Code caps thinking and answer together (CLI_TOKENS);
an answer cut at that cap is returned as far as it got. A process that has not answered in
HAIKU_TIMEOUT (default 20) seconds is killed.

Of an answer only the text leaves; of an error only its status.

Every container of the user shares ~/claude and the uid, so any role can ask: the limits above
are what a caller gets. The log has one line per request: kind, sizes, status and
milliseconds; never a prompt or a reply.
"""

import collections
import json
import os
import subprocess
import threading
import sys
import time
import types
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parents[2]), "/opt/neomoon"]  # container/ in the repo, /opt/neomoon deployed
from unixhttp import Reject, serve  # noqa: E402

DIR = Path(os.environ.get("HAIKU_DIR") or Path(__file__).resolve().parent)
RATE = int(os.environ.get("HAIKU_RATE", "30"))
CLAUDE = os.environ.get("HAIKU_CLAUDE", "claude")
POOL = int(os.environ.get("HAIKU_POOL", "1"))
TIMEOUT = float(os.environ.get("HAIKU_TIMEOUT", "20"))  # seconds Claude Code has for one answer
CLI_TOKENS = 3000  # thinking and answer together: a widget repair takes up to 1500
CLI_SYSTEM = (
    "You answer one short request from a text editor. When the message opens with an "
    "<instructions> block, follow it exactly. Give the answer only: no preamble, no questions."
)
SPARE_AGE = 1800  # seconds a waiting process is kept before a new one replaces it
MODEL = "claude-haiku-5-5"
KINDS = ("actions", "complete", "explain")
MAX_BODY = 8192
FIELDS = {"kind", "system", "prompt"}


def validate(raw):
    """The request in the bytes RAW as (kind, system, prompt), or Reject."""
    if len(raw) > MAX_BODY:
        raise Reject(413, f"request over {MAX_BODY} bytes")
    try:
        req = json.loads(raw)
    except ValueError:  # bad JSON, or not UTF-8
        raise Reject(400, "request is not JSON") from None
    if not isinstance(req, dict):
        raise Reject(400, "request is not an object")
    if extra := sorted(set(req) - FIELDS):
        raise Reject(400, f"unknown field {extra[0]!r:.40}")
    kind, prompt, system = req.get("kind"), req.get("prompt"), req.get("system", "")
    if not isinstance(kind, str) or kind not in KINDS:
        raise Reject(400, "kind is actions, complete or explain")
    if not isinstance(prompt, str) or not prompt.strip():
        raise Reject(400, "prompt is a non-empty string")
    if not isinstance(system, str):
        raise Reject(400, "system is a string")
    return kind, system, prompt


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


class Cli:
    """Claude Code processes started ahead: each answers one request and ends."""

    def __init__(self, program, size, timeout, cwd):
        self.program, self.size, self.timeout, self.cwd = program, size, timeout, cwd
        cwd.mkdir(exist_ok=True)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("ANTHROPIC_")}
        self.env |= {"NEOMOON_ASK": "1", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": str(CLI_TOKENS)}
        self.lock = threading.Lock()
        self.spare = collections.deque()  # (process, started), oldest first
        self.renew()

    def spawn(self):
        """A new process waiting for its one request on stdin, or None."""
        argv = [self.program, "-p", "--model", MODEL, "--tools", "", "--system-prompt", CLI_SYSTEM]
        argv += ["--no-session-persistence", "--safe-mode", "--strict-mcp-config", "--disable-slash-commands"]
        argv += ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        try:
            return subprocess.Popen(
                argv, cwd=self.cwd, env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
            )
        except OSError:
            return None

    def renew(self):
        """Drop the waiting processes that ended or grew old, and start what is missing."""
        with self.lock:
            now = time.monotonic()
            for proc, born in list(self.spare):
                if proc.poll() is not None or now - born > SPARE_AGE:
                    self.spare.remove((proc, born))
                    end(proc)
            while len(self.spare) < self.size and (proc := self.spawn()):
                self.spare.append((proc, now))

    def take(self):
        """A process for one request: a waiting one when there is one, else a new one."""
        with self.lock:
            proc = None
            while self.spare and proc is None:
                proc, _ = self.spare.popleft()
                if proc.poll() is not None:
                    proc = end(proc)
        self.renew()
        return proc or self.spawn()

    def ask(self, system, prompt):
        """The model's text for PROMPT under SYSTEM, or Reject."""
        proc = self.take()
        if proc is None:
            raise Reject(503, "Claude Code cannot be started here")
        text = f"<instructions>\n{system}\n</instructions>\n\n{prompt}" if system else prompt
        turn = {"type": "user", "message": {"role": "user", "content": text}}
        late = threading.Event()
        timer = threading.Timer(self.timeout, lambda: (late.set(), proc.kill()))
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
            raise Reject(504, f"Claude Code gave no answer in {self.timeout:g} s")
        if result is None and said:
            return "".join(said)
        if result is None or result.get("is_error") or not isinstance(result.get("result"), str):
            status = result.get("api_error_status") if result else None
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


def keep(cli):
    """Every minute, have CLI replace its waiting processes that ended or grew old."""
    while True:
        time.sleep(60)
        cli.renew()


def main():
    cli = Cli(CLAUDE, POOL, TIMEOUT, DIR / "empty")
    server = types.SimpleNamespace(cli=cli, rate=Rate(RATE))

    def handle(raw, tags):
        t0 = time.monotonic()
        tags["pre"] = "- "
        kind, system, prompt = validate(raw)
        tags["pre"] = f"{kind} "
        if not server.rate.take():
            raise Reject(429, f"over {server.rate.limit} requests a minute")
        text = server.cli.ask(system, prompt)
        return {"text": text, "latency_ms": round((time.monotonic() - t0) * 1000)}

    threading.Thread(target=keep, args=(cli,), daemon=True).start()
    serve("haiku", DIR / "sock", MAX_BODY, handle)


if __name__ == "__main__":
    main()
