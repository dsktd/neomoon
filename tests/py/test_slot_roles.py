"""Both slots run the new tree; screen.json declares the roles a slot follows and its code."""

import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

SERVICES = Path(__file__).resolve().parents[2] / "container/services"


def start_b(stub=None, slot="b"):
    """Run SLOT's copy of slot b's `run` with a stub in place of slot a's and return what that stub saw."""
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / f"claude-neomacs-{slot}").mkdir()
        (root / "claude-neomacs").mkdir()
        run = root / f"claude-neomacs-{slot}/run"
        run.write_text((SERVICES / "claude-neomacs-b/run").read_text())
        (root / "claude-neomacs/env").write_text("")
        (root / "claude-neomacs/run").write_text(stub or '# NEOMOON_SLOT_DIR\necho "slot=$NEOMOON_SLOT dir=${NEOMOON_SLOT_DIR##*/}"\n')
        p = subprocess.run(["sh", str(run)], capture_output=True, text=True, env=dict(os.environ, PATH=os.environ["PATH"]))
        return p.stdout.strip() if stub is None else p.stdout.strip() + "|" + p.stderr.strip()


def screen(tmp, **slots):
    """The shipped screen.json in TMP with the fields of SLOTS (name: fields) set, an unknown name added."""
    doc = json.loads((SERVICES.parent / "screen.json").read_text())
    for name, fields in slots.items():
        slot = next((s for s in doc["slots"] if s["name"] == name), None)
        if slot is None:
            slot = {"name": name, "id": name, "service": f"claude-neomacs-{name}", "bus": name}
            doc["slots"].append(slot)
        slot.update(fields)
    file = Path(tmp, "screen.json")
    file.write_text(json.dumps(doc))
    return str(file)


def roles(followed, **more):
    """The NM_ROLES and NEOMOON_SLOT a slot's start exports for a stable slot declared to follow FOLLOWED."""
    text = (SERVICES / "claude-neomacs/daemon.sh").read_text()
    snip = text[text.index('NM_ROLES=$(python3'):text.index("conf=${conf%/*}/emacs-next")]
    with tempfile.TemporaryDirectory() as tmp:
        env = {k: v for k, v in os.environ.items() if k not in ("NEOMOON_SLOT", "NEOMOON_SPEAKER")} | more
        env["NEOMOON_SCREEN_JSON"] = screen(tmp, stable={"roles": followed})
        p = subprocess.run(["sh", "-c", f'slot={tmp}/claude-neomacs\nconf={SERVICES.parent}/emacs\n{snip}\necho "$NM_ROLES|$NEOMOON_SLOT"'],
                           capture_output=True, text=True, env=env)
        return p.stdout.strip()


def tree_of(service, checkout=True, **declared):
    """"good", "main" (the launcher's checkout) or "image": the tree a start takes for the slot directory SERVICE."""
    text = (SERVICES / "claude-neomacs/daemon.sh").read_text()
    snip = text[text.index("# A slot with live code runs"):text.index("export NEOMOON_CONF")]
    with tempfile.TemporaryDirectory() as home:
        tmp = Path(home, ".services")
        for d in (service, "editor/good/container/emacs-next", "claude-neomacs", "../_tools/neomoon/container/emacs-next"):
            Path(tmp, d).mkdir(parents=True, exist_ok=True)
        Path(tmp, "editor/good/container/emacs-next/init.el").write_text("")
        if checkout:
            Path(home, "_tools/neomoon/container/emacs-next/init.el").write_text("")
        container = SERVICES.parent
        env = os.environ | {"NEOMOON_SCREEN_JSON": screen(home, **declared)}
        p = subprocess.run(["sh", "-c", f'slot={tmp}/{service}\nconf={container}/emacs-next\n{snip}\necho "$conf"'],
                           capture_output=True, text=True, env=env)
        return "good" if "editor/good" in p.stdout else "main" if "_tools/neomoon" in p.stdout.replace(str(container), "") else "image"


class SlotRoles(unittest.TestCase):
    def test_slot_b_runs_slot_a_run_as_b(self):
        self.assertEqual(start_b(), "slot=b dir=claude-neomacs-b")

    def test_a_host_without_a_manager_shows_the_role_in_its_place(self):
        for followed in (["manager"], ["manager", "mechanic"], ["mechanic"]):
            self.assertEqual(roles(followed, NEOMOON_SPEAKER="mechanic").split("|")[0], "mechanic")
        self.assertEqual(roles([], NEOMOON_SPEAKER="mechanic").split("|")[0], "")

    def test_an_added_slot_runs_it_under_its_own_name(self):
        self.assertEqual(start_b(slot="scratch"), "slot=scratch dir=claude-neomacs-scratch")

    def test_a_slot_declared_good_runs_the_good_checkout(self):
        self.assertEqual(tree_of("claude-neomacs"), "good")
        self.assertEqual(tree_of("claude-neomacs-b"), "main")
        self.assertEqual(tree_of("claude-neomacs-b", checkout=False), "image")
        self.assertEqual(tree_of("claude-neomacs-b", dev={"code": "good"}), "good")
        self.assertEqual(tree_of("claude-neomacs-calm", calm={"code": "good"}), "good")

    def test_the_container_of_an_added_slot_copies_the_script_and_starts_it(self):
        for before, after in ((None, "editor\n"), ("2.0\n", "2.0\n")):  # what 2.0 has stays with it
            with self.subTest(before):
                self.added_slot(before, after)

    def added_slot(self, before, after):
        with tempfile.TemporaryDirectory() as tmp:
            services = Path(tmp, "claude/.services")
            for d in ("claude-neomacs", "claude-neomacs-b"):
                (services / d).mkdir(parents=True)
            (services / "claude-neomacs/bin").write_text("")
            (services / "claude-neomacs-b/run").write_text("#!/bin/sh\n")
            (services / "claude-neomacs-b/only").write_text("editor\n")
            if before:
                (services / "claude-neomacs-scratch").mkdir()
                (services / "claude-neomacs-scratch/only").write_text(before)
            Path(tmp, "bin").mkdir()
            stub = Path(tmp, "bin/claude-services")
            stub.write_text(f'#!/bin/sh\n[ "$1" != start ] || echo "$2" >>{tmp}/started\n')
            stub.chmod(0o755)
            env = dict(os.environ, HOME=tmp, NEOMOON_SLOT="scratch", PATH=f"{tmp}/bin:{os.environ['PATH']}")
            p = subprocess.Popen(["sh", str(SERVICES.parent / "emacs-container.sh")], env=env,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                started = Path(tmp, "started")
                for _ in range(100):
                    if started.exists() and started.read_text():
                        break
                    time.sleep(0.05)
                self.assertEqual(started.read_text(), "claude-neomacs-scratch\n")
                self.assertEqual((services / "claude-neomacs-scratch/only").read_text(), after)
                self.assertTrue((services / "claude-neomacs-scratch/run").exists())
            finally:
                p.terminate()
                p.wait(timeout=10)

    def test_the_declared_roles_are_followed(self):
        self.assertEqual(roles(["manager"]), "manager|a")
        self.assertEqual(roles(["manager", "mechanic"]), "manager,mechanic|a")
        self.assertEqual(roles([]), "|a")

    def test_an_old_slot_a_run_is_refused_with_a_message(self):
        out = start_b(stub='echo started\n')
        self.assertTrue(out.startswith("|"), out)
        self.assertIn("not the shipped one", out)


if __name__ == "__main__":
    unittest.main()
