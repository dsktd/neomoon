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

    def test_claudes_own_file_tools_cannot_forge_a_turn_or_change_its_settings(self):
        with tempfile.TemporaryDirectory() as folder:
            trial.settings(Path(folder))
            plain = json.loads((Path(folder) / "settings.json").read_text())
        for made in (self.made, plain):
            denied = made["permissions"]["deny"]
            # claude heeds a path in a rule for Edit alone, for Write and NotebookEdit too
            for path in ("**/*.json*", "plugins/**"):
                self.assertIn(f"Edit(//home/role/.claude/{path})", denied)
            # the sign-in, also under the names it has while claude replaces it; the memory stays readable
            self.assertIn("Read(//home/role/.claude/.*)", denied)
            state = ("Edit(//home/role/.claude", "Read(//home/role/.claude/.*)")
            self.assertFalse([rule for rule in denied if not rule.startswith(state)])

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

            self.assertEqual(trial.declared("mechanic"), ([], [], []))
            both = declare({"path": "~/a game (x86)", "mode": "rw"}, {"path": str(home / "b"), "tools": True})
            self.assertEqual(both, ([home / "a game (x86)"], [home / "b"], [home / "b"]))
            for wrong in ("~/missing", "~/link", "b"):
                with self.subTest(wrong), self.assertRaises(SystemExit):
                    declare({"path": wrong})


class Custom(unittest.TestCase):
    """A role that only this host has: what its manifest gives is in its sandbox, and nothing else of ~/claude."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        env = mock.patch.dict(os.environ, {"HOME": str(self.home), "XDG_CONFIG_HOME": ""})
        env.start()
        self.addCleanup(env.stop)
        self.claude = self.home / "claude"
        for box in ("user", "manager", "tester"):
            (self.claude / ".services/bus" / box).mkdir(parents=True)
            (self.claude / ".services/bus" / box / "inbox.jsonl").touch()
        for name in (".build/wow-addons/config", ".services/usage-db", "other"):
            (self.claude / name).mkdir(parents=True)
        (self.claude / ".services/usage-db/env").touch()
        (self.home / "bench").mkdir()
        self.base = self.home / "base"
        (self.base / "home").mkdir(parents=True)
        # the module takes its folders from HOME when it is loaded
        self.trial = importlib.util.module_from_spec(SPEC)
        SPEC.loader.exec_module(self.trial)

    def declare(self, key="tester", **manifest):
        file = self.home / ".config/neomoon/roles" / f"{key}.json"
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(json.dumps(manifest))
        return self.trial.customs()

    def made(self, **manifest):
        return self.declare(container=True, **manifest)["tester"](self.base)

    def inside(self, made):
        """The host's folders in the sandbox, but for the launcher's and those made for the role."""
        own = (str(self.base), str(ROOT))
        return [{m for m in made[mode] if not m.startswith(own)} for mode in ("rw", "ro")]

    def test_only_a_session_container_of_the_host_itself(self):
        self.declare("looks", name="Looks")
        self.declare("fetcher", seat={"kind": "box"})
        self.declare("side", seat={"kind": "pane", "in": "manager"})
        self.declare("mechanic", container=True)
        self.assertEqual(list(self.declare(seat={"kind": "container"})), ["tester"])

    def test_it_has_its_workspace_its_box_and_what_is_declared(self):
        bench = str(self.home / "bench")
        made = self.made(session={"model": "sonnet", "folders": [{"path": "~/bench", "tools": True}]})
        box = f"{self.claude}/.services/bus/tester"
        self.assertEqual(self.inside(made), [{f"{self.claude}/tester", box}, {bench, f"{box}/user", f"{box}/user-state"}])
        self.assertEqual(made["model"], "sonnet")
        self.assertIn(bench, made["path"])

    def test_a_role_that_writes_the_boards_folder_has_its_command(self):
        context = self.claude / "context"
        context.mkdir()
        for mode, env in (("ro", None), ("rw", str(context))):
            made = self.made(session={"folders": [{"path": str(context), "mode": mode}]})
            self.assertEqual(made["env"].get("BACKLOG_CWD"), env)

    def host(self, **config):
        file = self.home / ".config/claude/config.json"
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(json.dumps(config))

    def moved(self):
        """What a role that Neomoon ships has beside its folders."""
        none = {"rw": [], "ro": [], "fixed": [], "masks": [], "texts": [], "env": {}}
        return self.trial.moved("mechanic", self.base, **none)

    def test_a_worktree_that_a_role_does_not_see_keeps_its_entry(self):
        clone, seen, unseen = (self.home / name for name in ("clone.git", "seen", "unseen"))
        env = os.environ | self.moved()["env"] | self.trial.author("t", "t@t.invalid")

        def git(*args):
            subprocess.run(["git", *map(str, args)], env=env, check=True, capture_output=True)

        git("init", "-q", "--bare", "-b", "main", clone)
        git("-C", clone, "worktree", "add", "-q", "--orphan", "-b", "main", seen)
        git("-C", seen, "commit", "-q", "--allow-empty", "-m", "one")
        git("-C", seen, "worktree", "add", "-q", "--detach", "--no-checkout", unseen)
        unseen.rename(self.home / "elsewhere")
        git("-C", seen, "maintenance", "run", "--auto")  # as after a commit
        self.assertTrue((clone / "worktrees/unseen").is_dir())

    def test_a_shipped_role_reaches_the_ports_of_the_hosts_services_alone(self):
        with mock.patch.dict(os.environ):
            os.environ.pop("NEOMOON_CONFIG", None)
            self.assertNotIn("host_ports", self.moved())
            relay = [{"host": 8081, "container": 8081, "from": "host"}]
            self.host(ports=relay)
            self.assertNotIn("host_ports", self.moved())
            self.host(ports=relay, host_services={"tool": {"unit": "tool.target", "port": 9001}, "quiet": {"unit": "quiet.service"}})
            self.assertEqual(self.moved()["host_ports"], [9001])

    def test_it_reaches_only_a_service_of_the_host_that_it_names(self):
        with mock.patch.dict(os.environ):
            os.environ.pop("NEOMOON_CONFIG", None)
            self.host(host_services={"tool": {"unit": "tool.target", "port": 9001}, "other": {"unit": "o", "port": 9002}})
            self.assertNotIn("host_ports", self.made())
            self.assertEqual(self.made(session={"host_services": ["tool"]})["host_ports"], [9001])
            self.assertFalse([n for n in self.trial.NOTES if "host_services" in n])
            with self.assertRaises(SystemExit):
                self.made(session={"host_services": ["missing"]})

    def test_the_users_words_stay_read_only_in_a_declared_box(self):
        bus = self.claude / ".services/bus"
        made = self.made(session={"folders": [{"path": str(bus / "manager"), "mode": "rw"}]})
        self.assertIn(str(bus / "manager"), made["rw"])
        self.assertIn(str(bus / "manager/user"), made["ro"])

    def test_the_settings_of_a_repository_in_a_declared_folder_stay_read_only(self):
        top = self.home / "bench"
        git = top / "project/.git"
        subprocess.run(["git", "init", "-q", str(git.parent)], check=True)
        made = self.made(session={"folders": [{"path": str(top), "mode": "rw"}]})
        self.assertLessEqual({str(git / "hooks"), str(git / "config")}, set(made["ro"]))
        self.assertLessEqual({str(top), str(git.parent), str(git)}, set(made["rw"]))  # mounts, which cannot be renamed away

    def test_no_role_that_sees_the_bus_reaches_the_editor(self):
        calls = self.claude / ".services/bus/editor/rpc"
        self.assertIn(f"{self.base}/empty:{calls}", self.moved()["ro"])
        self.assertTrue(calls.is_dir())  # an editor that starts later makes its socket in there

    def test_a_workdir_that_others_use_is_not_its_workspace(self):
        for wide in ("@root", "@root/.services", "@root/_tools/neomoon", "@root/x/../other", "/etc"):
            with self.subTest(wide):
                rw, _ = self.inside(self.made(session={"workdir": wide}))
                self.assertEqual(rw, {f"{self.claude}/tester", f"{self.claude}/.services/bus/tester"})
                self.assertTrue([n for n in self.trial.NOTES if "session.workdir" in n])
        self.assertIn(f"{self.claude}/other", self.made(session={"workdir": "@root/other"})["rw"])

    def test_what_2_0_does_not_have_is_named(self):
        self.made(access={"notify": True, "gh": False}, session={"permission_mode": "plan"}, wake={"watch": [{}]})
        said = "\n".join(self.trial.NOTES)
        for name in ("access.notify", "session.permission_mode", "wake.watch"):
            self.assertIn(name, said)
        self.assertNotIn("access.gh", said)

    def test_its_prompt_has_its_identity_and_first_prompt(self):
        made = self.made(identity="You test things.", session={"first_prompt": "Read the plan."})
        text = "".join(Path(p).read_text() for p in made["prompt"])
        for part in ("You test things.", "Read the plan.", "# Playbook"):
            self.assertIn(part, text)
        self.assertNotIn("{{", (self.base / "where.md").read_text())


if __name__ == "__main__":
    unittest.main()
