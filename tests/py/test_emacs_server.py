"""The Emacs MCP server: JSON arguments travel as JSON text, the caller is the server's."""

# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import loadbin
import os
import shutil
import subprocess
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


class Call(unittest.TestCase):
    """A call is one `neomoond rpc call`: a slot travels as its id, a refusal comes back as said."""

    def setUp(self):
        self.server = load()
        self.services = tempfile.mkdtemp(prefix="neomoon-emacs-slot-")
        self.addCleanup(shutil.rmtree, self.services, True)
        env = {k: v for k, v in os.environ.items() if k not in ("NEOMOON_EMACS_TARGET", "NEOMOON_EMACS_SLOT")}
        for patch in (mock.patch.dict(os.environ, env, clear=True),
                      mock.patch.object(self.server, "services_dir", lambda: self.services)):
            patch.start()
            self.addCleanup(patch.stop)

    def call(self, slot=None, code=0, err=b""):
        done = subprocess.CompletedProcess([], code, b"hello\n", err)
        with mock.patch.object(self.server.subprocess, "run", return_value=done) as run:
            answer = self.server.Daemon().call(["stage", "list"], slot)
        return answer, run

    def test_no_slot_leaves_the_target_to_rpc_call(self):
        answer, run = self.call()
        self.assertEqual(answer, (True, "hello"))
        self.assertEqual(run.call_args.args[0], ["neomoond", "rpc", "call", "stage", "list"])
        self.assertNotIn("NEOMOON_EMACS_TARGET", run.call_args.kwargs["env"])

    def test_a_slot_travels_as_its_id(self):
        for slot, target in (("stable", "a"), ("dev", "b"), ("b", "b")):
            _, run = self.call(slot)
            self.assertEqual(run.call_args.kwargs["env"]["NEOMOON_EMACS_TARGET"], target, slot)

    def test_an_unknown_slot_sends_nothing(self):
        for slot in ("nope", "live"):
            (ok, body), run = self.call(slot)
            self.assertFalse(ok)
            self.assertTrue(body.startswith(f"refused: no slot {slot}"), body)
            run.assert_not_called()

    def test_a_refusal_is_passed_on(self):
        answer, _ = self.call("dev", 1, b"refused: dev call blocked; nothing sent\n")
        self.assertEqual(answer, (False, "refused: dev call blocked; nothing sent"))

    def test_every_tool_takes_a_slot(self):
        tool = self.server.Tool({"name": "live reload", "doc": "", "args": []})
        self.assertEqual(tool.described()["inputSchema"]["properties"]["neomacs_slot"]["enum"], ["stable", "dev", "a", "b"])
        self.assertNotIn("neomacs_slot", tool.words({"neomacs_slot": "b"}))


if __name__ == "__main__":
    unittest.main()
