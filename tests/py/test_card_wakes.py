"""A change on the board wakes the agent it concerns: cards that Backlog.md wrote, read by `tracker`, to the line on the bus.

It wants this tree's own `backlog`, `tracker` and `neomoond`, and runs with them as `nix build .#checks.x86_64-linux.card-wakes`.
"""

import isolate
from loadbin import load
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
TOOLS = os.environ.get("CARD_WAKES_TOOLS")
NOW = 1_800_000_000
g = load("governor", ROOT / "container/services/budget-governor/governor.py")


@unittest.skipUnless(TOOLS, "needs CARD_WAKES_TOOLS, the bin folders of this tree's programs")
class CardWakes(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        top = Path(folder.name)
        self.services, context, self.now = top / "services", top / "context", NOW
        (context / "backlog").mkdir(parents=True)
        shutil.copyfile(ROOT / "container/board.yml", context / "backlog/config.yml")
        (context / "tracker.org").symlink_to("tracker-history.org")
        names = Path(isolate.HOME, "claude/.services/identities/roles.json")
        names.parent.mkdir(parents=True, exist_ok=True)
        names.write_text('{"manager": {"name": "Tali"}, "mechanic": {"name": "Bolt"}}')
        for role in ("manager", "mechanic"):
            (self.services / "bus" / role).mkdir(parents=True)
            (self.services / role).mkdir()
            (self.services / role / "heartbeat").touch()
        (self.services / "governor").mkdir()
        env = {
            "PATH": f"{TOOLS}:{os.environ['PATH']}",
            "BACKLOG_CWD": str(context),
            "TRACKER_FILE": str(context / "tracker.org"),
            "NEOMOON_BUS": str(self.services / "bus"),
            "NEOMOON_MSG": str(ROOT / "container/neom-msg"),
            "NEOMOOND": "neomoond",
        }
        for patch in (
            mock.patch.dict(os.environ, env),
            mock.patch.object(g, "SERVICES", self.services),
            mock.patch.object(g, "DIR", self.services / "governor"),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def board(self, *words, by=None):
        """`backlog task WORDS` in the session of the role BY, or as the page does it: for the user, with no name."""
        env = {k: v for k, v in os.environ.items() if k not in ("NEOMOON_ROLE", "CLAUDE_ROLE")}
        env |= {"NEOMOON_ROLE": by} if by else {}
        done = subprocess.run(["backlog", "task", *words], env=env, capture_output=True, text=True, check=False)
        if again := re.search("--take-over ([0-9a-f]+)", done.stderr):
            return self.board(*words, "--take-over", again[1], by=by)
        self.assertEqual(done.returncode, 0, done.stderr)

    def told(self, after=60):
        """What a look AFTER seconds later wrote on the bus: the cards by role."""
        boxes = {role: self.services / "bus" / role / "inbox.jsonl" for role in ("manager", "mechanic")}
        before = {role: len(box.read_text().splitlines()) if box.exists() else 0 for role, box in boxes.items()}
        self.now += after
        g.card_check(self.now)
        lines = {
            role: box.read_text().splitlines()[before[role] :] if box.exists() else [] for role, box in boxes.items()
        }
        for new in lines.values():
            self.assertLessEqual(len(new), 1, "one message for all changes")
        found = {role: json.loads(new[0]) for role, new in lines.items() if new}
        self.assertEqual({line["alarm"] for line in found.values()} - {"board"}, set())
        return {role: line["msg"] for role, line in found.items()}

    def test_a_change_wakes_whom_it_concerns_once(self):
        self.board("create", "old", "-a", "Tali")
        self.board("create", "older")
        self.assertEqual(self.told(), {}, "the first look")

        # the three, by the user; the second look has nothing
        self.board("edit", "1", "-a", "Bolt")
        self.board("create", "SECRET", "-l", "repo:neomoon")
        self.board("create", "no project")
        self.assertEqual(
            self.told(),
            {
                "mechanic": "card 1: given to you; card 3: new, to triage; read each with backlog task <number> --plain",
                "manager": "card 4: new, to triage; read it with backlog task 4 --plain",
            },
        )
        self.assertEqual(self.told(), {})
        self.board("ask", "1", "Which?", "--author", "@Tali", by="manager")
        self.board("ask", "1", "And this?", by="mechanic")
        self.assertEqual(self.told(), {})
        self.board("answer", "1", "1", "that")
        self.assertEqual(self.told(), {"manager": "card 1: answered; read it with backlog task 1 --plain"})
        self.board("answer", "1", "2", "this")
        self.assertEqual(self.told(), {"mechanic": "card 1: answered; read it with backlog task 1 --plain"})

        # what an agent does itself, and what it gives to another
        self.board("create", "mine", "-a", "Bolt", "-l", "repo:neomoon", by="mechanic")
        self.board("edit", "3", "-a", "Bolt", "-s", "Running", by="mechanic")
        self.board("edit", "4", "-a", "@Tali", by="manager")
        self.board("edit", "4", "-s", "Running", by="manager")
        self.assertEqual(self.told(), {})
        self.board("edit", "4", "-a", "Bolt", by="manager")
        self.assertEqual(self.told(), {"mechanic": "card 4: given to you; read it with backlog task 4 --plain"})
        self.board("edit", "4", "-a", "Somebody")  # no role: a person, or a path
        self.board("edit", "1", "-a", "../manager")
        self.assertEqual(self.told(), {})

    def test_cards_that_get_a_project_wake_no_one_and_are_told_by_their_whole_id(self):
        for name in ("one", "two"):
            self.board("create", name, "-a", "Tali")
        self.told()
        context = Path(os.environ["BACKLOG_CWD"])
        config = (context / "backlog/config.yml").read_text()
        for name, prefix in (("neomoon", "task"), ("wow", "wow")):
            (context / name / "backlog/tasks").mkdir(parents=True)
            (context / name / "backlog/config.yml").write_text(
                config.replace('"task"', f'"{prefix}"').replace('"Neomoon"', f'"{name}"')
            )
        (context / "backlog/config.yml").write_text(config + 'projects: ["./neomoon", "./wow"]\n')
        for file in (context / "backlog/tasks").iterdir():
            prefix, name = ("wow", "wow") if "two" in file.name else ("task", "neomoon")
            text = file.read_text().replace("TASK-", f"{prefix.upper()}-")
            (context / name / "backlog/tasks" / file.name.replace("task-", f"{prefix}-")).write_text(text)
            file.unlink()
        self.assertEqual(self.told(), {})
        self.assertEqual({str(c["id"]) for c in g.listed("list")}, {"1", "WOW-2"})

        # `tracker` finds the project of a card, and that of a new one
        def tracker(*words):
            return subprocess.run(["tracker", *words], capture_output=True, text=True, check=True).stdout.strip()

        self.assertEqual(tracker("set", "wow-2", "owner", "mechanic"), "WOW-2")
        self.assertEqual(tracker("add", "repo", "wow", "title", "three", "parent", "WOW-2"), "WOW-3")
        self.assertEqual(tracker("add", "repo", "other", "title", "four"), "2")
        self.assertEqual(
            self.told(),
            {
                "mechanic": "card WOW-2: given to you; read it with backlog task WOW-2 --plain",
                "manager": "card 2: new, to triage; card WOW-3: new, to triage; read each with backlog task <number> --plain",
            },
        )

    def test_what_waits_is_told_once_and_not_without_end(self):
        self.board("create", "one")
        self.told()
        # the service was down, and the role is off: one message once it is back, without what no longer holds
        beat = self.services / "manager/heartbeat"
        os.utime(beat, (1, 1))
        self.board("edit", "1", "-a", "Tali")
        self.board("create", "two")
        self.board("create", "three")
        self.assertEqual(self.told(), {})
        self.board("edit", "3", "-a", "Bolt")
        self.assertEqual(list(self.told()), ["mechanic"])
        beat.touch()
        text = "card 1: given to you; card 2: new, to triage; read each with backlog task <number> --plain"
        self.assertEqual(self.told(), {"manager": text})

        # a card that flips forever, looked at each minute of a day
        card = {"id": 9, "state": "TODO", "repo": "", "questions": []}
        owners = iter(["manager", None] * 720)
        with mock.patch.object(g, "listed", lambda *_: [{**card, "owner": next(owners)}]):
            self.assertEqual(sum(len(self.told()) for _ in range(1440)), g.CARD_DAY)


if __name__ == "__main__":
    unittest.main()
