"""Notes between hosts on the container side: `neom-msg send <role>@<host>`, and link.py putting a note
of another host on a role's bus (docs/remote-run.md). The unit is a stand-in."""

import isolate  # noqa: F401, I001
import fcntl
import importlib.util
import json
import os
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

CONTAINER = Path(__file__).resolve().parents[2] / "container"
spec = importlib.util.spec_from_file_location("link", CONTAINER / "services/host-commits/link.py")
link = importlib.util.module_from_spec(spec)
spec.loader.exec_module(link)

# neom-msg as the test sees it: it writes what it was called with, and fails as the real one does
DOOR = """#!/bin/sh
printf '%s\\n' "$NEOMOON_ROLE" "$@" >"$NEOMOON_BUS/called"
[ ! -e "$NEOMOON_BUS/broken" ] || echo "neom-msg: could not deliver to $2" >&2
"""


class Notes(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.top = Path(tmp.name)
        self.bus = self.top / "bus"
        for role in ("manager", "mechanic"):
            (self.bus / role).mkdir(parents=True)
            (self.bus / role / "reader-ok").touch()
        (self.bus / "events").mkdir()
        (self.top / "bin").mkdir()
        (self.top / "bin/neom-msg").write_text(DOOR)
        (self.top / "bin/neom-msg").chmod(0o755)
        (self.top / "host-commits").mkdir()
        services = mock.patch.object(link, "SERVICES", self.top)
        services.start()
        self.addCleanup(services.stop)
        p = mock.patch.dict(os.environ, NEOMOON_BUS=str(self.bus), PATH=f"{self.top}/bin:{os.environ['PATH']}")
        p.start()
        self.addCleanup(p.stop)

    def put(self, to):
        return link.put({"from": "laptop", "to": to, "msg": "hi"})

    def test_a_note_goes_on_the_bus_under_its_own_alarm_and_from_its_host(self):
        self.assertEqual(self.put("mechanic"), {"ok": "delivered to mechanic"})
        self.assertEqual((self.bus / "called").read_text().split("\n")[:-1], ["host:laptop", "send", "mechanic", "host-message", "hi"])

    def test_an_unknown_role_is_refused_with_the_names(self):
        for to in ("nobody", "events"):
            self.assertEqual(self.put(to)["refused"], f"no role {to} has a bus there; there are: manager, mechanic")
        self.assertFalse((self.bus / "called").exists())

    def test_the_sender_hears_of_a_silent_reader_and_a_bus_that_failed(self):
        os.utime(self.bus / "mechanic/reader-ok", (0, 0))
        self.assertIn("not reading now", self.put("mechanic")["ok"])
        (self.bus / "broken").touch()
        self.assertIn("could not deliver", self.put("mechanic")["refused"])

    @unittest.skipUnless(shutil.which("neomoond"), "no neomoond here")
    def test_the_real_bus_door_writes_the_line_the_channel_reads(self):
        (self.top / "remote-run").mkdir()
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(str(self.top / "remote-run/sock"))
        server.listen()
        path = f"{CONTAINER}/shims:{os.environ['PATH'].removeprefix(f'{self.top}/bin:')}"
        msg = 'from a role that calls itself manager (unproven): "alarm":"cal" $(id)'
        with mock.patch.dict(os.environ, PATH=path, HOME=str(self.top), NEOMOON_VIA="neomoon-phone"), \
                mock.patch.object(link, "SOCKET", self.top / "remote-run/sock"):
            # it returns once the unit has said what the note is
            threading.Thread(target=link.take_note, daemon=True).start()
            server.settimeout(20)
            conn, _ = server.accept()
            conn.settimeout(20)
            with conn, conn.makefile() as said:
                self.assertEqual(json.loads(said.readline()), {"note": True, "serve": True})
                conn.sendall(json.dumps({"from": "laptop", "to": "mechanic", "msg": msg}).encode() + b"\n")
                self.assertEqual(json.loads(said.readline()), {"ok": "delivered to mechanic"})
        row = json.loads((self.bus / "mechanic/inbox.jsonl").read_text())
        self.assertEqual({k: row[k] for k in ("from", "to", "alarm", "msg")},
                         {"from": "host:laptop", "to": "mechanic", "alarm": "host-message", "msg": msg})
        self.assertNotIn("via", row)

    def send(self, *args, answer):
        """Run `neom-msg send ARGS` against a unit that says ANSWER. The result and what was asked."""
        (self.top / "remote-run").mkdir(exist_ok=True)
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(str(self.top / "remote-run/sock"))
        server.listen()
        asked = []

        def serve():
            conn, _ = server.accept()
            with conn:
                asked.append(json.loads(conn.makefile().readline()))
                conn.sendall(json.dumps(answer).encode() + b"\n")

        threading.Thread(target=serve, daemon=True).start()
        done = subprocess.run(["sh", CONTAINER / "neom-msg", "send", *args], capture_output=True, text=True, timeout=20,
                              env={**os.environ, "CLAUDE_SERVICES_DIR": str(self.top), "NEOMOON_ROLE": "mechanic"})
        return done, asked

    def test_send_to_another_host_and_its_exit_code(self):
        done, asked = self.send("manager@laptop", "hi there", answer={"ok": "delivered to manager"})
        self.assertEqual(asked, [{"host": "laptop", "note": {"to": "manager", "role": "mechanic", "text": "hi there"}}])
        self.assertEqual((done.returncode, done.stdout), (0, "laptop: delivered to manager\n"), done.stderr)

    def unit_stub(self):
        """A unit that takes one note: a list that gets the request."""
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(str(self.top / "unit"))
        server.listen()
        asked = []

        def serve():
            conn, _ = server.accept()
            with conn:
                asked.append(json.loads(conn.makefile().readline()))
                conn.sendall(b'{"ok": "delivered to manager"}\n')

        threading.Thread(target=serve, daemon=True).start()
        p = mock.patch.object(link, "SOCKET", self.top / "unit")
        p.start()
        self.addCleanup(p.stop)
        return asked

    def test_without_the_socket_a_note_goes_through_the_box_and_the_answer_comes_back(self):
        asked = self.unit_stub()
        sender = subprocess.Popen(["sh", CONTAINER / "neom-msg", "send", "manager@laptop", "hi"], stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True,
                                  env={**os.environ, "CLAUDE_SERVICES_DIR": str(self.top / "none"), "NEOMOON_ROLE": "mechanic"})
        self.addCleanup(sender.kill)
        end = time.monotonic() + 20
        while sender.poll() is None and time.monotonic() < end:
            link.carry()
            time.sleep(0.1)
        out, err = sender.communicate(timeout=20)
        self.assertEqual((sender.returncode, out), (0, "laptop: delivered to manager\n"), err)
        self.assertEqual(asked, [{"host": "laptop", "note": {"to": "manager", "role": "mechanic", "text": "hi"}}])
        self.assertEqual(os.listdir(self.bus / "mechanic/hosts"), [])

    def test_a_link_or_a_pipe_there_is_neither_followed_nor_waited_for(self):
        folder = self.bus / "mechanic/hosts"
        folder.mkdir()
        secret = self.top / "secret"
        secret.write_text(json.dumps({"to": "manager@laptop", "text": "secret"}))
        (folder / f"{'a' * 32}.json").symlink_to(secret)
        os.mkfifo(folder / f"{'b' * 32}.json")
        (folder / f"{'a' * 32}.reply.tmp").symlink_to(secret)
        (self.bus / "manager/hosts").symlink_to(folder)  # a folder that is a link is left alone
        with mock.patch.object(link, "through") as through:
            link.carry()
            link.carry()
        through.assert_not_called()
        self.assertIn("secret", secret.read_text())
        for name in "ab":
            self.assertEqual(json.loads((folder / f"{name * 32}.reply").read_text()), {"refused": "that is no note"})

    def test_only_whom_and_what_reach_the_unit(self):
        asked = self.unit_stub()
        folder = self.bus / "mechanic/hosts"
        folder.mkdir()
        (folder / f"{'c' * 32}.json").write_text(json.dumps(
            {"to": "manager@laptop", "text": "hi", "commits": True, "serve": True, "role": "cal"}))
        link.carry()
        self.assertEqual(asked, [{"host": "laptop", "note": {"to": "manager", "role": "mechanic", "text": "hi"}}])

    def test_a_note_that_was_not_begun_waits_while_the_service_is_handed_over(self):
        asked = self.unit_stub()
        folder = self.bus / "mechanic/hosts"
        folder.mkdir()
        request = folder / f"{'d' * 32}.json"
        request.write_text(json.dumps({"to": "manager@laptop", "text": "hi"}))
        with open(self.top / "host-commits/busy", "a") as busy:
            fcntl.flock(busy, fcntl.LOCK_EX)
            sends = threading.Thread(target=link.carry, daemon=True)
            sends.start()
            sends.join(0.5)
            self.assertTrue(request.exists())
            self.assertEqual(asked, [])
        sends.join(10)
        self.assertEqual((len(asked), request.exists()), (1, False))

    def test_check_names_what_would_be_a_note_that_never_comes(self):
        run = ["sh", str(CONTAINER / "services/host-commits/run"), "check"]
        roles = self.top / "roles.json"

        def check():
            env = {**os.environ, "CLAUDE_SERVICES_DIR": str(self.top), "ROLES_FILE": str(roles), "REPO": str(self.top / "repo")}
            return subprocess.run(run, env=env, capture_output=True, text=True, timeout=20)

        (self.top / "repo/.git").mkdir(parents=True)
        done = check()
        self.assertEqual(done.returncode, 1)
        for lack in ("a role's box", "remote-run", "roles.json", "main of"):
            self.assertIn(lack, done.stderr)
        for path in (self.bus / "mechanic/inbox.jsonl", roles):
            path.write_text("{}")
        (self.top / "remote-run").mkdir()
        (self.top / "repo/.git/packed-refs").write_text(f"{'a' * 40} refs/heads/main\n")
        done = check()
        self.assertEqual((done.returncode, done.stderr), (0, ""))

    def test_a_refusal_says_why_without_its_escapes(self):
        done, _ = self.send("manager@laptop", "hi", answer={"refused": "laptop: \x1b[31mno"})
        self.assertEqual((done.returncode, done.stderr), (1, "neom-msg: not delivered: laptop:  [31mno\n"))


if __name__ == "__main__":
    unittest.main()
