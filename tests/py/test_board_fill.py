"""bin/neom-board-fill: the tracker's items as cards, a board that has cards of its own stays as it is, and the switch to it."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

FILL = Path(__file__).resolve().parents[2] / "bin/neom-board-fill"
TRACKER = r"""#+title: Tracker
* launcher
** WAIT [#A] Choose a colour :later:
:PROPERTIES:
:ID: 1
:OWNER: mechanic
:END:
:LOGBOOK:
- Note taken on [2026-12-28 Mon 09:13] \\
  the second
  - a point of it
- Note taken on [2026-12-27 Sun 09:13] \\
  the first
:END:
The text.
---
*** NEXT Paint it
:PROPERTIES:
:ID: 2
:BRIEF: paint, twice
:GO: t
:END:
** DONE Old
CLOSED: [2020-01-01 Wed 10:00]
:PROPERTIES:
:ID: 3
:END:
"""


class Fill(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tracker, self.board = Path(folder.name, "tracker.org"), Path(folder.name, "backlog")

    def fill(self, text=TRACKER):
        self.tracker.write_text(text)
        return self.run_it()

    def run_it(self, *more):
        """PATH has the made up commands of a test first."""
        bin = self.tracker.parent / "bin"
        asked = [FILL, "--needs-you", "1", "--context", self.tracker.parent, *more]
        return subprocess.run(asked, env=os.environ | {"PATH": f"{bin}:{os.environ['PATH']}"}, capture_output=True, text=True)

    def command(self, name, script):
        file = self.tracker.parent / "bin" / name
        file.parent.mkdir(exist_ok=True)
        file.write_text(f"#!/bin/sh\n{script}\n")
        file.chmod(0o755)

    def cards(self):
        return sorted(str(path.relative_to(self.board)) for path in self.board.glob("*/*.md"))

    def test_an_item_keeps_what_it_has(self):
        self.assertEqual(self.fill().returncode, 0)
        self.assertEqual(
            self.cards(), ["completed/task-3 - Old.md", "tasks/task-1 - Choose-a-colour.md", "tasks/task-2 - Paint-it.md"]
        )
        one, two = (path.read_text() for path in sorted(self.board.glob("tasks/*")))
        for line in (
            'status: "Needs you"',
            'priority: "high"',
            'assignee: ["mechanic"]',
            'labels: ["repo:launcher", "later", "wait"]',
        ):
            self.assertIn(line, one.splitlines())
        self.assertIn("The text.\n- - -\n", one)  # a rule would end the card's head
        self.assertLess(one.index("the first"), one.index("the second\n- a point of it"))
        for line in (
            'parent_task_id: "TASK-1"',
            "ordinal: 1000",
            'references: ["brief:paint%2C twice"]',
            'labels: ["repo:launcher", "next", "now"]',
        ):
            self.assertIn(line, two.splitlines())

    def test_a_second_fill_follows_the_tracker_and_says_that_it_is_a_copy(self):
        self.fill()
        self.assertEqual(self.fill(TRACKER.replace("Paint it", "Paint it red")).returncode, 0)
        self.assertEqual([name for name in self.cards() if "task-2" in name], ["tasks/task-2 - Paint-it-red.md"])
        self.assertIn('project_name: "COPY of the tracker', (self.board / "config.yml").read_text())

    def test_a_board_with_cards_of_its_own_stays(self):
        (self.board / "tasks").mkdir(parents=True)
        (self.board / "config.yml").write_text('project_name: "Neomoon"\n')
        (self.board / "tasks/task-9 - Mine.md").touch()
        self.assertNotEqual(self.fill().returncode, 0)
        self.assertEqual(self.cards(), ["tasks/task-9 - Mine.md"])

    def test_the_switch_leaves_a_link_and_an_old_list_that_no_one_writes(self):
        self.command("backlog", "")
        listed = """[ $1 = list ] && echo '[{"id": 1, "state": "WAIT", "order": null}]' && exit\n"""
        shown = """echo '{"body": "%s", "notes": [{"time": "[2026-12-28 Mon 09:13]", "text": "%s"}]}'"""
        self.fill()
        # one that reads the text or a note of a card otherwise than of the list; a note may be longer there
        for body, note, said in (("b", "n", "#1 body: 'a', as a card 'b'"), ("a", "m", "#1 notes: "), ("a", "n\\n- a point", "")):
            self.command("tracker", f'{listed}[ -L "$TRACKER_FILE" ] && {shown % (body, note)} || {shown % ("a", "n")}')
            if said:
                done = self.run_it("--switch")
                self.assertIn(said, done.stderr)
                self.assertEqual((done.returncode, self.tracker.is_symlink()), (1, False))
        for _ in range(2):
            self.assertEqual(self.run_it("--switch").returncode, 0)
        history = self.tracker.with_name("tracker-history.org")
        self.assertEqual(os.readlink(self.tracker), history.name)
        self.assertEqual((history.read_text(), history.stat().st_mode & 0o777), (TRACKER, 0o444))
        self.assertIn('project_name: "Neomoon"', (self.board / "config.yml").read_text())
        (self.board / "tasks/task-9 - Mine.md").touch()
        cards = self.cards()
        for more in ((), ("--switch",)):
            self.run_it(*more)
            self.assertEqual(self.cards(), cards)
        self.assertEqual(self.run_it().returncode, 1)


if __name__ == "__main__":
    unittest.main()
