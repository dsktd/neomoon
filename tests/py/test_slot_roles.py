"""Both slots run the new tree; the file `roles` names the roles a slot follows (a `next` file becomes it)."""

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
        (root / f"claude-neomacs-{slot}/settings.eld").write_text("")
        p = subprocess.run(["sh", str(run)], capture_output=True, text=True, env=dict(os.environ, PATH=os.environ["PATH"]))
        return p.stdout.strip() if stub is None else p.stdout.strip() + "|" + p.stderr.strip()


def roles(files, **more):
    """The NM_ROLES and NEOMOON_SLOT slot a's run exports for a slot directory holding FILES (name: text)."""
    text = (SERVICES / "claude-neomacs/run").read_text()
    snip = text[text.index("[ -e \"$slot/roles\" ]"):text.index("conf=${conf%/*}/emacs-next")]
    with tempfile.TemporaryDirectory() as tmp:
        for name, body in files.items():
            Path(tmp, name).write_text(body)
        env = {k: v for k, v in os.environ.items() if k not in ("NEOMOON_SLOT", "NEOMOON_SPEAKER")} | more
        p = subprocess.run(["sh", "-c", f'slot={tmp}\n{snip}\necho "$NM_ROLES|$NEOMOON_SLOT|$(ls {tmp} | tr "\\n" " ")"'],
                           capture_output=True, text=True, env=env)
        return p.stdout.strip()


def tree_of(service, marker=False, published="[]", checkout=True):
    """"good", "main" (the launcher's checkout) or "image": the tree slot a's run takes for the slot directory SERVICE."""
    text = (SERVICES / "claude-neomacs/run").read_text()
    snip = text[text.index("# A slot with live code runs"):text.index("export NEOMOON_SITE_LISP")]
    with tempfile.TemporaryDirectory() as home:
        tmp = Path(home, ".services")
        for d in (service, "editor/good/container/emacs-next", "claude-neomacs", "../_tools/neomoon/container/emacs-next"):
            Path(tmp, d).mkdir(parents=True, exist_ok=True)
        Path(tmp, "editor/good/container/emacs-next/init.el").write_text("")
        if checkout:
            Path(home, "_tools/neomoon/container/emacs-next/init.el").write_text("")
        Path(tmp, "editor/slots.json").write_text(published)
        if marker:
            Path(tmp, service, "stable").write_text("")
        container = SERVICES.parent
        p = subprocess.run(["sh", "-c", f'slot={tmp}/{service}\nhere={tmp}/claude-neomacs\nconf={container}/emacs-next\n{snip}\necho "$conf"'],
                           capture_output=True, text=True)
        return "good" if "editor/good" in p.stdout else "main" if "_tools/neomoon" in p.stdout.replace(str(container), "") else "image"


class SlotRoles(unittest.TestCase):
    def test_slot_b_runs_slot_a_run_as_b(self):
        self.assertEqual(start_b(), "slot=b dir=claude-neomacs-b")

    def test_a_host_without_a_manager_shows_the_role_in_its_place(self):
        for files in ({}, {"roles": "manager\n"}, {"roles": "manager,mechanic\n"}, {"roles": "mechanic\n"}):
            self.assertEqual(roles(files, NEOMOON_SPEAKER="mechanic").split("|")[0], "mechanic")
        self.assertEqual(roles({"roles": "manager,mechanic\n"}).split("|")[0], "manager,mechanic")
        self.assertEqual(roles({"roles": "\n"}, NEOMOON_SPEAKER="mechanic").split("|")[0], "")

    def test_an_added_slot_runs_it_under_its_own_name(self):
        self.assertEqual(start_b(slot="scratch"), "slot=scratch dir=claude-neomacs-scratch")

    def test_a_promoted_slot_runs_the_good_checkout(self):
        self.assertEqual(tree_of("claude-neomacs"), "good")
        self.assertEqual(tree_of("claude-neomacs-b"), "main")
        self.assertEqual(tree_of("claude-neomacs-b", checkout=False), "image")
        self.assertEqual(tree_of("claude-neomacs-b", marker=True), "good")
        self.assertEqual(tree_of("claude-neomacs-calm", published='[{"name": "calm", "code": "promoted"}]'), "good")

    def test_the_container_of_an_added_slot_copies_the_script_and_starts_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            services = Path(tmp, "claude/.services")
            for d in ("claude-neomacs", "claude-neomacs-b"):
                (services / d).mkdir(parents=True)
            (services / "claude-neomacs/bin").write_text("")
            (services / "claude-neomacs-b/run").write_text("#!/bin/sh\n")
            (services / "claude-neomacs-b/only").write_text("editor\n")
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
                self.assertEqual((services / "claude-neomacs-scratch/only").read_text(), "editor\n")
                self.assertTrue((services / "claude-neomacs-scratch/run").exists())
            finally:
                p.terminate()
                p.wait(timeout=10)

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
