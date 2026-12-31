# The haiku service: what it refuses, what leaves it, that no request sees another's text and
# that neither a prompt nor a credential gets out.
import http.client
from loadbin import load
import json
import os
import socket
import subprocess
import sys
import tempfile

import tmpsafe  # noqa: F401, I001
import threading
import time
import unittest
from pathlib import Path

SERVE = Path(__file__).resolve().parents[2] / "container/services/haiku/serve.py"
serve = load("haiku_serve", SERVE)

TOKEN = "sk-ant-oat-SECRET"

# Claude Code as the service runs it, faked: like the real one it answers every turn it reads
# with all it heard so far, so a process used twice shows. The file `mode` beside it picks what
# a turn does; `started` gets a pid per process, `seen.jsonl` a line per turn.
FAKE_CLAUDE = r"""
import json, os, sys, time
from pathlib import Path

here = Path(__file__).resolve().parent


def out(event):
    sys.stdout.write(json.dumps(event) + "\n")
    sys.stdout.flush()


def says(kind, text):
    out({"type": "assistant", "message": {"model": "m", "content": [{"type": kind, kind: text}]}})


with (here / "started").open("a") as f:
    f.write(f"{os.getpid()}\n")
heard = []
for raw in sys.stdin:
    heard.append(json.loads(raw)["message"]["content"])
    mode = (here / "mode").read_text().strip() if (here / "mode").exists() else "ok"
    seen = {"pid": os.getpid(), "argv": sys.argv[1:], "cwd": os.getcwd(), "heard": heard}
    seen["env"] = {k: v for k, v in os.environ.items() if k.startswith(("ANTHROPIC_", "CLAUDE_CODE_", "NEOMOON_"))}
    with (here / "seen.jsonl").open("a") as f:
        f.write(json.dumps(seen) + "\n")
    out({"type": "system", "subtype": "init"})
    if mode == "slow":
        time.sleep(6)
    says("thinking", "hm")
    if mode == "cut":
        says("text", "half an ans")
        out({"type": "user", "isSynthetic": True, "message": {"role": "user", "content": "Output token limit hit."}})
        time.sleep(6)
    if mode == "error":
        text = f"Invalid token {TOKEN} for: {heard[-1]}"
        out({"type": "result", "subtype": "success", "is_error": True, "api_error_status": 401, "result": text})
        continue
    answer = "heard: " + " | ".join(heard)
    says("text", answer)
    out({"type": "result", "subtype": "success", "is_error": False, "result": answer})
""".replace("{TOKEN}", TOKEN)


def fake_claude(directory):
    """Write the fake Claude Code into DIRECTORY; its path."""
    path = directory / "claude"
    path.write_text(f"#!{sys.executable}\n{FAKE_CLAUDE}")
    path.chmod(0o755)
    return path


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def until(test, seconds=5):
    """Whether TEST came true within SECONDS."""
    end = time.monotonic() + seconds
    while not test():
        if time.monotonic() > end:
            return False
        time.sleep(0.02)
    return True


class Validate(unittest.TestCase):
    def reject(self, body, status=400):
        raw = body if isinstance(body, bytes) else json.dumps(body).encode()
        with self.assertRaises(serve.Reject) as no:
            serve.validate(raw)
        self.assertEqual(no.exception.status, status)

    def test_accepts_the_three_kinds_with_defaults(self):
        for kind in ("actions", "complete", "explain"):
            self.assertEqual(serve.validate(json.dumps({"kind": kind, "prompt": "p"}).encode()), (kind, "", "p"))
        req = {"kind": "explain", "prompt": "p", "system": "s"}
        self.assertEqual(serve.validate(json.dumps(req).encode()), ("explain", "s", "p"))

    def test_refuses_everything_else(self):
        ok = {"kind": "explain", "prompt": "p"}
        self.reject(b"not json")
        self.reject(b"\xff\xfe")
        self.reject([ok])
        self.reject({"prompt": "p"})
        self.reject(ok | {"kind": "chat"})
        self.reject(ok | {"kind": ["explain"]})
        self.reject(ok | {"prompt": "  "})
        self.reject(ok | {"prompt": 3})
        self.reject(ok | {"system": ["s"]})
        self.reject(ok | {"max_tokens": 40})
        self.reject(ok | {"model": "claude-opus"})
        self.reject(ok | {"messages": []})
        self.reject(ok | {"prompt": "x" * 9000}, 413)

    def test_rate_is_a_sliding_minute(self):
        now = [0.0]
        rate = serve.Rate(2, now=lambda: now[0])
        self.assertTrue(rate.take())
        self.assertTrue(rate.take())
        self.assertFalse(rate.take())
        now[0] = 59.0
        self.assertFalse(rate.take())
        now[0] = 60.0
        self.assertTrue(rate.take())


class UnixConnection(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("haiku")
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(self.path)


class Service(unittest.TestCase):
    """The service as a process, with the Claude Code of `claude`."""

    rate = "5"
    timeout = "20"

    def claude(self):
        return "/nowhere/claude"

    def setUp(self):
        self.posts = 0
        tmp = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        env = dict(
            os.environ,
            HAIKU_DIR=str(self.dir),
            HAIKU_RATE=self.rate,
            HAIKU_TIMEOUT=self.timeout,
            HAIKU_CLAUDE=str(self.claude()),
            ANTHROPIC_API_KEY="sk-test-0123456789",
        )
        self.proc = subprocess.Popen(
            [sys.executable, "-I", str(SERVE)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
        )
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.proc.wait)
        self.addCleanup(self.proc.kill)
        self.assertTrue(until((self.dir / "sock").exists, 30), "the service did not start")

    def call(self, body, method="POST", path="/"):
        conn = UnixConnection(str(self.dir / "sock"))
        self.addCleanup(conn.close)
        raw = body if isinstance(body, bytes) else json.dumps(body).encode()
        conn.request(method, path, raw)
        resp = conn.getresponse()
        self.posts += method == "POST"
        return resp.status, resp.read().decode()

    def log(self):
        """End the service; all it logged. It logs a request after answering it, so the
        line of every POST made is read first (given up after 10 s)."""
        giving_up = threading.Timer(10, self.proc.kill)
        giving_up.start()
        lines = [self.proc.stdout.readline() for _ in range(1 + self.posts)]
        giving_up.cancel()
        self.proc.kill()
        return "".join(lines) + self.proc.stdout.read()


class WithoutClaude(Service):
    """No Claude Code here."""

    def test_says_so(self):
        status, raw = self.call({"kind": "explain", "prompt": "hello"})
        self.assertEqual((status, json.loads(raw)), (503, {"error": "Claude Code cannot be started here"}))
        self.assertEqual(oct((self.dir / "sock").stat().st_mode & 0o777), "0o600")
        self.assertNotIn("hello", self.log())


class WithClaude(Service):
    """Claude Code answers."""

    # Seconds Claude Code has for an answer. The fake one is a Python process that has to
    # start within it: at 1 s it did not on a loaded machine, and the tests below failed
    timeout = "3"

    def claude(self):
        return fake_claude(self.dir)

    def setUp(self):
        super().setUp()
        # the waiting process is up before the first request, as in a running service
        self.assertTrue(until(self.started, 30), "no Claude Code process was started")

    def mode(self, mode):
        (self.dir / "mode").write_text(mode)

    def started(self):
        path = self.dir / "started"
        return [int(pid) for pid in path.read_text().split()] if path.exists() else []

    def seen(self):
        path = self.dir / "seen.jsonl"
        return [json.loads(entry) for entry in path.read_text().splitlines()] if path.exists() else []

    def test_no_request_sees_another_requests_text(self):
        status, first = self.call({"kind": "actions", "system": "sys-a", "prompt": "alpha-secret"})
        self.assertEqual(status, 200)
        reply = json.loads(first)
        self.assertEqual(sorted(reply), ["latency_ms", "text"])
        self.assertEqual(reply["text"], "heard: <instructions>\nsys-a\n</instructions>\n\nalpha-secret")
        status, second = self.call({"kind": "explain", "prompt": "beta"})
        self.assertEqual((status, json.loads(second)["text"]), (200, "heard: beta"))
        self.assertNotIn("alpha-secret", second)
        one, two = self.seen()
        self.assertNotEqual(one["pid"], two["pid"])
        self.assertEqual([len(one["heard"]), len(two["heard"])], [1, 1])
        log = self.log()
        self.assertEqual([entry.split()[-2] for entry in log.splitlines()[1:]], ["200", "200"])
        for text in ("alpha-secret", "sys-a", "beta"):
            self.assertNotIn(text, log)

    def test_claude_gets_the_request_on_stdin_and_nothing_to_work_with(self):
        # twice: the second process was started while the first request was at hand
        for _ in range(2):
            self.assertEqual(self.call({"kind": "actions", "system": "sys-a", "prompt": "alpha-secret"})[0], 200)
        for seen in self.seen():
            self.assertFalse([arg for arg in seen["argv"] if "alpha-secret" in arg or "sys-a" in arg])
        argv = seen["argv"]
        self.assertEqual(argv[argv.index("--model") + 1], "claude-haiku-5-5")
        self.assertEqual(argv[argv.index("--tools") + 1], "")
        for flag in ("-p", "--no-session-persistence", "--safe-mode", "--strict-mcp-config"):
            self.assertIn(flag, argv)
        # its output is capped, the hooks skip it, and it is on the sign-in, not on a key
        self.assertEqual(seen["env"]["CLAUDE_CODE_MAX_OUTPUT_TOKENS"], "3000")
        self.assertEqual(seen["env"]["NEOMOON_ASK"], "1")
        self.assertFalse([name for name in seen["env"] if name.startswith("ANTHROPIC_")])
        self.assertEqual((seen["cwd"], os.listdir(seen["cwd"])), (str(self.dir / "empty"), []))

    def test_a_process_answers_once_and_another_waits(self):
        for _ in range(2):
            self.assertEqual(self.call({"kind": "explain", "prompt": "p"})[0], 200)
        used = [seen["pid"] for seen in self.seen()]
        self.assertTrue(until(lambda: len(self.started()) == 3))
        self.assertTrue(until(lambda: not any(alive(pid) for pid in used)))
        (waiting,) = set(self.started()) - set(used)
        self.assertTrue(alive(waiting))

    def test_an_answer_cut_at_the_cap_comes_as_far_as_it_got(self):
        self.mode("cut")
        t0 = time.monotonic()
        status, raw = self.call({"kind": "explain", "prompt": "p"})
        self.assertEqual((status, json.loads(raw)["text"]), (200, "half an ans"))
        # at once, not at the timeout (the fake sleeps 6 s after the cut)
        self.assertLess(time.monotonic() - t0, float(self.timeout) - 0.5)
        self.assertTrue(until(lambda: not alive(self.seen()[0]["pid"])))

    def test_an_error_leaks_no_prompt_and_no_credential(self):
        self.mode("error")
        status, raw = self.call({"kind": "explain", "system": "sys-a", "prompt": "alpha-secret"})
        self.assertEqual((status, json.loads(raw)), (502, {"error": "Claude Code gave an error 401"}))
        log = self.log()
        for text in (TOKEN, "SECRET", "alpha-secret", "sys-a", "Invalid"):
            self.assertNotIn(text, raw)
            self.assertNotIn(text, log)

    def test_a_slow_claude_is_given_up_and_killed(self):
        self.mode("slow")
        t0 = time.monotonic()
        status, raw = self.call({"kind": "explain", "prompt": "alpha-secret"})
        self.assertEqual((status, json.loads(raw)), (504, {"error": "Claude Code gave no answer in 3 s"}))
        self.assertLess(time.monotonic() - t0, 5.5)  # before the fake's 6 s were over
        self.assertTrue(until(lambda: self.seen() and not alive(self.seen()[0]["pid"])))
        self.assertNotIn("alpha-secret", self.log())

    def test_rate_cap(self):
        answers = [self.call({"kind": "explain", "prompt": "p"})[0] for _ in range(7)]
        self.assertEqual(answers, [200] * 5 + [429] * 2)
        self.assertEqual(len(self.seen()), 5)

    def test_refuses_other_requests_before_claude(self):
        self.assertEqual(self.call({"kind": "chat", "prompt": "p"})[0], 400)
        self.assertEqual(self.call({"kind": "explain", "prompt": "x" * 9000})[0], 413)
        self.assertEqual(self.call({"kind": "explain", "prompt": "p"}, path="/v1/messages")[0], 404)
        self.assertEqual(self.call(b"", method="GET")[0], 501)
        self.assertEqual(self.seen(), [])


class Pool(unittest.TestCase):
    """The waiting processes of `Cli`, in this process."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(tmp.cleanup)
        self.cli = serve.Cli(str(fake_claude(Path(tmp.name))), 2, 5, Path(tmp.name) / "empty")
        self.addCleanup(lambda: [serve.end(proc) for proc, _ in self.cli.spare])
        self.addCleanup(setattr, serve, "SPARE_AGE", serve.SPARE_AGE)

    def waiting(self):
        return [proc.pid for proc, _ in self.cli.spare]

    def test_keeps_as_many_waiting_as_asked(self):
        first = self.waiting()
        self.assertEqual(len(first), 2)
        self.assertEqual(self.cli.ask("", "p"), "heard: p")
        self.assertEqual(len(self.waiting()), 2)
        self.assertEqual(self.waiting()[0], first[1])
        self.assertNotIn(first[0], self.waiting())

    def test_a_waiting_process_that_ended_is_not_used(self):
        dead = self.cli.spare[0][0]
        dead.kill()
        dead.wait()
        self.assertEqual(self.cli.ask("", "p"), "heard: p")
        self.assertNotIn(dead.pid, self.waiting())
        self.assertEqual(len(self.waiting()), 2)

    def test_an_old_waiting_process_is_replaced(self):
        old = self.waiting()
        self.cli.renew()
        self.assertEqual(self.waiting(), old)
        serve.SPARE_AGE = -1
        self.cli.renew()
        self.assertEqual(len(self.waiting()), 2)
        self.assertFalse(set(old) & set(self.waiting()))
        self.assertFalse(any(alive(pid) for pid in old))


if __name__ == "__main__":
    unittest.main()
