"""Following a session from another host, the container side: link.py joins the follower to the role's
session and passes on only what reads (docs/session-shim.md). The unit and the session are stand-ins."""

import isolate  # noqa: F401, I001
import importlib.util
import json
import os
import socket
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

LINK = Path(__file__).resolve().parents[2] / "container/services/host-commits/link.py"
spec = importlib.util.spec_from_file_location("link", LINK)
link = importlib.util.module_from_spec(spec)
spec.loader.exec_module(link)


class Sessions(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.top = Path(tmp.name)
        roles = {"manager": {"name": "Manager", "colour": [1, 2, 3]}, "mechanic": {"name": "Operator"}, "reviewer": {"name": "Reviewer"}}
        (self.top / "roles.json").write_text(json.dumps(roles))
        self.server = self.listen("mechanic/stream/shim.sock")
        self.listen("manager/stream/shim.sock")
        for p in (mock.patch.object(link, "SERVICES", self.top), mock.patch.object(link, "SOCKET", self.top / "remote-run/sock"),
                  mock.patch.dict(os.environ, ROLES_FILE=str(self.top / "roles.json"))):
            p.start()
            self.addCleanup(p.stop)

    def listen(self, name):
        (self.top / name).parent.mkdir(parents=True)
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(str(self.top / name))
        server.listen()
        server.settimeout(10)
        return server

    def follower(self, role):
        """The unit's end of a container that serves the session of ROLE, as lines."""
        unit = self.listen("remote-run/sock")
        threading.Thread(target=link.serve_session, daemon=True).start()
        conn, _ = unit.accept()
        self.addCleanup(conn.close)
        conn.settimeout(10)
        lines = conn.makefile("rb")
        self.addCleanup(lines.close)
        self.assertEqual(json.loads(lines.readline()), {"session": True, "serve": True})
        conn.sendall(json.dumps({"from": "laptop", "session": role}).encode() + b"\n")
        return conn, lines

    def test_it_reads_and_never_acts(self):
        conn, lines = self.follower("mechanic")
        own, _ = self.server.accept()
        own.settimeout(5)
        with own, own.makefile("rb") as heard:
            for op in ("hello", "say", "approve", "interrupt", "stop", "rewind", "heard", "get", "snapshot"):
                conn.sendall(json.dumps({"op": op, **({} if op in ("hello", "get", "snapshot")else {"id": f"{op}-1"})}).encode() + b"\n")
            mark = {"op": "read", "id": "r1", "block": "m1:0"}
            conn.sendall(b"no json\n[1]\n" + json.dumps(mark).encode() + b"\n")
            got = [json.loads(heard.readline()) for _ in range(4)]
            self.assertEqual(got, [{"op": "hello"}, {"op": "get"}, {"op": "snapshot"}, mark])
            told = [json.loads(lines.readline()) for _ in range(8)]
            self.assertEqual([(t["type"], t.get("ok")) for t in told], [("ack", False)] * 6 + [("error", None)] * 2)
            self.assertEqual((told[0]["id"], told[0]["error"]), ("say-1", "from another host a session is only read"))
            own.sendall(b'{"type":"snapshot"}\n')
            self.assertEqual(lines.readline(), b'{"type":"snapshot"}\n')
        self.assertEqual(lines.readline(), b"", "the follower sees the session go")

    def test_the_session_is_left_when_the_follower_goes(self):
        conn, lines = self.follower("mechanic")
        own, _ = self.server.accept()
        with own:
            own.settimeout(10)
            conn.shutdown(socket.SHUT_RDWR)
            self.assertEqual(own.recv(1), b"")

    def test_a_role_without_a_session_ends_at_once(self):
        _, lines = self.follower("reviewer")
        self.assertEqual(lines.readline(), b"")

    def test_the_roles_with_a_session_in_the_registrys_order(self):
        (self.top / "identities").mkdir()
        (self.top / "identities/agent.json").write_text('{"name": "Renamed"}')
        _, lines = self.follower("")
        self.assertEqual(json.loads(lines.readline()), {"you": "laptop", "roles": [
            {"key": "manager", "name": "Renamed", "colour": [1, 2, 3]}, {"key": "mechanic", "name": "Operator", "colour": None}]})
        self.assertEqual(lines.readline(), b"")


if __name__ == "__main__":
    unittest.main()
