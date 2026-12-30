"""Tests of container/session-view on a recorded stream: an unknown event is kept, its log is capped."""

from loadbin import load
import io
import json
import tempfile

import tmpsafe  # noqa: F401, I001
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
view = load("session_view", ROOT / "container/session-view")
FIXTURE = ROOT / "tests/fixtures/stream/events.jsonl"


class Lines:
    def __init__(self, path: Path) -> None:
        self.path = path

    def lines(self):
        yield from self.path.read_bytes().splitlines(keepends=True)


class SessionViewTest(unittest.TestCase):
    def setUp(self) -> None:
        self.dir = Path(tempfile.mkdtemp())
        self.out = io.StringIO()
        self.screen = view.Screen(
            self.out, view.Unhandled(self.dir / "unhandled.jsonl")
        )
        view.follow(Lines(FIXTURE), self.screen)
        self.text = self.out.getvalue()

    def test_keeps_the_unknown(self) -> None:
        kept = [
            json.loads(x)
            for x in (self.dir / "unhandled.jsonl").read_text().splitlines()
        ]
        self.assertEqual(["system/brand_new_thing", "unparsed"], [k["alarm"] for k in kept])
        self.assertIn("session-view", kept[0]["why"])
        self.assertEqual(2, self.screen.unhandled.count)
        self.assertIn("unhandled system/brand_new_thing (1 this view", self.text)

    def test_no_words_to_a_role_on_2_0(self) -> None:
        talker = view.Talker(self.dir)
        (self.dir / "stream.jsonl").write_text('{"type":"result","copied":[1,2]}\n')
        self.assertIn("2.0", talker.say("hi"))
        (self.dir / "stream.jsonl").write_text('{"type":"result"}\n')
        self.assertIn("not reading", talker.say("hi"))

    def test_log_is_capped(self) -> None:
        log = view.Unhandled(self.dir / "u.jsonl")
        log.CAP = 100
        for _ in range(5):
            log.keep({"type": "x", "pad": "y" * 80})
        self.assertTrue((self.dir / "u.jsonl.1").exists())
        self.assertLess((self.dir / "u.jsonl").stat().st_size, 400)


if __name__ == "__main__":
    unittest.main()
