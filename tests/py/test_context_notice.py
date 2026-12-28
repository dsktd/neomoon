# First: the bus goes to a temp dir (tests/py/isolate.py).
import isolate  # noqa: F401, I001
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

HOOK = Path(__file__).resolve().parents[2] / "container" / "context-notice.sh"


class ContextNotice(unittest.TestCase):
    def test_only_the_roles_own_session_is_told_and_once(self):
        with tempfile.TemporaryDirectory() as home:
            stream = Path(home, "claude/.services/r/stream")
            stream.mkdir(parents=True)
            Path(home, ".claude").mkdir()
            Path(home, ".claude/r-session").write_text("s1\n")
            stream.joinpath("context-notice").write_text("134567\n")

            def hook(**payload):
                r = subprocess.run(
                    ["sh", str(HOOK)],
                    input=json.dumps(payload),
                    text=True,
                    env=dict(os.environ, HOME=home, CLAUDE_ROLE="r"),
                    capture_output=True,
                    check=True,
                )
                return r.stdout

            self.assertEqual(hook(session_id="s1", agent_id="a"), "")
            self.assertEqual(hook(session_id="other"), "")
            told = json.loads(hook(session_id="s1"))["hookSpecificOutput"]
            self.assertIn("134k tokens", told["additionalContext"])
            self.assertEqual(hook(session_id="s1"), "")


if __name__ == "__main__":
    unittest.main()
