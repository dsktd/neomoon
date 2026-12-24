"""The Emacs MCP server: JSON arguments travel as JSON text, the caller is the server's."""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import loadbin
import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
SERVER = os.path.join(
    HERE, "..", "..", "container", "channels", "neomoon", "servers", "emacs.py"
)


def load():
    module = loadbin.load("emacs_server", SERVER)
    return module


class ToolWords(unittest.TestCase):
    def setUp(self):
        self.server = load()
        args = [{"key": "id", "type": "string"}, {"key": "ops", "type": "json"}]
        self.tool = self.server.Tool(
            {"name": "stage patch", "doc": "", "args": args, "caller": True}
        )

    def test_json_and_caller(self):
        words = self.tool.words(
            {"id": "roll", "ops": [{"path": "/s/current", "set": 1}]}
        )
        self.assertEqual(words[:4], ["stage", "patch", "id", "roll"])
        self.assertEqual(words[5], '[{"path": "/s/current", "set": 1}]')
        self.assertEqual(words[-2:], ["caller", self.server.ROLE])

    def test_caller_not_given(self):
        with self.assertRaises(ValueError):
            self.tool.words({"id": "roll", "caller": "cal"})

    def test_json_schema_untyped(self):
        self.assertNotIn(
            "type", self.tool.described()["inputSchema"]["properties"]["ops"]
        )


class Fallback(unittest.TestCase):
    """A neomoond that says "not serving" does not take the tools down: the call goes to the
    primary daemon's socket and the fallback is logged."""

    def setUp(self):
        self.server = load()
        self.tmp = tempfile.mkdtemp(prefix="neom-emacs-fb-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        # An agent session sets these; they send emacs.py to a dev slot instead of the socket.
        env = {k: v for k, v in os.environ.items() if k not in (
            "CLAUDE_CODE_CHILD_SESSION", "NEOMOON_EMACS_TARGET", "NEOMOON_EMACS_SLOT")}
        patch = mock.patch.dict(os.environ, env, clear=True)
        patch.start()
        self.addCleanup(patch.stop)
        home = os.environ["HOME"]
        socket_dir = os.path.join(home, "claude/.services/claude-neomacs")
        os.makedirs(socket_dir, exist_ok=True)
        open(os.path.join(socket_dir, "socket"), "w").close()
        self.log = os.path.join(os.environ["NEOMOON_BUS_DIR"], "editor/rpc/fallback.jsonl")
        if os.path.exists(self.log):
            os.remove(self.log)

    def fake(self, name, body):
        path = os.path.join(self.tmp, name)
        with open(path, "w") as f:
            f.write("#!/bin/sh\n" + body)
        os.chmod(path, 0o755)

    def run_call(self, neomoond, client):
        self.fake("neomoond", neomoond)
        self.fake("emacsclient", client)
        old = os.environ["PATH"]
        os.environ["PATH"] = self.tmp + os.pathsep + old
        os.environ["NEOMOON_EVAL_WRAPPER"] = os.path.join(self.tmp, "none")
        self.addCleanup(os.environ.__setitem__, "PATH", old)
        self.addCleanup(os.environ.pop, "NEOMOON_EVAL_WRAPPER", None)
        return self.server.Daemon().call(["stage", "list"])

    def test_not_serving_falls_back_to_the_socket(self):
        ok, body = self.run_call(
            'echo "neomoond rpc: neomacs not serving: no socket" >&2; exit 75\n',
            'echo "$@" > "$0.args"; printf \'"ok\\\\nhello"\\n\'\n',
        )
        self.assertEqual((ok, body), (True, "hello"))
        args = open(os.path.join(self.tmp, "emacsclient.args")).read().split()
        self.assertEqual(args[:2], ["-s", os.path.join(
            os.environ["HOME"], "claude/.services/claude-neomacs/socket")])
        self.assertIn("(neomoon-rpc)", args)
        self.assertEqual(args[-2:], ["stage", "list"])
        with open(self.log) as f:
            note = json.loads(f.readline())
        self.assertEqual(note["client"], "emacs-mcp")
        self.assertIn("not serving", note["why"])

    def test_other_failures_do_not_fall_back(self):
        ok, body = self.run_call(
            'echo "err: bad call" >&2; exit 1\n', "exit 99\n"
        )
        self.assertEqual((ok, body), (False, "err: bad call"))
        self.assertFalse(os.path.exists(self.log))


class Slots(unittest.TestCase):
    """A slot's name, or its older word, names the daemon a call goes to."""

    def setUp(self):
        self.server = load()
        self.services = tempfile.mkdtemp(prefix="neomoon-emacs-slot-")
        self.addCleanup(shutil.rmtree, self.services, True)
        for name in ("claude-neomacs", "claude-neomacs-b", "editor"):
            os.makedirs(os.path.join(self.services, name))
        os.symlink("../claude-neomacs", os.path.join(self.services, "editor", "active"))
        os.symlink("../claude-neomacs-b", os.path.join(self.services, "editor", "dev"))

    def test_slot_b_is_dev_while_a_is_active(self):
        self.assertEqual(self.server.slot_target("a", self.services), "live")
        self.assertEqual(self.server.slot_target("b", self.services), "dev")

    def test_slots_swap_with_the_use_links(self):
        for link, to in (("active", "claude-neomacs-b"), ("dev", "claude-neomacs")):
            path = os.path.join(self.services, "editor", link)
            os.remove(path)
            os.symlink("../" + to, path)
        self.assertEqual(self.server.slot_target("b", self.services), "live")

    def test_a_third_slot_by_name(self):
        with open(os.path.join(self.services, "editor", "slots.json"), "w") as f:
            f.write('[{"name": "scratch", "code": "live"}]')
        self.assertEqual(self.server.slot_target("scratch", self.services), "scratch")
        self.assertEqual(self.server.slot_target("stable", self.services), "live")
        self.assertIsNone(self.server.slot_target("nope", self.services))

    def test_the_slot_dev_is_not_taken_for_the_development_slot(self):
        link = os.path.join(self.services, "editor", "dev")
        os.remove(link)
        os.symlink("../claude-neomacs-scratch", link)
        self.assertEqual(self.server.slot_target("dev", self.services), "b")

    def test_every_tool_takes_a_slot(self):
        tool = self.server.Tool({"name": "live reload", "doc": "", "args": []})
        with mock.patch.dict(os.environ, {"HOME": self.services}):
            self.assertEqual(tool.described()["inputSchema"]["properties"]["neomacs_slot"]["enum"], ["stable", "dev", "a", "b"])
        self.assertNotIn("neomacs_slot", tool.words({"neomacs_slot": "b"}))


if __name__ == "__main__":
    unittest.main()
