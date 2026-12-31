"""signin broker: this container's Claude Code sign-in, the first and every later one, for Neomoon.

Neomoon's container cannot sign in (its ~/.claude is read-only and the credentials are
masked), so this runs in each role's container (the manager's as the service `signin`, another
role's from container/start.sh with SIGNIN_ROLE set) and Neomoon asks it over the Unix socket
SIGNIN_DIR/sock (sock-ROLE for another role), one JSON line each way:

    {"op": "start", "restart": b} spawn `claude auth login` under a pty (one at a time; restart
                                  kills a running one first); only this reply carries the
                                  login's nonce
    {"op": "get"}                 the current state
    {"op": "code", "nonce": "...", "code": "..."}  type the code from the browser into the login
    {"op": "cancel", "nonce": "..."}               kill the login

Every container of the user shares ~/claude and the uid, so the socket cannot tell Neomoon
from another role (SO_PEERCRED sees the same uid; a pid from another namespace is 0). The nonce
binds code and cancel to the caller that started this login: another caller can start its own,
which ends the user's (Neomoon shows it failed), but cannot type into or cancel his.

Every reply is {state, url, message, expires}: state idle, starting, open (url known, waiting
for the code), checking (code sent), ok, failed; url only a claude.ai or anthropic.com https
address; message one printable line of the CLI's output, at most 300 characters. The CLI's
output is data: only those fields leave, the code is never echoed (the pty's ECHO is off, and
any copy of it in the output is cut out), stored or logged.

SIGNIN_DIR/status.json (status-ROLE.json) holds {signed_in, expires, checked} from `claude auth
status` (loggedIn; loginExpiresAt, epoch seconds), refreshed every SIGNIN_STATUS_EVERY seconds
(every minute while there is no sign-in) and after a sign-in, for the view and the doctor. signed_in is null when claude did not say.
A sign-in where there was none leaves the file SIGNIN_SESSION/signed-in, on which start.sh starts
the role's session again: the one that runs has only said that it is not logged in.
SIGNIN_CLAUDE overrides the claude binary (tests).
SIGNIN_UNSUPPORTED is why this role cannot be signed in from here: a start answers with it.
So it is with the manager's own while 2.0's sandbox of the service haiku has it.
"""

import hmac
import json
import os
import re
import secrets
import select
import signal
import socket
import subprocess
import termios
import threading
import time
from datetime import datetime
from pathlib import Path

DIR = Path(os.environ.get("SIGNIN_DIR") or Path(__file__).resolve().parent)
ROLE = os.environ.get("SIGNIN_ROLE", "")
SUFFIX = f"-{ROLE}" if ROLE else ""
STATUS = DIR / f"status{SUFFIX}.json"
SESSION = Path(os.environ.get("SIGNIN_SESSION") or DIR.parent / (ROLE or "manager"))
CLAUDE = os.environ.get("SIGNIN_CLAUDE", "claude")
UNSUPPORTED = os.environ.get("SIGNIN_UNSUPPORTED", "")
TIMEOUT = int(os.environ.get("SIGNIN_TIMEOUT", "900"))
STATUS_EVERY = int(os.environ.get("SIGNIN_STATUS_EVERY", "1800"))

OSC = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
CSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b[@-_]")
URL = re.compile(r"https://(?:claude\.ai|[a-z.]*anthropic\.com)/[\x21-\x7e]+")
CODE = re.compile(r"\A[\x21-\x7e]{8,1024}\Z")
FAILED = re.compile(r"(?:Couldn't log in|Login failed|Error)[^\n]*")
OK = "Login successful"


def clean(raw):
    """RAW pty output as plain text: no escape sequences, no carriage returns."""
    return CSI.sub("", OSC.sub("", raw)).replace("\r", "")


def elsewhere():
    """Why a sign-in here is not the one in use, empty where it is."""
    try:
        if not ROLE and (DIR.parent / "haiku/only").read_text().strip() == "2.0":
            return "2.0's sandbox for haiku has this sign-in: `service.py haiku stop` on the host brings it back"
    except OSError:
        pass
    return UNSUPPORTED


def line(text):
    """TEXT as one printable line of at most 300 characters."""
    return "".join(c for c in text if c.isprintable()).strip()[:300]


class Login:
    """One `claude auth login` under a pty, and what it has said so far."""

    def __init__(self):
        self.lock = threading.Lock()
        self.state, self.url, self.message = "idle", "", ""
        self.proc = self.fd = None
        self.text = ""
        self.secret = None
        self.nonce = None

    def owns(self, nonce):
        return (
            bool(self.nonce)
            and isinstance(nonce, str)
            and hmac.compare_digest(nonce, self.nonce)
        )

    def reply(self):
        expires = (read_status() or {}).get("expires")
        return {
            "state": self.state,
            "url": self.url,
            "message": self.message,
            "expires": expires,
        }

    def start(self, restart=False):
        with self.lock:
            if why := elsewhere():
                self.state, self.message = "failed", why
                return self.reply()
            running = self.proc and self.proc.poll() is None
            if running and not restart:
                return self.reply()
            if running:
                self.kill(self.proc)
            master, slave = os.openpty()
            attrs = termios.tcgetattr(slave)
            attrs[3] &= ~termios.ECHO
            termios.tcsetattr(slave, termios.TCSANOW, attrs)
            env = dict(os.environ, TERM="dumb", BROWSER="true", NO_COLOR="1")
            self.proc = subprocess.Popen(
                # the subscription, said: the CLI may offer an API profile first
                [CLAUDE, "auth", "login", "--claudeai"],
                stdin=slave,
                stdout=slave,
                stderr=slave,
                env=env,
                start_new_session=True,
            )
            os.close(slave)
            self.fd, self.text, self.secret = master, "", None
            self.state, self.url, self.message = "starting", "", ""
            self.nonce = secrets.token_hex(16)
            threading.Thread(
                target=self.read, args=(self.proc, master), daemon=True
            ).start()
            return dict(self.reply(), nonce=self.nonce)

    def read(self, proc, fd):
        deadline = time.monotonic() + TIMEOUT
        while time.monotonic() < deadline:
            ready, _, _ = select.select([fd], [], [], 1)
            if not ready:
                if proc.poll() is not None:
                    break
                continue
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            with self.lock:
                self.take(chunk.decode("utf-8", "replace"))
        self.kill(proc)
        with self.lock:
            rc = proc.wait()
            if proc is not self.proc:
                os.close(fd)
                return
            if self.state not in ("ok", "failed"):
                self.state = "ok" if rc == 0 and self.secret else "failed"
                if self.state == "failed" and not self.message:
                    self.message = f"the sign-in ended (exit {rc})"
            self.secret = None
            if self.fd == fd:
                os.close(fd)
                self.fd = None
        if self.state == "ok":
            first = (read_status() or {}).get("signed_in") is False
            refresh_status()
            if first and SESSION.is_dir():
                (SESSION / "signed-in").touch()

    def take(self, raw):
        """Read RAW output: the URL, then a success or failure line."""
        self.text = (self.text + clean(raw))[-65536:]
        if self.secret:
            self.text = self.text.replace(self.secret, "[code]")
        if not self.url and (m := URL.search(self.text)):
            self.url = m.group(0)
            self.state = "open"
        if OK in self.text:
            self.state, self.message = "ok", OK
        elif self.secret and (m := FAILED.search(self.text)):
            self.state, self.message = "failed", line(m.group(0))

    def code(self, code, nonce):
        with self.lock:
            if not self.owns(nonce):
                return dict(self.reply(), error="this sign-in was started elsewhere")
            if self.state != "open" or self.fd is None:
                return dict(self.reply(), error="no sign-in waits for a code")
            if not isinstance(code, str) or not CODE.match(code.strip()):
                return dict(self.reply(), error="that does not look like a code")
            self.secret = code.strip()
            os.write(self.fd, (self.secret + "\r").encode())
            self.state, self.message = "checking", ""
            return self.reply()

    def cancel(self, nonce):
        with self.lock:
            if not self.owns(nonce):
                return dict(self.reply(), error="this sign-in was started elsewhere")
            proc = self.proc
            if proc and proc.poll() is None:
                self.state, self.message = "failed", "cancelled"
        if proc:
            self.kill(proc)
        return self.reply()

    @staticmethod
    def kill(proc):
        if proc.poll() is None:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass


def read_status():
    try:
        return json.loads(STATUS.read_text())
    except (OSError, ValueError):
        return None


def refresh_status():
    """Write STATUS from `claude auth status`: whether and until when, never the account."""
    signed_in = expires = None
    try:
        # this container's sign-in says nothing of a role that is signed in elsewhere
        if elsewhere():
            raise ValueError
        out = subprocess.run(
            [CLAUDE, "auth", "status"],
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        ).stdout
        said = json.loads(out)
        if isinstance(said.get("loggedIn"), bool):
            signed_in = said["loggedIn"]
        at = said.get("loginExpiresAt")
        if isinstance(at, str):
            expires = int(datetime.fromisoformat(at).timestamp())
    except (OSError, ValueError, AttributeError, subprocess.TimeoutExpired):
        pass
    tmp = STATUS.with_suffix(".tmp")
    tmp.write_text(
        json.dumps(
            {"signed_in": signed_in, "expires": expires, "checked": int(time.time())}
        )
    )
    tmp.replace(STATUS)


def status_loop():
    while True:
        refresh_status()
        # with no sign-in it is looked for sooner: the user may sign in at the terminal
        missing = (read_status() or {}).get("signed_in") is False
        time.sleep(min(60, STATUS_EVERY) if missing else STATUS_EVERY)


def serve(login):
    path = DIR / f"sock{SUFFIX}"
    path.unlink(missing_ok=True)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    old = os.umask(0o177)
    server.bind(str(path))
    os.umask(old)
    server.listen(4)
    while True:
        conn, _ = server.accept()
        with conn:
            conn.settimeout(5)
            try:
                data = b""
                while b"\n" not in data and len(data) < 8192:
                    part = conn.recv(4096)
                    if not part:
                        break
                    data += part
                req = json.loads(data.decode() or "{}")
                op = req.get("op")
                if op == "start":
                    answer = login.start(req.get("restart") is True)
                elif op == "get":
                    answer = login.reply()
                elif op == "code":
                    answer = login.code(req.get("code"), req.get("nonce"))
                elif op == "cancel":
                    answer = login.cancel(req.get("nonce"))
                else:
                    answer = dict(login.reply(), error="unknown op")
                del req
                conn.sendall((json.dumps(answer) + "\n").encode())
            except (OSError, ValueError, AttributeError):
                pass


def main():
    threading.Thread(target=status_loop, daemon=True).start()
    serve(Login())


if __name__ == "__main__":
    main()
