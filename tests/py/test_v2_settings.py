"""The settings file of a role on 2.0 (core/neomoon/sandbox/trial.py)."""

import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("trial", ROOT / "core/neomoon/sandbox/trial.py")
trial = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(trial)


class Settings(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        base = Path(folder.name)
        trial.settings(base, "low")
        self.made = json.loads((base / "settings.json").read_text())

    def hooks(self):
        return [(event, group, hook) for event, groups in self.made["hooks"].items() for group in groups for hook in group["hooks"]]

    def test_every_hook_runs_in_the_cage(self):
        for event, _, hook in self.hooks():
            with self.subTest(event=event, hook=hook):
                self.assertEqual(hook["type"], "command")
                self.assertNotIn("args", hook)

    def test_a_conversation_has_the_limits_of_1_0(self):
        managed = json.loads((ROOT / "managed-settings.json").read_text())
        self.assertEqual(self.made["env"], managed["env"])

    def test_a_foreground_wait_is_refused(self):
        def said(command):
            call = json.dumps({"tool_name": "Bash", "tool_input": {"command": command}})
            out = ""
            for event, group, hook in self.hooks():
                if event == "PreToolUse" and group["matcher"] == "Bash":
                    line = hook["command"].replace("/opt/neomoon/", f"{ROOT}/container/")
                    out += subprocess.run(["sh", "-c", line], input=call, capture_output=True, text=True, check=True).stdout
            return out

        self.assertIn('"deny"', said("sleep 60"))
        self.assertEqual(said("git status"), "")



class Folders(unittest.TestCase):
    def test_a_host_adds_folders_that_are_there_and_no_links(self):
        with tempfile.TemporaryDirectory() as made, mock.patch.dict(os.environ, {"HOME": made, "XDG_CONFIG_HOME": ""}):
            home = Path(made).resolve()
            os.environ["HOME"] = str(home)
            file = home / ".config/neomoon/roles/manager.json"
            file.parent.mkdir(parents=True)
            (home / "a game (x86)").mkdir()
            (home / "b").mkdir()
            (home / "link").symlink_to(home / "b")

            def declare(*folders):
                file.write_text(json.dumps({"session": {"v2": True, "folders": folders}}))
                return trial.declared("manager")

            self.assertEqual(trial.declared("mechanic"), ([], []))
            both = declare({"path": "~/a game (x86)", "mode": "rw"}, {"path": str(home / "b")})
            self.assertEqual(both, ([home / "a game (x86)"], [home / "b"]))
            for wrong in ("~/missing", "~/link", "b"):
                with self.subTest(wrong), self.assertRaises(SystemExit):
                    declare({"path": wrong})


if __name__ == "__main__":
    unittest.main()
