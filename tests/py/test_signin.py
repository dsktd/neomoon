# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

BROKER = Path(__file__).resolve().parents[2] / "container/services/signin/broker.py"
FAKE = r"""#!/bin/sh
here=$(dirname "$0")
if [ "$2" = status ]; then
	if [ -e "$here/out" ]; then echo '{"loggedIn":false,"loginExpiresAt":null}'; exit 1; fi
	echo '{"loggedIn":true,"loginExpiresAt":"2030-01-01T00:00:00.000Z"}'; exit 0
fi
[ "$3" = --claudeai ] || { echo "Error: not the subscription"; exit 1; }
printf 'If the browser did not open, visit:\n\033]8;;https://claude.ai/oauth/authorize?x=1\007https://claude.ai/oauth/authorize?x=1\033]8;;\007\nPaste code here if prompted > '
read code
printf '%s\n' "$code"
if [ "$code" = good-code-123 ]; then rm -f "$here/out"; echo 'Login successful.'; exit 0; fi
echo "Couldn't log in: That code wasn't accepted."; exit 1
"""


class Signin(unittest.TestCase):
    role = ""
    signed_in = True
    unsupported = ""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        fake = self.dir / "claude"
        fake.write_text(FAKE)
        fake.chmod(0o755)
        if not self.signed_in:
            (self.dir / "out").touch()
        self.session = self.dir / "session"
        self.session.mkdir()
        env = dict(
            os.environ,
            SIGNIN_DIR=str(self.dir),
            SIGNIN_CLAUDE=str(fake),
            SIGNIN_ROLE=self.role,
            SIGNIN_SESSION=str(self.session),
            SIGNIN_UNSUPPORTED=self.unsupported,
        )
        suffix = f"-{self.role}" if self.role else ""
        self.sock = self.dir / f"sock{suffix}"
        self.status = self.dir / f"status{suffix}.json"
        self.proc = subprocess.Popen([sys.executable, "-I", str(BROKER)], env=env)
        self.addCleanup(self.proc.kill)
        for _ in range(100):
            if self.sock.exists() and self.status.exists():
                break
            time.sleep(0.05)

    def ask(self, **req):
        with socket.socket(socket.AF_UNIX) as s:
            s.connect(str(self.sock))
            s.sendall((json.dumps(req) + "\n").encode())
            return json.loads(s.makefile().readline())

    def wait(self, state):
        for _ in range(100):
            r = self.ask(op="get")
            if r["state"] == state:
                return r
            time.sleep(0.05)
        self.fail(r)

    def test_url_then_success_and_expiry(self):
        nonce = self.ask(op="start")["nonce"]
        r = self.wait("open")
        self.assertNotIn("nonce", r)
        self.assertEqual(r["url"], "https://claude.ai/oauth/authorize?x=1")
        self.assertEqual(r["expires"], 1893456000)
        self.ask(op="code", code="good-code-123", nonce=nonce)
        self.assertEqual(self.wait("ok")["message"], "Login successful")
        time.sleep(0.3)
        self.assertFalse((self.session / "signed-in").exists(), "a renewal restarts it")

    def test_failure_line_never_carries_the_code(self):
        nonce = self.ask(op="start")["nonce"]
        self.wait("open")
        self.ask(op="code", code="bogus-code-456", nonce=nonce)
        r = self.wait("failed")
        self.assertTrue(r["message"].startswith("Couldn't log in"))
        self.assertNotIn("bogus", json.dumps(r))

    def test_only_the_starter_types_or_cancels(self):
        nonce = self.ask(op="start")["nonce"]
        self.wait("open")
        self.assertNotIn("nonce", self.ask(op="start"))
        self.assertIn(
            "error", self.ask(op="code", code="good-code-123", nonce="x" * 32)
        )
        self.assertIn("error", self.ask(op="code", code="good-code-123"))
        self.assertIn("error", self.ask(op="cancel"))
        self.assertEqual(self.ask(op="get")["state"], "open")
        fresh = self.ask(op="start", restart=True)["nonce"]
        self.assertNotEqual(fresh, nonce)
        self.wait("open")
        self.assertIn("error", self.ask(op="code", code="good-code-123", nonce=nonce))
        self.ask(op="code", code="good-code-123", nonce=fresh)
        self.wait("ok")

    def test_code_without_login_is_refused(self):
        self.assertIn("error", self.ask(op="code", code="good-code-123"))


class FirstSignin(Signin):
    """Another role's, on a machine where it has never signed in."""

    role = "mechanic"
    signed_in = False
    # the renewal's cases are the class above
    test_url_then_success_and_expiry = None
    test_failure_line_never_carries_the_code = None
    test_only_the_starter_types_or_cancels = None
    test_code_without_login_is_refused = None

    def test_first_sign_in_is_said_and_starts_the_session_again(self):
        self.assertIs(json.loads(self.status.read_text())["signed_in"], False)
        nonce = self.ask(op="start")["nonce"]
        self.wait("open")
        self.assertFalse((self.session / "signed-in").exists())
        self.ask(op="code", code="good-code-123", nonce=nonce)
        self.wait("ok")
        for _ in range(100):
            if (self.session / "signed-in").exists():
                break
            time.sleep(0.05)
        self.assertTrue((self.session / "signed-in").exists())
        said = json.loads(self.status.read_text())
        self.assertEqual((said["signed_in"], said["expires"]), (True, 1893456000))


class Unsupported(unittest.TestCase):
    """A role that 2.0 runs: no login, and the reason why."""

    role, signed_in, unsupported = "mechanic", True, "not from here yet"
    setUp, ask = Signin.setUp, Signin.ask

    def test_a_start_says_why(self):
        r = self.ask(op="start")
        self.assertEqual((r["state"], r["message"]), ("failed", self.unsupported))
        self.assertIsNone(json.loads(self.status.read_text())["signed_in"])


class LentToHaiku(unittest.TestCase):
    """The manager's, while the sandbox of haiku has it: no reason to sign in."""

    role, signed_in, unsupported = "", False, ""
    ask = Signin.ask

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.only = Path(tmp.name) / "haiku/only"
        self.only.parent.mkdir()
        self.only.write_text("2.0\n")
        with mock.patch.object(tempfile, "tempdir", tmp.name):
            Signin.setUp(self)

    def test_it_is_not_missing_and_a_start_says_where_it_is(self):
        self.assertIsNone(json.loads(self.status.read_text())["signed_in"])
        r = self.ask(op="start")
        self.assertEqual(r["state"], "failed")
        self.assertIn("service.py haiku stop", r["message"])
        self.only.unlink()
        self.assertIn("nonce", self.ask(op="start"))


if __name__ == "__main__":
    unittest.main()
