"""Both slots run the new tree; the file `roles` names the roles a slot follows (a `next` file becomes it)."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SERVICES = Path(__file__).resolve().parents[2] / "container/services"


def start_b(stub=None):
    """Run slot b's `run` with a stub in place of slot a's and return what that stub saw."""
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "claude-neomacs-b").mkdir()
        (root / "claude-neomacs").mkdir()
        run = root / "claude-neomacs-b/run"
        run.write_text((SERVICES / "claude-neomacs-b/run").read_text())
        (root / "claude-neomacs/env").write_text("")
        (root / "claude-neomacs/run").write_text(stub or '# NEOMOON_SLOT_DIR\necho "slot=$NEOMOON_SLOT dir=${NEOMOON_SLOT_DIR##*/}"\n')
        (root / "claude-neomacs-b/settings.eld").write_text("")
        p = subprocess.run(["sh", str(run)], capture_output=True, text=True, env=dict(os.environ, PATH=os.environ["PATH"]))
        return p.stdout.strip() if stub is None else p.stdout.strip() + "|" + p.stderr.strip()


def roles(files):
    """The NM_ROLES and NEOMOON_SLOT slot a's run exports for a slot directory holding FILES (name: text)."""
    text = (SERVICES / "claude-neomacs/run").read_text()
    snip = text[text.index("[ -e \"$slot/roles\" ]"):text.index("conf=${conf%/*}/emacs-next")]
    with tempfile.TemporaryDirectory() as tmp:
        for name, body in files.items():
            Path(tmp, name).write_text(body)
        env = {k: v for k, v in os.environ.items() if k != "NEOMOON_SLOT"}
        p = subprocess.run(["sh", "-c", f'slot={tmp}\n{snip}\necho "$NM_ROLES|$NEOMOON_SLOT|$(ls {tmp} | tr "\\n" " ")"'],
                           capture_output=True, text=True, env=env)
        return p.stdout.strip()


class SlotRoles(unittest.TestCase):
    def test_slot_b_runs_slot_a_run_as_b(self):
        self.assertEqual(start_b(), "slot=b dir=claude-neomacs-b")

    def test_without_the_file_the_slot_follows_the_manager(self):
        self.assertEqual(roles({}), "manager|a|")

    def test_the_file_names_the_roles(self):
        self.assertEqual(roles({"roles": "manager,mechanic\n"}), "manager,mechanic|a|roles")

    def test_an_empty_file_follows_no_role(self):
        self.assertEqual(roles({"roles": "\n"}), "|a|roles")

    def test_a_next_file_becomes_roles(self):
        self.assertEqual(roles({"next": "test\n"}), "test|a|roles")

    def test_slot_a_always_runs_the_new_tree(self):
        text = (SERVICES / "claude-neomacs/run").read_text()
        self.assertIn('-l "$conf/init.el"', text)
        self.assertNotIn('[ -e "$slot/next" ]', text)

    def test_an_old_slot_a_run_is_refused_with_a_message(self):
        out = start_b(stub='echo started\n')
        self.assertTrue(out.startswith("|"), out)
        self.assertIn("not the shipped one", out)


if __name__ == "__main__":
    unittest.main()
