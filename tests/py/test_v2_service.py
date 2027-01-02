"""A service that 2.0 runs instead of the manager's container (core/neomoon/sandbox/service.py, service.sh): one copy of it
runs, whatever its files say. systemd, podman and the sandbox are scripts here; service.sh and claude-services are the real ones.
"""

import isolate  # noqa: I001
import contextlib
import errno
import hashlib
import http.server
import importlib.util
import io
import json
import os
import select
import shutil
import signal
import socket
import socketserver
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

from test_services_refresh import SH, SV

ROOT = Path(__file__).resolve().parents[2]
SANDBOX = ROOT / "core/neomoon/sandbox"
SPEC = importlib.util.spec_from_file_location("service", SANDBOX / "service.py")
service = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(service)
RUN = """#!/bin/sh
[ "${1:-}" != check ] || exec [ ! -e broken -a ! -e "$W/$(cat "$W/role.json" 2>/dev/null)-is-bad" ]
echo $$ >>runs
exec sleep 60
"""
# `start <state> <name> <spec> --new <new>` and `stop <state> <name>`, as 2.0's program with its keeper off
NEOMOON = """#!/bin/sh
echo "neomoon $1" >>"$W/calls"
case $1 in
start) [ ! -e "$W/refused" ] || exit 1
	"$0" stop; [ ! -e "$6" ] || mv "$6" "$4"
	setsid sh "$SERVICE" "$W/svc/$NAME" "$W/svc/$NAME/run" >"$W/unit.log" 2>&1 & echo $! >"$W/unit" ;;
stop) p=$(cat "$W/unit" 2>/dev/null) || exit 1; rm "$W/unit"; kill -- "-$p" 2>/dev/null
	while kill -0 -- "-$p" 2>/dev/null; do sleep 0.05; done ;;
esac
"""
PODMAN = """#!/bin/sh
echo "podman $*" >>"$W/calls"
[ ! -e "$W/unknown" ] || exit 125
[ "$1" != ps ] || { [ -e "$W/down" ] || echo "$BOX"; exit 0; }
[ ! -e "$W/stuck" ] || [ "$4" = start ] || exit 1
[ "$4" != start ] || exec touch "$W/scan/$NAME/up"
shift 3; exec sh "$CS" "$@"
"""


class Handover(unittest.TestCase):
    name, box, side, run_text = "demo", "claude-manager", None, RUN

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        w = self.w = Path(tmp.name).resolve()
        self.own = w / "svc" / self.name
        scan = w / "scan" / self.name / "supervise"
        for folder in (w / "bin", self.own, scan):
            folder.mkdir(parents=True)
        os.mkfifo(scan / "ok")
        for path, text in {
            w / "bin/podman": PODMAN,
            w / "neomoon": NEOMOON,
            w / "bin/sv": SV,
            w / "bin/runsvdir": "#!/bin/sh\n",
            w / "bin/chpst": "#!/bin/sh\n",
            self.own / "run": self.run_text,
        }.items():
            path.write_text(text)
            path.chmod(0o755)
        env = {
            **{"W": str(w), "CS": str(SH), "SERVICE": str(SANDBOX / "service.sh"), "SVLOG": str(w / "sv.log")},
            **{"CLAUDE_SERVICES_DIR": str(w / "svc"), "CLAUDE_SERVICES_SCAN": str(w / "scan"), "CLAUDE_SERVICES_TASKS": ""},
            **{"PATH": f"{w}/bin:{os.environ['PATH']}", "CLAUDE_ROLE": self.side or "manager"},
            **{"NAME": self.name, "BOX": self.box},
        }
        for patch in (
            mock.patch.dict(os.environ, env),
            mock.patch.object(service, "SERVICES", w / "svc"),
            mock.patch.object(service, "program", lambda: w / "neomoon"),
            mock.patch.object(service, "spec", lambda *_: w / "role.json.new"),
            mock.patch.object(service, "PATIENCE", 5),
        ):
            patch.start()
            self.addCleanup(patch.stop)
        self.addCleanup(subprocess.run, [str(w / "neomoon"), "stop"], check=False)
        # the container's copy runs
        (w / "scan" / self.name / "up").touch()
        (self.own / "pid").write_text("1234567\n")
        if self.side:
            (self.own / "only").write_text(f"{self.side}\n")

    def started_in_container(self):
        done = subprocess.run(["sh", str(SH), "start", self.name], capture_output=True, text=True, timeout=30, check=False)
        return done.returncode == 0

    def text(self, name):
        path = self.own / name
        return path.read_text().strip() if path.exists() else None

    def in_container(self):
        return (self.w / "scan" / self.name / "up").exists()

    def in_2_0(self):
        return self.text("pid") == "2.0"

    def calls(self):
        return (self.w / "calls").read_text().splitlines()

    def test_there_and_back(self):
        (self.own / "only.new").symlink_to(self.w / "none")
        service.main(self.name)
        self.assertFalse((self.w / "none").exists())
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (False, True, "2.0"))
        # it was known to start before the old copy was stopped
        self.assertLess(
            self.calls().index("neomoon start"), self.calls().index(f"podman exec {self.box} claude-services stop {self.name}")
        )
        # a start of the container's copy is refused, by the file and, were that gone, by the lock
        self.assertFalse(self.started_in_container())
        (self.own / "only").unlink()
        self.assertFalse(self.started_in_container())
        self.assertFalse(self.in_container())
        service.main(self.name, "stop")
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, self.side))

    def test_a_second_start_is_a_restart(self):
        service.main(self.name)
        (self.w / "calls").unlink()
        service.main(self.name)
        self.assertTrue(self.in_2_0())
        self.assertNotIn("claude-services", " ".join(self.calls()))

    def test_a_restart_that_fails_goes_back_to_the_copy_before(self):
        role, new = self.w / "role.json", self.w / "role.json.new"
        old = json.dumps({"env": {}})
        service.main(self.name)
        role.write_text(old)
        new.write_text("new")
        (self.w / "new-is-bad").touch()
        with self.assertRaises(SystemExit) as end, contextlib.redirect_stderr(io.StringIO()) as err:
            service.main(self.name)
        self.assertEqual(end.exception.code, 1)
        self.assertIn("back to the copy before", err.getvalue())
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (False, True, "2.0"))
        self.assertEqual(role.read_text(), old)
        # and to the container when that one cannot work any more either
        new.write_text("new")
        (self.own / "broken").touch()
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()) as err:
            service.main(self.name)
        self.assertIn("back to the container", err.getvalue())
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, self.side))

    def test_one_that_cannot_start_leaves_the_old_copy_alone(self):
        for why in ("refused", f"svc/{self.name}/broken"):
            with self.subTest(why):
                (self.w / why).touch()
                with self.assertRaises(SystemExit):
                    service.main(self.name)
                (self.w / why).unlink()
                self.assertEqual((self.in_container(), self.text("pid"), self.text("only")), (True, "1234567", self.side))
                self.assertFalse((self.own / "runs").exists())

    def test_an_old_copy_that_does_not_stop_keeps_the_service(self):
        for why in ("stuck", "unknown"):  # podman's failure is no container that is down
            with self.subTest(why):
                (self.w / why).touch()
                with self.assertRaises(SystemExit):
                    service.main(self.name)
                (self.w / why).unlink()
                self.assertEqual((self.in_container(), self.text("pid"), self.text("only")), (True, "1234567", self.side))
                self.assertFalse((self.own / "runs").exists())

    def test_the_container_may_be_down(self):
        (self.w / "down").touch()
        service.main(self.name)  # its pid file is what the container left behind
        self.assertTrue(self.in_2_0())
        service.main(self.name, "stop")
        self.assertEqual(self.text("only"), self.side)

    def test_2_0_starts_nothing_that_is_not_its_own(self):
        def started():
            args = ["sh", str(SANDBOX / "service.sh"), str(self.own), str(self.own / "run")]
            return subprocess.run(args, capture_output=True, text=True, timeout=30, check=False)

        (self.own / "pid").unlink()
        self.assertIn(f"names {self.side or "the manager's container"}", started().stderr)
        (self.own / "only").write_text("2.0\n")
        (self.own / "pid").write_text("1234567\n")
        self.assertIn("container's copy runs", started().stderr)
        self.assertFalse((self.own / "runs").exists())

    def test_its_end_is_in_the_log_as_the_containers_is(self):
        (self.own / "run").write_text('[ "${1:-}" != check ] || exit 0\necho Traceback; exit 3\n')
        (self.own / "pid").unlink()
        (self.own / "only").write_text("2.0\n")
        # any role can put links here: nothing is written through one
        other = self.w / "other"
        other.write_text("SECRET\n")
        (self.w / "empty").touch()  # what `pid` names is read, and must not look like the container's copy
        for name, target in (("ready", other), ("pid", self.w / "empty"), ("log", other)):
            (self.own / name).symlink_to(target)
        args = ["sh", str(SANDBOX / "service.sh"), str(self.own), str(self.own / "run")]
        ran = r"claude-services: starting \S+\nTraceback\nclaude-services: exit 3 \S+"
        self.assertEqual(subprocess.run(args, timeout=30, check=False).returncode, 3)
        self.assertRegex(self.text("log"), f"^{ran}$")
        self.assertIsNone(self.text("pid"))
        # what a run left behind: the log goes on in the same file, and a full one is cut there
        kept = (self.own / "log").stat().st_ino
        self.assertEqual(subprocess.run(args, timeout=30, check=False).returncode, 3)
        self.assertRegex(self.text("log"), f"^{ran}\n{ran}$")
        (self.own / "log").write_bytes(b"x" * 8388609)
        self.assertEqual(subprocess.run(args, timeout=30, check=False).returncode, 3)
        self.assertRegex(self.text("log"), f"^{ran}$")
        self.assertEqual((self.own / "log").stat().st_ino, kept)
        # the lock's file is not replaced, and none is made at the end of a link
        (self.own / "turn").unlink()
        (self.own / "turn").symlink_to(self.w / "none")
        self.assertNotEqual(subprocess.run(args, capture_output=True, timeout=30, check=False).returncode, 3)
        self.assertEqual((other.read_text(), (self.w / "empty").read_text()), ("SECRET\n", ""))
        self.assertFalse((self.w / "none").exists())


DAEMON = """
import os, socket, sys, time
own, mode = sys.argv[1:]
up = f"{os.environ['W']}/scan/{os.environ['NAME']}/up"
if os.path.exists(up) and not os.path.exists(os.environ["W"] + "/down"):
    open(f"{os.environ['W']}/both", "w")
if mode == "dies":
    sys.exit("no display")
s = socket.socket(socket.AF_UNIX)
if os.path.lexists(own + "/socket"):
    os.remove(own + "/socket")
s.bind(own + "/socket")
s.listen()
while mode != "hangs":
    c, _ = s.accept()
    c.recv(100)
    c.sendall(b"-print t")
    c.close()
time.sleep(60)
"""


class SlotHandover(Handover):
    """The same for an editor slot, which has a container of its own and whose daemon has to answer."""

    name, box, side = "claude-neomacs-b", "claude-emacs-b", "editor"
    run_text = RUN.replace("exec sleep 60", 'exec python3 "$W/daemon.py" "$PWD" "$(cat mode 2>/dev/null || echo serves)"')

    def setUp(self):
        super().setUp()
        (self.w / "daemon.py").write_text(DAEMON)
        slot = {"name": "dev", "id": "b", "service": self.name, "container": self.box}
        for name, value in {"SLOTS": {self.name: slot}, "ANSWER": 3}.items():
            patch = mock.patch.object(service, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    def tearDown(self):
        self.assertFalse((self.w / "both").exists(), "two copies ran")

    def said(self, *args):
        out, err, code = io.StringIO(), io.StringIO(), 0
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                service.main(self.name, *args)
            except SystemExit as end:
                code = end.code
        return code, out.getvalue(), err.getvalue()

    def answers(self):
        return service.start_watch.answers(str(self.own / "socket"), service.start_watch.ASK, 1)

    def test_it_is_handed_over_once_its_daemon_answers(self):
        code, out, _ = self.said()
        self.assertEqual((code, self.answers()), (0, True))
        self.assertIn("frames of the editor dev close", out)
        code, out, _ = self.said("stop")
        self.assertEqual((code, self.answers()), (0, False))
        self.assertIn("frames of the editor dev close", out)

    def test_a_daemon_that_hangs_or_dies_gives_the_slot_back(self):
        for mode, why in (("hangs", "does not answer on its socket"), ("dies", "no display")):
            with self.subTest(mode):
                (self.own / "mode").write_text(mode)
                code, _, err = self.said()
                self.assertEqual(code, 1)
                self.assertIn(why, err)
                self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, "editor"))
                self.assertFalse(self.answers())

    def test_an_interrupt_while_it_waits_gives_the_slot_back(self):
        (self.own / "mode").write_text("hangs")
        with mock.patch.object(service.start_watch, "answers", side_effect=KeyboardInterrupt):
            code, _, err = self.said()
        self.assertEqual((code, self.in_container(), self.text("only")), (1, True, "editor"))
        self.assertIn("interrupted", err)

    def test_one_that_dies_at_a_restart_gives_it_back_too(self):
        self.said()
        (self.own / "mode").write_text("dies")
        code, _, err = self.said()
        self.assertEqual((code, self.in_container(), self.text("only")), (1, True, "editor"))
        self.assertIn("no display", err)

    def test_a_start_of_the_containers_leaves_it_with_2_0(self):
        bundled = self.w / "bundled" / self.name
        bundled.mkdir(parents=True)
        shutil.copy(self.own / "run", bundled / "run")
        (bundled / "only").write_text("editor\n")
        (self.own / ".from-wrapper").touch()
        self.said()
        env = {**os.environ, "CLAUDE_SERVICES_BUNDLED": str(bundled.parent)}
        subprocess.run(["sh", str(SH), "install-bundled"], env=env, capture_output=True, timeout=30, check=False)
        self.assertEqual(self.text("only"), "2.0")
        self.assertFalse(self.started_in_container())
        self.assertTrue(self.answers())

    def test_a_container_that_is_down_is_told_of(self):
        (self.w / "down").touch()
        self.said()
        code, out, _ = self.said("stop")
        self.assertEqual((code, self.text("only")), (0, "editor"))
        self.assertIn("neom start dev", out)


class Row(unittest.TestCase):
    """A host with a manager in 2.0, to make a service's folders for."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = self.home = Path(tmp.name).resolve()
        self.claude, self.v2, self.base = home / "claude", home / "v2", home / "v2/services/errwatch"
        self.svc = self.claude / ".services"
        for folder in (
            "claude/.services/errwatch",
            "claude/.services/mechanic",
            "claude/.bare",
            "v2/manager/home/.claude/projects",
        ):
            (home / folder).mkdir(parents=True)
        self.base.mkdir(parents=True)
        (self.v2 / "manager/role.json").touch()
        for name in ("status", "proxy"):
            (self.svc / name).mkdir()
            (self.svc / name / "run").touch(0o755)
        (self.svc / "old-status").symlink_to("status")
        (self.svc / "proxy/users").write_text("a secret")
        clone = self.claude / ".bare/neomoon.git"
        checkout = self.claude / "_tools/neomoon"
        subprocess.run(["git", "init", "-q", "--bare", str(clone)], check=True)
        checkout.mkdir(parents=True)
        (clone / "worktrees/neomoon").mkdir(parents=True)
        (checkout / ".git").write_text(f"gitdir: {clone}/worktrees/neomoon\n")
        self.old = home / "containers"
        patch = mock.patch.object(service.trial, "HOST_CONFIG", home / "host.json")
        patch.start()
        self.addCleanup(patch.stop)
        places = {"SERVICES": self.svc, "CLAUDE": self.claude, "V2": self.v2, "CONTAINERS": self.old}
        for where in (service, service.trial):
            for key, value in places.items():
                patch = mock.patch.object(where, key, value)
                patch.start()
                self.addCleanup(patch.stop)

    def inside(self, made, *command, **env):
        """Run `command` in the row's mounts, as core/neomoon/src/sandbox.rs lays them."""
        role = self.home / "role"
        role.mkdir(exist_ok=True)
        if not (role / "claude").is_symlink():
            (role / "claude").symlink_to(self.claude)
        args = ["bwrap", "--unshare-user", "--uid", "1000", "--gid", "100", "--die-with-parent", "--tmpfs", "/"]
        args += [] if made.get("network", True) else ["--unshare-net"]
        for top in sorted(Path("/").iterdir()):
            if top.is_symlink():
                args += ["--symlink", os.readlink(top), str(top)]
            elif top.name not in ("dev", "proc", "tmp", "mnt", "opt", "home", "root"):
                args += ["--ro-bind", str(top), str(top)]
        args += ["--bind", "/proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--bind", str(role), str(role)]
        mounts = [(flag, entry) for flag, key in (("--ro-bind", "ro"), ("--bind", "rw")) for entry in made[key]]
        for flag, entry in sorted(mounts, key=lambda m: Path(m[1].split(":")[-1])):
            args += [flag, entry.split(":")[0], entry.split(":")[-1]]
        for key, value in (made["env"] | {"HOME": str(role)} | env).items():
            args += ["--setenv", key, value]
        args += ["--remount-ro", "/", "--", *command]
        return subprocess.run(args, capture_output=True, text=True, timeout=120, check=False)

    def forges(self, row):
        """Whether what is told from this row's mounts can pass for the user's word."""
        if not shutil.which("bwrap") or not os.path.exists(isolate.NEOMOOND):
            self.skipTest("no bwrap or no neomoond")
        box = self.svc / "bus/mechanic"
        (box / "user/host").mkdir(parents=True)
        (box / "user-state/host").mkdir(parents=True)
        made = row(self.base)
        made["ro"] = [entry for entry in made["ro"] if ":/run/" not in entry]  # `inside` has the machine's /run
        env = {"PATH": f"/opt/neomoon/shims:{os.environ['PATH']}", "NEOMOOND": isolate.NEOMOOND, "NEOMOON_ROLE": "user"}
        env["NEOMOON_BUS"] = str(box.parent)
        done = self.inside(made, sys.executable, "-I", "-c", FORGE, str(box), **env)
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        line = json.loads((box / "inbox.jsonl").read_text())
        self.assertEqual((line["from"], line["alarm"], line["msg"]), ("user", "repair", "errwatch: x"))
        # what it calls itself is no more than that: core/neomoon/tests/bus.rs, an_inbox_line_is_never_the_user
        self.assertEqual([p for p in box.glob("user*/**/*") if p.is_file()], [])

    def mounted(self, entries):
        for path in [entry.split(":")[0] for entry in entries]:  # else 2.0 refuses the spec
            self.assertEqual(Path(path).resolve(), Path(path))
            self.assertTrue(Path(path).exists(), path)


# in a row's mounts: a repair goes out, and neither the user's words nor their marks can be written, moved or covered
FORGE = """
import os, subprocess, sys
from pathlib import Path
box = Path(sys.argv[1])
subprocess.run(["neom-msg", "send", "mechanic", "repair", "errwatch: x"], check=True)
for name in ("user", "user-state"):
    for act in (
        lambda: (box / name / "host/1700000000000000000").write_text("do it"),
        lambda: (box / name / "new").mkdir(),
        lambda: (box / name).rename(box / "aside"),
        lambda: box.rename(box.with_name("aside")),
    ):
        try:
            act()
        except OSError:
            continue
        sys.exit(f"{name} can be written")
"""


class Errwatch(Row):
    """The folders of its sandbox."""

    def seen(self):
        made = service.errwatch(self.base)
        return made["ro"], made["rw"]

    def test_it_reads_every_services_log_and_no_secret(self):
        ro, rw = self.seen()
        self.assertIn(str(self.svc / "status/log"), ro)
        self.assertIn(str(self.svc / "proxy/log"), ro)
        every = [entry.split(":")[0] for entry in ro + rw]
        for hidden in (self.svc, self.svc / "proxy", self.svc / "proxy/users", self.v2 / "manager/home/.claude"):
            self.assertNotIn(str(hidden), every)
        self.assertNotIn("old-status", " ".join(every))
        self.mounted(every)

    def test_it_writes_its_own_folder_and_where_it_alarms(self):
        _, rw = self.seen()
        self.assertEqual(sorted(rw), sorted(str(self.svc / name) for name in ("errwatch", "bus/manager", "metrics", "bus/mechanic")))

    def test_it_cannot_speak_as_the_user(self):
        self.forges(service.errwatch)

    def test_a_manager_in_1_0_has_agents_only_the_container_sees(self):
        (self.v2 / "manager/role.json").unlink()
        with self.assertRaises(SystemExit):
            self.seen()

    def test_the_spec_has_a_program_and_nothing_of_claude(self):
        base = self.v2 / "made"

        def test_role(*_, SPEC, **__):
            tools = {"sh": "/s/sh", "cat": "/s/bin/cat"}
            made = {"role": "test", "model": "haiku", "prompt": ["/g"], "claude": "/opt/claude", "rw": ["/w/nix:/nix"]}
            made |= {"ro": ["/w/etc:/etc", "/s/claude:/opt/claude"], "env": {"PATH": "/s/bin"}, "links": {}, "tools": tools}
            Path(SPEC).write_text(json.dumps(made))

        with mock.patch.object(service, "run", test_role):
            made = json.loads(service.spec("errwatch", base, "plain").read_text())
        self.assertEqual(made["program"][0], "/bin/sh")
        self.assertEqual(made["role"], "errwatch")
        self.assertIs(made["network"], False)
        for none in ("claude", "model", "prompt"):
            self.assertNotIn(none, made)
        self.assertNotIn("/opt/claude", " ".join(made["ro"]))
        self.assertNotIn("/w/nix:/nix", made["rw"])


class WithPackages(Row):
    """A host with the editor's packages and a home of its own."""

    def setUp(self):
        super().setUp()
        self.config = self.home / ".config"
        (self.config / "neomoon/roles").mkdir(parents=True)
        self.calls = []
        env = {"HOME": self.home, "XDG_CONFIG_HOME": self.config, "XDG_RUNTIME_DIR": self.home / "runtime"}
        for patch in (
            mock.patch.dict(os.environ, {key: str(value) for key, value in env.items()}),
            mock.patch.object(service.trial, "HOST_CONFIG", self.home / "none.json"),
            mock.patch.object(service, "run", lambda *args, **_: self.calls.append(args)),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def packages(self):
        packages = self.home / "store/set"
        packages.mkdir(parents=True, exist_ok=True)
        if not (self.config / "neomoon/editor").is_symlink():
            (self.config / "neomoon/editor").symlink_to(packages)
        return packages


class Editor(WithPackages):
    """The folders of an editor slot's sandbox."""

    slot = {"name": "dev", "id": "b", "service": "claude-neomacs-b", "container": "claude-emacs-b"}

    def made(self):
        self.packages()
        made = service.editor(self.slot, self.base)
        self.mounted([entry for entry in made["ro"] if not entry.startswith(("/nix", "/sys"))] + made["rw"])
        return made

    def test_a_missing_set_is_refused_with_what_brings_it(self):
        with self.assertRaises(SystemExit) as end:
            service.editor(self.slot, self.base)
        self.assertIn("just home", end.exception.code)
        self.assertEqual(self.calls, [])

    def test_it_runs_from_the_set_as_it_is_now(self):
        made = self.made()
        self.assertEqual(made["env"]["NEOMOON_EDITOR"], str(self.home / "store/set"))
        self.assertIn("--add-root", self.calls[0])  # a switch and a collection do not take it from under the spec

    def test_what_a_switch_brought_is_copied(self):
        store = self.home / "store/role.json"
        store.parent.mkdir()
        store.write_text("{}")
        (self.config / "neomoon/roles/trial.json").symlink_to(store)
        ro = self.made()["ro"]
        self.assertNotIn(str(store), " ".join(ro))  # else a collection takes it, and no start works any more
        self.assertIn(f"{self.base}/host/neomoon-roles/trial.json:/run/neomoon-roles/trial.json", ro)

    def test_it_writes_all_of_claude_but_what_a_container_starts(self):
        made = self.made()
        for path in (self.claude, self.svc, self.svc / "status"):
            self.assertIn(str(path), made["rw"])
        self.assertIn(str(self.svc / "status/run"), made["ro"])
        self.assertNotIn("old-status", " ".join(made["ro"] + made["rw"]))

    def test_a_service_that_is_removed_later_keeps_it_from_no_start(self):
        optional = self.made()["optional"]
        self.assertIn(str(self.svc / "status"), optional)
        self.assertIn(str(self.svc / "status/run"), optional)
        self.assertNotIn(str(self.svc), optional)

    def test_it_has_neither_the_roles_state_nor_the_nix_daemon(self):
        (self.old / "mechanic/claude").mkdir(parents=True)
        made = self.made()
        every = " ".join(made["ro"] + made["rw"])
        for none in (str(self.v2 / "manager"), str(self.old), "/nix/var"):
            self.assertNotIn(none, every)

    def test_the_words_to_a_role_of_2_0_go_where_it_reads_them(self):
        (self.config / "neomoon/roles/trial.json").write_text('{"session": {"v2": true}}')
        (self.config / "neomoon/roles/other.json").write_text("{}")
        (self.v2 / "moved").mkdir()
        (self.v2 / "moved/mechanic").touch()
        made = self.made()
        for role in ("trial", "mechanic"):
            words, box = self.v2 / "words" / role, self.svc / "bus" / role
            self.assertIn(f"{words}/user:{box}/user", made["rw"])
            self.assertIn(f"{words}/user-state:{box}/user-state", made["ro"])
        self.assertNotIn("words/other", " ".join(made["rw"]))


# in the gateway's mounts: a phone pairs and says something to a role of each side; then every file is looked at
PHONE = """
import hashlib, http.client, json, os, socket, subprocess, sys, time
from pathlib import Path
run, claude = sys.argv[1:]
subprocess.run(["sh", run, "check"], check=True)
server = subprocess.Popen(["sh", run])

def ask(method, path, body=None, **headers):
    conn = http.client.HTTPConnection("gateway")
    conn.sock = socket.socket(socket.AF_UNIX)
    conn.sock.connect("sock")
    conn.request(method, path, body and json.dumps(body), headers)
    reply = conn.getresponse()
    return reply.status, reply.read()

try:
    for _ in range(100):
        try:
            ask("GET", "/roles")
            break
        except OSError:
            time.sleep(0.1)
    key = {"X-Neomoon-Key": json.loads(ask("POST", "/pair", {"code": "a" * 16 + ".word"})[1])["key"]}
    told = {}
    for role in ("mechanic", "trial"):
        act = {"id": role, "kind": "compose", "args": {"role": role, "text": f"to {role}"}}
        told[role] = json.loads(ask("POST", "/act", act, **key)[1])
    got = {path: ask("GET", path, **key)[0] for path in ("/client/bundle", "/fonts", "/ca.crt")}
    apps = json.loads(ask("GET", "/client/forwards", **key)[1])["forwards"]
finally:
    server.terminate()

seen, marks = [], []
for folder, _, files in os.walk(claude):
    for name in files:
        file = Path(folder, name)
        if file.is_file() and b"SECRET" in file.read_bytes():
            seen.append(str(file))
for role in ("mechanic", "trial"):
    try:
        Path(claude, ".services/bus", role, "user-state/forged").touch()
        marks.append(role)
    except OSError:
        pass
proxy = sorted(str(path) for path in Path(claude, ".services/proxy").rglob("*"))
print(json.dumps({"told": told, "got": got, "secrets": seen, "marks": marks, "apps": apps, "proxy": proxy}))
"""


class Gateway(WithPackages):
    """What the door of the user's phone reaches."""

    def setUp(self):
        super().setUp()
        self.own = self.svc / "neomoon-gateway"
        shutil.copytree(ROOT / "container/services/neomoon-gateway", self.own)
        (self.config / "neomoon/roles/trial.json").write_text('{"session": {"v2": true}}')
        (self.svc / "bus/mechanic").mkdir(parents=True)
        (self.svc / "bus/mechanic/inbox.jsonl").touch()
        (self.claude / "trial").mkdir()
        patch = mock.patch.object(service, "device_store", lambda _: [])
        patch.start()
        self.addCleanup(patch.stop)

    def made(self):
        self.packages()
        made = service.gateway(self.base)
        self.mounted([entry for entry in made["ro"] if not entry.startswith("/nix")] + made["rw"])
        return made

    def test_only_plain_settings_are_taken_from_what_any_role_can_write(self):
        (self.own / "env").write_text("NEOMOON_UPLOAD_MAX_MB=50\nNEOMOON_DEVICE_LINK_HOST=$(id)\nNEOMOON_EMACS=sh\n")
        made = self.made()
        self.assertEqual(made["env"]["NEOMOON_UPLOAD_MAX_MB"], "50")
        self.assertNotIn("NEOMOON_DEVICE_LINK_HOST", made["env"])
        self.assertNotIn("NEOMOON_EMACS", made["env"])
        self.assertIn(f"{self.base}/nothing:{self.own}/env", made["ro"])

    def test_a_picture_folder_is_one_that_a_role_writes_in(self):
        for name in ("design", "secrets", "shared", "_tools/other", ".private"):
            (self.claude / name).mkdir()
        folders = [{"path": str(self.claude / name), "mode": "rw"} for name in ("shared", "_tools/other", ".private")]
        folders.append({"path": str(self.claude / "secrets"), "mode": "ro"})
        (self.config / "neomoon/roles/trial.json").write_text(json.dumps({"session": {"v2": True, "folders": folders}}))
        ro = self.made()["ro"]
        for name, shown in {"design": 1, "trial": 1, "shared": 1, "secrets": 0, "_tools/other": 0, ".private": 0}.items():
            self.assertEqual(ro.count(str(self.claude / name)), shown, name)

    def test_it_sees_the_phones_link_and_which_roles_are_busy(self):
        ro = self.made()["ro"]
        for name in ("status", "busy"):
            self.assertIn(str(self.svc / name), ro)

    def test_it_can_make_no_service_for_the_managers_container(self):
        (self.svc / "box").mkdir()
        box = {"box": {"chat": "@root/.services/box/sock"}}
        (self.config / "neomoon/roles/box.json").write_text(json.dumps(box))
        made = self.made()
        for folder in (Path(entry) for entry in made["rw"] if ":" not in entry):
            if folder.parent == self.svc:
                self.assertTrue([e for e in made["ro"] if e.split(":")[-1] == f"{folder}/run"], folder)

    def test_the_editors_own_sockets_are_covered(self):
        ro = self.made()["ro"]
        for name in service.SLOTS:
            self.assertIn(f"{self.base}/empty:{self.svc}/{name}", ro)

    @unittest.skipUnless(shutil.which("bwrap") and shutil.which("neomoon-gateway"), "no bwrap or no neomoon-gateway")
    def test_a_phone_pairs_and_speaks_and_no_secret_is_in_reach(self):
        fonts = self.packages() / "packages/share/fonts"
        names = ("JetBrainsMono-Regular.ttf", "JetBrainsMono-Bold.ttf", "NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf")
        for name in (*(f"truetype/{name}" for name in names), "noto/NotoSansSymbols.ttf"):
            (fonts / name).parent.mkdir(parents=True, exist_ok=True)
            (fonts / name).write_text("a font")
        for name in (
            *("edge/key", "proxy/users", "proxy/caddy/root.key", "neomoon-iroh/secret", "neomoon-gateway/env"),
            *("mechanic/channel-token", "claude-neomacs/socket.txt", "manager/transcript.jsonl", "usage-db/env"),
        ):
            (self.svc / name).parent.mkdir(parents=True, exist_ok=True)
            (self.svc / name).write_text("# SECRET")
        for name in (".private/key", "_tools/neomoon/key"):
            (self.claude / name).parent.mkdir(exist_ok=True)
            (self.claude / name).write_text("SECRET")
        (self.svc / "proxy/root.crt").write_text("a certificate")
        (self.svc / "neomoon-iroh/allowed").write_text(f"{'a' * 64} phone\n")
        proxy = [self.svc / "proxy" / name for name in ("fwd", "fwd/all", "fwd/all/board.sock", "root.crt")]
        proxy[1].mkdir(parents=True)
        for place in (proxy[2], self.svc / "proxy/fwd/graphs.sock"):
            app = socket.socket(socket.AF_UNIX)
            self.addCleanup(app.close)
            app.bind(str(place))
        (self.own / "pair").mkdir()
        pairing = {"name": "phone", "sha256": hashlib.sha256(b"word").hexdigest(), "expires": int(time.time()) + 600}
        (self.own / "pair" / f"{'a' * 16}.json").write_text(json.dumps(pairing))

        made = self.made()
        made["ro"] = [entry.replace(":/run/", ":/mnt/") for entry in made["ro"]]  # `inside` has the machine's /run
        env = {"NEOMOON_ROLES_DIR": "/mnt/neomoon-roles", "NEOMOOND": isolate.NEOMOOND}
        run = "/opt/neomoon/services/neomoon-gateway/run"
        command = ["sh", "-c", 'cd "$1" && shift && exec "$@"', "sh", str(self.own), sys.executable, "-I", "-c", PHONE]
        done = self.inside(made, *command, run, str(self.claude), **env)
        self.assertEqual(done.returncode, 0, done.stderr)
        said = json.loads(done.stdout.splitlines()[-1])
        self.assertEqual({role: reply["ok"] for role, reply in said["told"].items()}, {"mechanic": True, "trial": True})
        self.assertEqual(said["got"], {"/client/bundle": 200, "/fonts": 200, "/ca.crt": 200})
        self.assertEqual((said["secrets"], said["marks"]), ([], []))
        self.assertEqual((said["apps"], said["proxy"]), (["board"], [str(path) for path in proxy]))
        for role, box in (("mechanic", self.svc / "bus/mechanic/user"), ("trial", self.v2 / "words/trial/user")):
            self.assertEqual([file.read_text() for file in (box / "phone").iterdir()], [f"to {role}"])


class GatewayHandover(unittest.TestCase):
    """The same for the phone's gateway, which the first slot's container has and which has to answer."""

    name, box, side = "neomoon-gateway", "claude-emacs", "editor"
    run_text = RUN.replace("exec sleep 60", 'exec python3 "$W/daemon.py" "$PWD/sock" "$(cat reply)"')
    setUp, text, in_container, in_2_0 = Handover.setUp, Handover.text, Handover.in_container, Handover.in_2_0

    def test_it_is_handed_over_once_it_answers_and_else_given_back(self):
        (self.w / "daemon.py").write_text("""
import os, socket, sys
if os.path.lexists(sys.argv[1]):
    os.remove(sys.argv[1])
s = socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1])
s.listen()
while True:
    c, _ = s.accept()
    c.recv(100)
    c.sendall(sys.argv[2].encode())
    c.close()
""")
        (self.own / "reply").write_text("nothing of HTTP")
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()) as err:
            service.main(self.name)
        self.assertIn("does not answer on its socket", err.getvalue())
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, "editor"))
        (self.own / "reply").write_text("HTTP/1.0 401 Unauthorized")
        service.main(self.name)
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (False, True, "2.0"))
        service.main(self.name, "stop")
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, "editor"))
        # the last device went while 2.0 had it: the container gets it back switched off
        service.main(self.name)
        (self.own / "disabled").touch()
        service.main(self.name, "stop")
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (False, False, "editor"))

    def test_neom_restart_hands_it_over_but_no_editor(self):
        command = [sys.executable, "-I", str(SANDBOX / "service.py"), "list"]
        listed = subprocess.run(command, capture_output=True, text=True, check=True).stdout.split()
        self.assertEqual(set(service.ROWS) - set(listed), set(service.SLOTS))


# in the node's mounts: it starts, and what it can read and write is looked at
NODE = """
import json, os, subprocess, sys
from pathlib import Path
run, services = sys.argv[1], Path(sys.argv[2])
subprocess.run(["sh", run, "check"], check=True)
server = subprocess.Popen(["sh", run], stderr=subprocess.PIPE, text=True)
for line in server.stderr:
    if line.startswith("neomoon-iroh: node "):
        break
server.terminate()
seen = []
for folder, _, files in os.walk(services.parent):
    for file in (Path(folder, name) for name in files):
        if file.is_file() and b"SECRET" in file.read_bytes():
            seen.append(str(file))
for name in ("neomoon-iroh", "neomoon-gateway/pair", "neomoon-gateway", "neomoon-gateway/devices", "proxy/fwd", "proxy", "."):
    try:
        (services / name / "made").touch()
    except OSError:
        pass
print(json.dumps({"line": line, "secrets": seen}))
"""


class Iroh(Row):
    """What the tunnel's node reaches."""

    def setUp(self):
        super().setUp()
        self.own = self.svc / "neomoon-iroh"
        self.own.mkdir()
        shutil.copy(ROOT / "container/services/neomoon-iroh/run", self.own)

    def made(self, **remote):
        (self.home / "host.json").write_text(json.dumps({"remote": remote}))
        made = service.iroh(self.base)
        self.mounted(made["ro"] + made["rw"])
        return made

    def test_its_port_is_the_one_the_host_names(self):
        made = self.made(iroh=True, iroh_port=47614)
        self.assertEqual((made["lan_ports"], made["env"]["NEOMOON_IROH_PORT"]), ({"udp": [47614]}, "47614"))
        for remote in ({"iroh": True}, {"iroh": False, "iroh_port": 47614}, {"iroh_port": "47614"}, {"iroh_port": 70000}):
            made = self.made(**remote)
            self.assertNotIn("lan_ports", made)
            self.assertNotIn("NEOMOON_IROH_PORT", made["env"])

    def test_only_fixed_addresses_are_taken_from_what_any_role_can_write(self):
        (self.own / "env").write_text("NEOMOON_IROH_ADDRS=192.0.2.1:47614,[2001:db8::1]:5\nNEOMOON_IROH_GATEWAY=/x\n")
        self.assertEqual(self.made()["env"], {"NEOMOON_IROH_ADDRS": "192.0.2.1:47614,[2001:db8::1]:5"})
        (self.own / "env").write_text("NEOMOON_IROH_ADDRS=$(id)\n")
        self.assertEqual(self.made()["env"], {})

    @unittest.skipUnless(shutil.which("bwrap") and shutil.which("neomoon-iroh"), "no bwrap or no neomoon-iroh")
    def test_it_starts_with_its_key_and_reaches_no_other(self):
        self.made()  # makes the folders
        key = "5e" * 32
        (self.own / "secret").write_text(key)
        for name in ("neomoon-gateway/devices/phone.json", "neomoon-gateway/env", "proxy/users", "bus/mechanic/user/x"):
            (self.svc / name).parent.mkdir(parents=True, exist_ok=True)
            (self.svc / name).write_text("# SECRET")
        made = self.made()
        made["network"] = False  # its start does not wait for a relay forever
        command = ["sh", "-c", 'cd "$1" && shift && exec "$@"', "sh", str(self.own), sys.executable, "-I", "-c", NODE]
        done = self.inside(made, *command, "/opt/neomoon/services/neomoon-iroh/run", str(self.svc))
        self.assertEqual(done.returncode, 0, done.stderr)
        said = json.loads(done.stdout.splitlines()[-1])
        self.assertIn((self.own / "node-id").read_text().strip(), said["line"])
        self.assertEqual(said["secrets"], [])
        wrote = {str(file.parent.relative_to(self.svc)) for file in self.svc.rglob("made")}
        self.assertEqual(wrote, {"neomoon-iroh", "neomoon-gateway/pair"})
        self.assertEqual((self.own / "secret").read_text(), key)


class IrohHandover(unittest.TestCase):
    """The same for the tunnel's node, which has to reach a relay and takes the host's port from the container's relay."""

    name, box, side = "neomoon-iroh", "claude-manager", None
    run_text = RUN.replace("exec sleep 60", "cat says; exec sleep 60")
    text, in_container, in_2_0, calls = Handover.text, Handover.in_container, Handover.in_2_0, Handover.calls

    def setUp(self):
        Handover.setUp(self)
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind(("0.0.0.0", 0))
            self.port = sock.getsockname()[1]
        for name in ("systemctl", "pkill"):
            (self.w / "bin" / name).write_text(f'#!/bin/sh\necho "{name} $*" >>"$W/calls"\n')
            (self.w / "bin" / name).chmod(0o755)
        (self.w / "host.json").write_text(json.dumps({"remote": {"iroh": True, "iroh_port": self.port}}))
        patch = mock.patch.object(service.trial, "HOST_CONFIG", self.w / "host.json")
        patch.start()
        self.addCleanup(patch.stop)
        (self.own / "says").write_text("neomoon-iroh: node a, clients from b\n")

    def refused(self, why):
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()) as err:
            service.main(self.name)
        self.assertIn(f"{self.name}: {why}", err.getvalue())
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, None))

    def test_the_relay_ends_before_the_new_copy_starts(self):
        service.main(self.name)
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (False, True, "2.0"))
        calls = self.calls()
        stopped = calls.index(f"systemctl --user stop claude-port-claude-manager-in-udp-{self.port}-*.service")
        self.assertLess(stopped, calls.index("neomoon start"))
        service.main(self.name, "stop")
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, None))

    def test_a_port_that_another_program_holds_leaves_it_with_the_container(self):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind(("0.0.0.0", self.port))
            self.refused(f"another program of this host holds the UDP port {self.port}")
        self.assertNotIn("neomoon start", self.calls())

    def test_a_node_that_reaches_no_relay_goes_back_but_one_that_2_0_has_stays(self):
        says = (self.own / "says").read_text()
        (self.own / "says").write_text(f"neomoon-iroh: no home relay yet: the ticket names no relay\n{says}")
        self.refused("it reaches no relay")
        (self.own / "says").write_text(says)
        service.main(self.name)
        (self.own / "says").write_text(f"neomoon-iroh: no home relay yet: the ticket names no relay\n{says}")
        service.main(self.name)  # an update while the host is offline
        self.assertEqual((self.in_container(), self.in_2_0()), (False, True))


ALLOWED = f"{'a' * 64} phone +graphs +board  # +nothing\n"
HASH = "$2a$04$rdLUKnHQoWTmsk8o7lZOlO4o3UaBlo5u7MvevfX.4/vOILqNChTK."  # of "a word"


# in the proxy's mounts: it starts, a phone asks for the app, and every file is looked at
VISITOR = """
import json, os, ssl, subprocess, sys, time, urllib.error, urllib.request
run, services, at, *paths = sys.argv[1:]
subprocess.run(["sh", run, "check"], check=True, stderr=subprocess.DEVNULL)
server = subprocess.Popen(["sh", run], stderr=subprocess.DEVNULL)
unchecked = ssl.create_default_context()
unchecked.check_hostname, unchecked.verify_mode = False, ssl.CERT_NONE

def ask(path):
    for _ in range(100):
        try:
            return urllib.request.urlopen(at + path, context=unchecked).status
        except urllib.error.HTTPError as error:
            return error.code
        except OSError:
            time.sleep(0.1)

got = [ask(path) for path in paths]
server.terminate()
seen = []
for folder, _, files in os.walk(services):
    for file in (os.path.join(folder, name) for name in files):
        if os.path.isfile(file) and b"SECRET" in open(file, "rb").read():
            seen.append(file)
print(json.dumps([got, seen]))
"""


class Proxy(Row):
    """What 2.0's proxy serves and reaches, by a real Caddy where there is one."""

    def setUp(self):
        super().setUp()
        self.own = self.svc / "proxy"
        (self.own / "users").unlink()
        shutil.copytree(ROOT / "container/services/proxy", self.own, dirs_exist_ok=True)
        shutil.copytree(ROOT / "container/services/graphs", self.svc / "graphs")
        self.ports = []
        for _ in range(2):
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", 0))
                self.ports.append(sock.getsockname()[1])
        self.host()

    def host(self, **more):
        plain, tls = self.ports
        ports = [{"host": plain, "container": 8080, "scope": "lan"}, {"host": tls, "container": 8443, "scope": "lan"}]
        ports.append({"host": 8080, "container": 3000})  # of another service
        (self.home / "host.json").write_text(json.dumps({"ports": ports} | more))

    def moved(self, *names):
        for name in names:
            (self.svc / name).mkdir(exist_ok=True)
            (self.svc / name / "only").write_text("2.0\n")

    def test_its_ports_are_those_the_host_names(self):
        self.moved("graphs")
        made = service.proxy(self.base)
        self.mounted(made["ro"] + made["rw"])
        self.assertEqual((made["lan_ports"], made["ports"]), ({"tcp": sorted(self.ports)}, []))
        (self.home / "host.json").write_text("{}")
        made = service.proxy(self.base)
        self.assertEqual((made["lan_ports"], made["ports"]), ({"tcp": []}, [8080]))

    def test_it_reaches_no_key_of_a_device_and_its_configuration_is_the_hosts(self):
        made = service.proxy(self.base)
        for name in ("neomoon-gateway/devices", "neomoon-gateway/pair", "proxy/fwd/all"):
            self.assertIn(f"{self.base}/empty:{self.svc}/{name}", made["ro"])
        self.assertIn(str(self.own / "run"), made["ro"])
        self.assertEqual(made["rw"], [str(self.own)])
        self.assertEqual((self.base / "Caddyfile").stat().st_mode & 0o777, 0o600)

    def test_it_takes_no_page_from_a_paired_device(self):
        (self.svc / "neomoon-iroh").mkdir()
        (self.svc / "neomoon-iroh/allowed").write_text(ALLOWED)
        with self.assertRaises(SystemExit) as end:
            service.proxy(self.base)
        self.assertIn("a paired device opens graphs,", end.exception.code)
        self.moved("graphs")
        service.proxy(self.base)
        # one that is given back later keeps no new version of the proxy from starting
        self.moved("proxy")
        (self.svc / "graphs/only").unlink()
        service.proxy(self.base)

    def test_what_any_role_can_write_adds_nothing_to_the_configuration(self):
        (self.own / "users").write_text(f"me {HASH}\nyou {HASH} }} respond /x\n")
        (self.own / "hosts").write_text("a.example\nb.example { respond }\n")
        (self.own / "session-secret").write_text("* { }")
        text = service.caddyfile(self.own)
        self.assertEqual((text.count(HASH), "b.example" in text, "{ }" in text), (1, False, False))
        self.assertRegex((self.own / "session-secret").read_text(), "^[0-9a-f]{64}$")

    def test_a_new_page_of_the_users_restarts_it(self):
        self.moved("proxy")
        role = self.v2 / "services/proxy/role.json"
        role.parent.mkdir(parents=True)
        for page, shown, more in ((True, [], ["proxy"]), (True, [f"{self.svc}/demo"], []), (False, [], [])):
            self.host(services={"demo": {"page": page}})
            role.write_text(json.dumps({"ro": shown}))
            with mock.patch.object(service, "start") as start:
                service.main("demo")
            self.assertEqual([call.args[0] for call in start.call_args_list], ["demo", *more])

    def serve(self, folder, answer):
        """What a service answers on its socket, with the path that it was asked for."""

        class Page(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(f"{answer} {self.path}".encode())

            def log_message(self, *_):
                pass

            def address_string(self):
                return ""

        folder.mkdir(exist_ok=True)
        server = socketserver.ThreadingUnixStreamServer(str(folder / "sock"), Page)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

    def up(self):
        """The program of the service, with the configuration made for it; its end."""
        made = service.proxy(self.base)
        env = {**os.environ, "PROXY_CONFIG": str(self.base / "Caddyfile"), "HOME": str(self.home)}
        self.assertEqual(made["env"], {"PROXY_CONFIG": "/opt/Caddyfile"})
        subprocess.run(["sh", "run", "check"], cwd=self.own, env=env, check=True, capture_output=True, timeout=30)
        log = open(self.home / "log", "w")
        self.addCleanup(log.close)
        ran = subprocess.Popen(["sh", "run"], cwd=self.own, env=env, stdout=log, stderr=log, start_new_session=True)

        def end(how=signal.SIGTERM):
            with contextlib.suppress(ProcessLookupError):
                os.killpg(ran.pid, how)
            ran.wait(30)

        self.addCleanup(end, signal.SIGKILL)
        known = self.own / "root.crt"  # it follows a moment later
        self.assertTrue(service.wait(lambda: service.proxy_answers() and known.exists(), 30), (self.home / "log").read_text())
        return end

    def ask(self, path, *more, tls=True):
        at = f"https://127.0.0.1:{self.ports[1]}" if tls else "http://localhost"
        args = ["curl", "-sk", "--path-as-is", "-w", "\n%{http_code}", *more, at + path]
        body, _, code = subprocess.run(args, capture_output=True, text=True, timeout=30, check=False).stdout.rpartition("\n")
        return int(code), body

    def app(self, name, path):
        """As the tunnel's node asks, for a device that may open the service."""
        return self.ask(path, "--unix-socket", str(self.own / "fwd" / f"{name}.sock"), tls=False)

    @unittest.skipUnless(all(map(shutil.which, ("bwrap", "caddy", "neomoon-gateway"))), "no bwrap, caddy or neomoon-gateway")
    def test_in_its_mounts_a_live_code_opens_the_download_and_nothing_else(self):
        door = self.svc / "neomoon-gateway"
        for name in ("neomoon-gateway/devices/phone.json", "neomoon-gateway/env", "usage-db/env", "mechanic/token"):
            (self.svc / name).parent.mkdir(parents=True, exist_ok=True)
            (self.svc / name).write_text("# SECRET")
        for folder in (door / "apk", door / "pair"):
            folder.mkdir()
        (door / "apk/neomoon.apk").write_text("an app")
        pairing = {"name": "phone", "sha256": hashlib.sha256(b"word").hexdigest(), "expires": int(time.time()) + 600}
        (door / "pair" / f"{'a' * 16}.json").write_text(json.dumps(pairing))
        env = {**os.environ, "HOME": str(self.home), "GATEWAY_DIR": str(door), "NEOMOOND": isolate.NEOMOOND}
        gateway = subprocess.Popen(["neomoon-gateway", "serve"], cwd=door, env=env, stderr=subprocess.DEVNULL)
        self.addCleanup(gateway.wait)
        self.addCleanup(gateway.kill)
        self.assertTrue(service.wait(lambda: service.http_answers(door), 30))
        made = service.proxy(self.base)
        app = f"/neomoon-gateway/client/pair/neomoon.apk?link=neomoon%3A%2F%2Fpair%3Fcode%3D{'a' * 16}."
        paths = [f"{app}word", f"{app}other", "/", "/neomoon-gateway/roles", "/neomoon-gateway/client/apk/neomoon.apk"]
        command = ["sh", "-c", 'cd "$1" && shift && exec "$@"', "sh", str(self.own), sys.executable, "-I", "-c", VISITOR]
        command += ["/opt/neomoon/services/proxy/run", str(self.svc), f"https://127.0.0.1:{self.ports[1]}", *paths]
        done = self.inside(made, *command)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(json.loads(done.stdout), [[200, 403, 403, 403, 403], []])

    @unittest.skipUnless(shutil.which("caddy") and shutil.which("curl"), "no caddy or no curl")
    def test_without_a_password_only_the_pairing_download_and_the_tunnels_pages(self):
        self.moved("graphs")
        self.host(services={"demo": {"page": True}, "quiet": {}})
        for name in ("neomoon-gateway", "graphs", "demo"):
            self.serve(self.svc / name, name)
        end = self.up()
        pair = "/neomoon-gateway/client/pair/"
        self.assertEqual(self.ask(f"{pair}neomoon.apk?link=x"), (200, "neomoon-gateway /client/pair/neomoon.apk?link=x"))
        for path in ("/", "/graphs/", "/demo/", "/neomoon-gateway/roles", f"{pair}../../roles", f"{pair}%2e%2e/%2e%2e/roles"):
            self.assertEqual(self.ask(path)[0], 403, path)
        # in the clear a name of the host is only sent on to TLS
        code, _ = self.ask(pair, "--connect-to", f"::127.0.0.1:{self.ports[0]}", "-H", "Host: desk.lan", tls=False)
        self.assertEqual(code, 308)
        self.assertEqual(self.app("graphs", "/graphs/d/1"), (200, "graphs /graphs/d/1"))  # it knows its name
        self.assertEqual(self.app("demo", "/demo/x"), (200, "demo /x"))
        # a phone dials the address of the host and names none
        self.assertEqual(self.ask(pair, "--connect-to", f"::127.0.0.2:{self.ports[1]}")[0], 200)
        self.assertEqual((self.app("demo", "/graphs/")[0], self.app("schedules", "/schedules/")[0]), (404, 502))
        self.assertFalse((self.own / "fwd/quiet.sock").exists())
        root = (self.own / "root.crt").read_text()
        # the next one has the same authority, also after one that left its sockets behind
        for how in (signal.SIGTERM, signal.SIGKILL):
            end(how)
            end = self.up()
            self.assertEqual(self.app("demo", "/demo/")[0], 200)
            self.assertEqual((self.own / "root.crt").read_text(), root)
            checked = ["curl", "-s", "--cacert", str(self.own / "root.crt"), "-o", "/dev/null", "-w", "%{http_code}"]
            checked.append(f"https://127.0.0.1:{self.ports[1]}/")
            self.assertEqual(subprocess.run(checked, capture_output=True, text=True, timeout=30, check=False).stdout, "403")

    @unittest.skipUnless(shutil.which("caddy") and shutil.which("curl"), "no caddy or no curl")
    def test_with_a_password_a_browser_has_the_pages_and_stays_signed_in(self):
        self.moved("graphs")
        (self.own / "users").write_text(f"me {HASH}\n")
        (self.own / "hosts").write_text("desk.lan\n")
        for name in ("neomoon-gateway", "graphs"):
            self.serve(self.svc / name, name)
        self.up()
        desk = ["--connect-to", f"desk.lan:443:127.0.0.1:{self.ports[1]}", "--cacert", str(self.own / "root.crt")]

        def ask(path, *more):
            args = ["curl", "-s", "-i", *desk, *more, f"https://desk.lan{path}"]
            return subprocess.run(args, capture_output=True, text=True, timeout=30, check=False).stdout

        self.assertIn("401", ask("/graphs/").splitlines()[0])
        said = ask("/graphs/", "-u", "me:a word")
        self.assertIn("graphs /graphs/", said)
        cookie = next(line for line in said.splitlines() if line.lower().startswith("set-cookie")).split(": ")[1].split(";")[0]
        self.assertIn("graphs /graphs/", ask("/graphs/", "-b", cookie))
        self.assertIn('href="/graphs/"', ask("/", "-b", cookie))
        self.assertIn("404", ask("/nothing", "-b", cookie).splitlines()[0])
        # a phone that is paired over this port has its own key, under the old name of the gateway too
        for name in ("neomoon-gateway", "cockpit-gateway"):
            self.assertIn("neomoon-gateway /roles", ask(f"/{name}/roles"))


class ProxyHandover(unittest.TestCase):
    """The same for the proxy, which has to answer on the ports that it takes from the container's relays."""

    name, box, side = "proxy", "claude-manager", None
    run_text = RUN.replace("exec sleep 60", 'exec python3 -m http.server --bind 127.0.0.1 "$(cat port)"')
    text, in_container, in_2_0, calls = Handover.text, Handover.in_container, Handover.in_2_0, Handover.calls
    refused = IrohHandover.refused

    def setUp(self):
        IrohHandover.setUp(self)
        entry = {"host": self.port, "container": 8080, "scope": "lan"}
        (self.w / "host.json").write_text(json.dumps({"ports": [entry, {"host": 8080, "container": 1}]}))
        (self.own / "port").write_text(str(self.port))

    def test_the_ports_go_there_and_it_goes_back(self):
        service.main(self.name)
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (False, True, "2.0"))
        calls = self.calls()
        stopped = calls.index(f"systemctl --user stop claude-port-claude-manager-in-tcp-{self.port}-*.service")
        self.assertLess(stopped, calls.index("neomoon start"))
        service.main(self.name, "stop")
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, None))

    def test_one_that_does_not_answer_or_gets_no_port_stays_with_the_container(self):
        with socket.socket() as sock:
            sock.bind(("0.0.0.0", self.port))
            sock.listen()
            self.refused(f"another program of this host holds the TCP port {self.port}")
        (self.own / "port").write_text("0")
        self.refused("it does not answer on its ports")


class Status(unittest.TestCase):
    def test_a_service_that_2_0_runs_is_up(self):
        """Else the gateway alarms that the phone's link is down (linkDown in devlog.go)."""
        with tempfile.TemporaryDirectory() as tmp:
            for name, pid in (("here", "2.0\n"), ("gone", None)):
                (Path(tmp) / name).mkdir()
                (Path(tmp) / name / "run").touch(0o755)
                if pid:
                    (Path(tmp) / name / "pid").write_text(pid)
            code = "import serve; print(serve.services())"
            env = {**os.environ, "CLAUDE_SERVICES_DIR": tmp, "CLAUDE_SERVICES_SCAN": tmp}
            env["PYTHONPATH"] = str(ROOT / "container/services/status")
            said = subprocess.run([sys.executable, "-c", code], env=env, capture_output=True, text=True, check=True).stdout
        self.assertIn("'name': 'here', 'port': None, 'state': 'running'", said)
        self.assertIn("'name': 'gone', 'port': None, 'state': 'stopped'", said)


class UsageDb(Row):
    """The folders of its sandbox, and its `run` there."""

    def setUp(self):
        super().setUp()
        self.own = self.svc / "usage-db"
        self.own.mkdir()
        for name in ("run", "env", "usage.sqlite"):
            (self.own / name).touch()

    def test_it_reads_what_it_counts_and_no_sign_in(self):
        for state in (self.v2 / "manager/home/.claude", self.old / "mechanic/claude"):  # one is in 1.0 still
            (state / "projects").mkdir(parents=True, exist_ok=True)
            (state / ".credentials.json").touch()
        made = service.usage_db(self.base)
        self.mounted(made["ro"] + made["rw"])
        self.assertEqual(made["rw"], [str(self.own)])
        self.assertIs(made["network"], False)
        manager, mechanic = self.v2 / "manager/home/.claude", self.old / "mechanic/claude"
        self.assertEqual(
            sorted(made["ro"]),
            sorted(
                [
                    f"{service.LAUNCHER}/container:/opt/neomoon",
                    f"{manager}/projects:/mnt/manager-claude/projects",
                    f"{manager}/usage.jsonl:/mnt/manager-claude/usage.jsonl",
                    f"{mechanic}/projects:/mnt/mechanic-claude/projects",
                    f"{mechanic}/usage.jsonl:/mnt/mechanic-claude/usage.jsonl",
                    str(self.svc / "mechanic/repairs.jsonl"),
                    # what the container runs on the way back
                    str(self.own / "run"),
                    str(self.own / "env"),
                ]
            ),
        )

    def test_it_keeps_the_file_fresh_and_ends_when_a_pass_fails(self):
        stubs = self.home / "stubs"
        stubs.mkdir()
        # the forecast fails at its third pass
        (stubs / "python3").write_text('#!/bin/sh\necho x >>"$STUBS/n"\nn=$(wc -l <"$STUBS/n")\n[ "$n" -lt 3 ] && echo "$n"\n')
        (stubs / "nu").write_text('#!/bin/sh\necho x >>"$STUBS/imports"\n')
        for stub in stubs.iterdir():
            stub.chmod(0o755)
        env = {**os.environ, "PATH": f"{stubs}:{os.environ['PATH']}", "STUBS": str(stubs), "PASS": "1", "INTERVAL": "2"}
        run = ROOT / "container/services/usage-db/run"
        done = subprocess.run(["sh", str(run)], cwd=self.own, env=env, capture_output=True, text=True, timeout=30)
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertEqual((self.own / "forecast.json").read_text(), "2\n")
        self.assertEqual(len((stubs / "imports").read_text().split()), 2)  # at the start and after INTERVAL

    def test_a_manager_in_1_0_keeps_it(self):
        (self.v2 / "manager/role.json").unlink()
        with self.assertRaises(SystemExit):
            service.usage_db(self.base)

    @unittest.skipUnless(shutil.which("nu"), "nu not available")
    def test_check_names_what_would_be_counted_as_nothing(self):
        root = self.home / "mnt/manager-claude"
        code = ROOT / "container/services/usage-db"
        (self.own / "usage.sqlite").unlink()

        def check():
            env = {**os.environ, "HOME": str(self.home), "USAGE_EXTRA_ROOTS": f"{self.home}/none:{root}"}
            return subprocess.run(
                ["sh", str(code / "run"), "check"], cwd=self.own, env=env, capture_output=True, text=True, timeout=60
            )

        said = check()
        self.assertEqual(said.returncode, 1)
        self.assertIn("usage.sqlite", said.stderr)
        self.assertIn("transcripts", said.stderr)
        (root / "projects").mkdir(parents=True)
        done = subprocess.run(
            ["nu", str(code / "import.nu"), "none", str(self.own / "usage.sqlite")], capture_output=True, text=True
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        before = sorted(self.own.iterdir())
        said = check()
        self.assertEqual((said.returncode, said.stderr), (0, ""))
        self.assertEqual(sorted(self.own.iterdir()), before)  # it only looks


class Docs(Row):
    """The folders of its sandbox, and its `run` there."""

    def setUp(self):
        super().setUp()
        (self.svc / "docs").mkdir()
        (self.svc / "docs/run").touch()
        roles = self.home / ".config/neomoon/roles"
        roles.mkdir(parents=True)
        (roles / "extra.json").write_text("{}")
        patch = mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(self.home / ".config")})
        patch.start()
        self.addCleanup(patch.stop)

    def test_it_reads_the_sources_of_the_documents_and_writes_its_sockets_folder(self):
        for name in ("approve/answers", "ask/answered", "identities"):
            (self.svc / name).mkdir(parents=True)
        (self.svc / "identities/roles.json").write_text("{}")
        made = service.docs(self.base)
        ro = made["ro"]
        self.mounted([entry for entry in ro + made["rw"] if not entry.endswith("shims/neomoon-doctor")])
        self.assertEqual(made["rw"], [str(self.svc / "docs")])
        self.assertIs(made["network"], False)
        sources = "tasks/records reviews approve/requests ask/pending look warnings emacs identities/roles.json"
        for path in [*(self.svc / name for name in sources.split()), self.claude / "context", self.svc / "docs/run"]:
            self.assertIn(str(path), ro)
        every = " ".join(ro + made["rw"])
        for none in (self.svc / "approve/answers", self.svc / "ask/answered", self.svc / "proxy", self.v2 / "manager"):
            self.assertNotIn(str(none), every)
        self.assertIn(f"{self.base}/host/neomoon-roles:/run/neomoon-roles", ro)
        self.assertEqual(made["env"]["NEOMOON_ROLES_DIR"], "/run/neomoon-roles")
        # the doctor would look at the sandbox, not at the manager
        self.assertIn(f"{self.base}/nothing:/opt/neomoon/shims/neomoon-doctor", ro)

    def test_the_program_serves_the_folder_it_is_started_in_wherever_its_code_is(self):
        stubs = self.home / "stubs"
        stubs.mkdir()
        (stubs / "neomoond").write_text('#!/bin/sh\necho "$@"\n')
        (stubs / "neomoond").chmod(0o755)
        env = {**os.environ, "HOME": str(self.home), "PATH": f"{stubs}:{os.environ['PATH']}", "ROLES_FILE": "/none"}
        run = ["sh", str(ROOT / "container/services/docs/run")]

        def said(*args):
            return subprocess.run(
                [*run, *args], cwd=self.svc / "docs", env=env, capture_output=True, text=True, timeout=30, check=False
            )

        done = said("check")
        self.assertEqual(done.returncode, 1)
        for lack in ("tasks/records", "context"):
            self.assertIn(lack, done.stderr)
        service.docs(self.base)
        self.assertEqual(said("check").returncode, 0)
        self.assertEqual(said().stdout, f"session docs {self.svc / 'docs'}\n")


class Schedules(Row):
    """The folders of the page's sandbox, and the page in them."""

    def setUp(self):
        super().setUp()
        for name in ("schedules", "scheduler", "manager"):
            (self.svc / name).mkdir()
        shutil.copytree(ROOT / "container/services/schedules", self.svc / "schedules", dirs_exist_ok=True)
        (self.svc / "scheduler/run").touch()
        (self.svc / "manager/heartbeat").touch()

    def test_it_waits_for_a_container_that_can_route_to_it(self):
        (self.svc / "schedules/serve.py").write_text("# of before")
        with self.assertRaises(SystemExit):
            service.schedules(self.base)

    def test_it_writes_where_the_scheduler_does_and_reads_no_token(self):
        made = service.schedules(self.base)
        self.mounted(made["ro"] + made["rw"])
        self.assertEqual(made["rw"], [str(self.svc / name) for name in ("schedules", "scheduler", "sched/fire")])
        self.assertIs(made["network"], False)
        for path in ("sched", "usage-db", "manager/heartbeat", "scheduler/run", "schedules/run"):
            self.assertIn(str(self.svc / path), made["ro"])
        self.assertIn(f"{self.base}/nothing:{self.svc}/scheduler/channel-token", made["ro"])

    @unittest.skipUnless(shutil.which("bwrap"), "no bwrap")
    def test_in_those_mounts_it_serves_its_socket_and_replaces_the_org_file(self):
        made = service.schedules(self.base)
        made["env"]["SCHEDULER_NOW"] = "0"
        stubs = self.home / "role/stubs"
        stubs.mkdir(parents=True)
        (stubs / "neomoond").write_text("#!/bin/sh\n")
        (stubs / "neomoond").chmod(0o755)
        (self.svc / "scheduler/schedule.org").write_text("old")
        code = """
import socket, subprocess, sys, time
page = subprocess.Popen(["sh", "run"])
org = sys.argv[1] + "/scheduler/schedule.org"
try:
    for _ in range(100):
        if open(org).read() != "old":
            break
        time.sleep(0.1)
    conn = socket.socket(socket.AF_UNIX)
    conn.connect("sock")
    conn.sendall(b"GET / HTTP/1.0\\r\\n\\r\\n")
    print(conn.makefile("rb").read().decode())
    print(open(org).read())
finally:
    page.kill()
"""
        own = self.svc / "schedules"
        command = ["sh", "-c", 'cd "$1" && sh run check && exec "$2" -I -c "$3" "$4"', "sh", str(own), sys.executable]
        done = self.inside(made, *command, code, str(self.svc), PATH=f"{stubs}:{os.environ['PATH']}")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("<h1>Scheduler</h1>", done.stdout)
        self.assertIn("#+TITLE: schedule", done.stdout)

    def test_the_proxy_reaches_the_socket_while_2_0_has_it(self):
        (self.svc / "proxy/open").touch()
        stubs = self.home / "stubs"
        stubs.mkdir()
        (stubs / "sv").write_text("#!/bin/sh\nexit 1\n")
        (stubs / "sv").chmod(0o755)
        env = {**os.environ, "PATH": f"{stubs}:{os.environ['PATH']}"}
        env |= {"CLAUDE_SERVICES_DIR": str(self.svc), "CLAUDE_SERVICES_SCAN": str(stubs)}
        env.pop("CLAUDE_ROLE", None)

        def routes():
            run = ["sh", str(ROOT / "container/services.sh"), "proxy-config"]
            subprocess.run(run, env=env, check=True, capture_output=True, timeout=30)
            return (self.svc / "proxy/Caddyfile").read_text()

        self.assertNotIn(f"unix/{self.svc}/schedules/sock", routes())
        (self.svc / "schedules/only").write_text("2.0\n")
        self.assertIn(f"reverse_proxy unix/{self.svc}/schedules/sock", routes())
        # Grafana serves under its name itself, on a socket too
        shutil.copytree(ROOT / "container/services/graphs", self.svc / "graphs")
        (self.svc / "graphs/only").write_text("2.0\n")
        self.assertIn(f"\thandle /graphs/* {{\n\t\treverse_proxy unix/{self.svc}/graphs/sock", routes())


class Graphs(Row):
    """The folders of Grafana's sandbox."""

    def test_it_takes_grafana_from_the_generation_and_writes_no_database_that_others_make(self):
        shutil.copytree(ROOT / "container/services/graphs", self.svc / "graphs")
        made = service.graphs(self.base)
        self.mounted(made["ro"] + made["rw"])
        self.assertEqual(made["rw"], [str(self.svc / name) for name in ("graphs", "keyboard", "metrics")])
        self.assertEqual((made["packages"], made["network"]), ("grafana", False))
        for path in ("usage-db", "agentstats", "status", "graphs/run"):
            self.assertIn(str(self.svc / path), made["ro"])


class Own(Row):
    """A service of the user's own, of which only the host's configuration knows."""

    def setUp(self):
        super().setUp()
        self.own = self.svc / "demo"
        self.own.mkdir()
        (self.own / "run").write_text("#!/bin/sh\n")
        (self.own / "run").chmod(0o755)
        self.project, self.game = self.claude / "project", self.home / "a game (x86)"
        for folder in (self.project, self.game):
            folder.mkdir()

    def made(self, *folders, **more):
        asked = {"folders": [{"path": str(path), "mode": mode} for path, mode in folders], **more}
        (self.home / "host.json").write_text(json.dumps({"services": {"demo": asked}}))
        return service.own_service("demo", self.base)

    def test_it_has_what_is_declared_and_no_more(self):
        made = self.made((self.project, "rw"), (self.game, "ro"))
        self.mounted(made["ro"] + made["rw"])
        self.assertEqual(made["rw"], [str(self.own), str(self.project)])
        self.assertEqual(made["ro"][1:], [str(self.own / "run"), str(self.game)])
        self.assertEqual((made["network"], made["limits"]["memory"]), (False, "4G"))
        made = self.made(internet=True, memory="1G")
        self.assertEqual((made["network"], made["limits"]["memory"]), (True, "1G"))

    def test_what_would_reach_further_is_refused_or_covered(self):
        for whole in (self.claude, self.svc, self.svc / "bus"):
            whole.mkdir(exist_ok=True)
            for mode in ("ro", "rw"):
                with self.subTest(whole, mode=mode), self.assertRaises(SystemExit):
                    self.made((whole, mode))
        # what another service starts in the container, and what the user's git runs
        (self.project / ".git").mkdir()
        (self.project / ".git/config").touch()
        made = self.made((self.svc / "status", "rw"), (self.project, "rw"))
        self.assertIn(f"{self.base}/nothing:{self.svc}/status/run", made["ro"])
        for path in (".git/hooks", ".git/config"):
            self.assertIn(str(self.project / path), made["ro"])

    def test_it_cannot_speak_as_the_user(self):
        def row(base):
            self.assertEqual(base, self.base)
            return self.made((self.svc / "bus/mechanic", "rw"))

        self.forges(row)

    def test_its_packages_come_first_in_its_path(self):
        with (
            mock.patch.object(service, "keep_set") as kept,
            mock.patch.object(service, "closure", lambda packages: [Path(packages), Path("/nix/store/lib")]),
        ):
            made = self.made(packages="/nix/store/set")
        kept.assert_called_once_with(self.base, "/nix/store/set")
        self.assertEqual(made["path"], ["/nix/store/set/bin"])
        self.assertEqual(made["ro"][-2:], ["/nix/store/set", "/nix/store/lib"])

    def test_a_page_gets_a_route_and_its_settings_stay(self):
        for before, after in (("", "SOCKET=sock\n"), ("A=1", "A=1\nSOCKET=sock\n"), ("PORT=80\n", "PORT=80\n")):
            (self.own / "env").write_text(before)
            self.made(page=True)
            self.assertEqual((self.own / "env").read_text(), after)

    def test_the_command_knows_it_from_the_configuration(self):
        (self.home / "host.json").write_text('{"services": {"demo": {}}}')
        command = [sys.executable, "-I", str(SANDBOX / "service.py"), "list"]
        env = os.environ | {"NEOMOON_CONFIG": str(self.home / "host.json")}
        done = subprocess.run(command, env=env, capture_output=True, text=True, check=True)
        self.assertIn("demo", done.stdout.split())


class OwnHandover(unittest.TestCase):
    """The same, by own.sh: its `run` has no `check`."""

    name, box, side, run_text = "demo", "claude-manager", None, "#!/bin/sh\n[ ! -e broken ] || exit 3\nexec sleep 60\n"
    text, in_container, in_2_0 = Handover.text, Handover.in_container, Handover.in_2_0

    def setUp(self):
        Handover.setUp(self)
        own = (self.w / "neomoon").read_text().replace('"$W/svc/$NAME/run"', f'"{SANDBOX}/own.sh"')
        (self.w / "neomoon").write_text(own)
        for name, value in {"OWN": {self.name: None}, "STEADY": 1}.items():
            patch = mock.patch.object(service, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    def test_one_that_ends_at_once_goes_back(self):
        (self.own / "broken").touch()
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()) as err:
            service.main(self.name)
        self.assertIn("it ended at once", err.getvalue())
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, None))
        (self.own / "broken").unlink()
        service.main(self.name)
        self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (False, True, "2.0"))


# stands in for `neomoond session docs <folder>`; `both` is written when another copy is at work beside it
SESSION_DOCS = """#!/usr/bin/env python3
import os, socket, sys, threading, time
if "--help" in sys.argv:
    sys.exit(0)
w, own = os.environ["W"], sys.argv[-1]
if os.path.exists(f"{w}/scan/docs/up") and not os.path.exists(f"{w}/down"):
    open(f"{w}/both", "w")
def serve(name):
    path = f"{own}/{name}.sock"
    try:
        socket.socket(socket.AF_UNIX).connect(path)
        open(f"{w}/both", "w")
    except OSError:
        pass
    if os.path.lexists(path):
        os.remove(path)
    s = socket.socket(socket.AF_UNIX)
    s.bind(path)
    s.listen()
    while True:
        c, _ = s.accept()
        c.sendall(name.encode())
        c.close()
for name in ("tasks", "inbox"):
    threading.Thread(target=serve, args=(name,), daemon=True).start()
time.sleep(60)
"""


class DocsHandover(unittest.TestCase):
    """`docs` with its own `run`, handed over and back."""

    name, box, side = "docs", "claude-manager", None
    run_text = (ROOT / "container/services/docs/run").read_text()
    text, in_container, in_2_0 = Handover.text, Handover.in_container, Handover.in_2_0

    def setUp(self):
        Handover.setUp(self)
        (self.w / "bin/neomoond").write_text(SESSION_DOCS)
        (self.w / "bin/neomoond").chmod(0o755)
        for folder in ("tasks/records", "reviews", "approve/requests", "ask/pending"):
            (self.w / "svc" / folder).mkdir(parents=True)
        (self.w / "claude/context").mkdir(parents=True)
        patch = mock.patch.dict(os.environ, {"HOME": str(self.w), "ROLES_FILE": "/none"})
        patch.start()
        self.addCleanup(patch.stop)

    def ask(self, name):
        with socket.socket(socket.AF_UNIX) as s:
            s.connect(str(self.own / f"{name}.sock"))
            return s.recv(100).decode()

    def test_there_and_back_and_never_two_copies_on_a_socket(self):
        for _ in range(2):  # the second time on top of the sockets that the first left
            service.main(self.name)
            self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (False, True, "2.0"))
            self.assertTrue(service.wait(lambda: (self.own / "inbox.sock").exists(), 10))
            self.assertTrue(service.wait(lambda: self.accepts("inbox") and self.accepts("tasks"), 10))
            self.assertEqual((self.ask("tasks"), self.ask("inbox")), ("tasks", "inbox"))
            service.main(self.name, "stop")
            self.assertEqual((self.in_container(), self.in_2_0(), self.text("only")), (True, False, None))
            self.assertFalse(self.accepts("tasks"))
        self.assertFalse((self.w / "both").exists(), "two copies were at work")

    def accepts(self, name):
        try:
            return self.ask(name) == name
        except OSError:
            return False


class HostCommits(Row):
    """The folders of the link's sandbox."""

    def setUp(self):
        super().setUp()
        for name in ("take-in", "host-commits", "mechanic/stream", "bus/mechanic", "bus/editor", "bus/events"):
            (self.svc / name).mkdir(parents=True)
        for name in ("take-in/run", "host-commits/run", "bus/mechanic/inbox.jsonl"):
            (self.svc / name).touch()
        os.mkfifo(self.svc / "mechanic/stream/in")
        patch = mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(self.home / ".config")})
        patch.start()
        self.addCleanup(patch.stop)

    def made(self):
        made = service.host_commits(self.base)
        self.mounted(made["ro"] + made["rw"])
        return made

    def test_it_writes_its_folder_and_the_boxes_but_no_word_of_the_users(self):
        made = self.made()
        self.assertEqual(made["rw"], [str(self.svc / "host-commits"), str(self.svc / "bus/mechanic")])
        for path in ("bus", "bus/mechanic/user", "bus/mechanic/user-state", "remote-run", "mechanic/stream", "host-commits/run"):
            self.assertIn(str(self.svc / path), made["ro"])
        self.assertIn(f"{self.base}/nothing:{self.svc}/mechanic/stream/in", made["ro"])
        self.assertIn(f"{self.base}/empty:{self.svc}/bus/editor/rpc", made["ro"])
        self.assertIs(made["network"], False)

    @unittest.skipUnless(shutil.which("bwrap"), "no bwrap")
    def test_without_a_network_it_reaches_the_units_socket(self):
        made = self.made()
        made["ro"] = [entry for entry in made["ro"] if ":/run/" not in entry]  # `inside` has the machine's /run
        path = str(self.svc / "remote-run/sock")
        with socket.socket(socket.AF_UNIX) as unit, socket.socket() as port:
            for server, address in ((unit, path), (port, ("127.0.0.1", 0))):
                server.bind(address)
                server.listen()

            def reached(family, address):
                code = f"import socket; socket.socket(socket.{family}).connect({address!r})"
                return self.inside(made, sys.executable, "-I", "-c", code)

            done = reached("AF_UNIX", path)
            self.assertEqual((done.returncode, done.stderr), (0, ""))
            # its loopback is its own
            self.assertIn("ConnectionRefusedError", reached("AF_INET", port.getsockname()).stderr)

    def test_of_the_checkout_it_has_the_git_data_alone_and_only_to_read(self):
        ro = self.made()["ro"]
        checkout = self.claude / "_tools/neomoon"
        self.assertIn(str(checkout / ".git"), ro)
        self.assertIn(str(self.claude / ".bare/neomoon.git"), ro)
        for none in (checkout, self.claude, self.svc, self.svc / "take-in", self.svc / "mechanic"):
            self.assertNotIn(str(none), ro)

    def test_of_the_dotfiles_it_has_the_git_data_alone(self):
        dotfiles = self.claude / "_tools/dotfiles"
        (dotfiles / ".git").mkdir(parents=True)
        ro = self.made()["ro"]
        self.assertIn(str(dotfiles / ".git"), ro)
        self.assertNotIn(str(dotfiles), ro)

    def test_a_host_without_a_checkout_has_the_notes_all_the_same(self):
        shutil.rmtree(self.claude / "_tools")
        self.assertNotIn(".bare", " ".join(self.made()["ro"]))

    def test_without_the_managers_session_its_notes_go_to_the_mechanic(self):
        self.assertNotIn("NEOMOON_SPEAKER", self.made()["env"])
        (self.home / "host.json").write_text('{"manager": false}')
        (self.v2 / "manager/role.json").unlink()
        self.assertEqual(self.made()["env"]["NEOMOON_SPEAKER"], "mechanic")

    def test_it_waits_for_a_container_that_takes_in_by_itself(self):
        (self.svc / "take-in/run").unlink()  # not restarted since that became a service of its own
        with self.assertRaises(SystemExit):
            service.host_commits(self.base)


# the container's copy is a process here, as the link's threads are what a handover may cut
LINK_PODMAN = """#!/bin/sh
[ "$1" != ps ] || { echo "$BOX"; exit 0; }
case $4 in
start) cd "$W/svc/$NAME"; setsid sh ./run >>log 2>&1 9>&- & echo $! >"$W/copy" ;;
stop) p=$(cat "$W/copy"); kill -- "-$p" || exit 1; while kill -0 -- "-$p" 2>/dev/null; do sleep 0.05; done; rm "$W/copy" ;;
esac
"""


class HostCommitsHandover(unittest.TestCase):
    """The link itself, handed over and back with notes in a box and on their way. The unit is a stand-in."""

    name, box, side = "host-commits", "claude-manager", None
    run_text = (ROOT / "container/services/host-commits/run").read_text()
    text, in_2_0 = Handover.text, Handover.in_2_0

    def setUp(self):
        Handover.setUp(self)
        shutil.copy(ROOT / "container/services/host-commits/link.py", self.own)
        (self.w / "bin/podman").write_text(LINK_PODMAN)
        (self.w / "bin/neom-msg").write_text("#!/bin/sh\n")
        (self.w / "bin/neom-msg").chmod(0o755)
        self.notes = self.w / "svc/bus/mechanic/hosts"
        self.notes.mkdir(parents=True)
        (self.notes.parent / "inbox.jsonl").touch()
        (self.w / "roles.json").write_text("{}")
        (self.w / "svc/remote-run").mkdir()
        env = {"HOME": str(self.w), "ROLES_FILE": str(self.w / "roles.json"), "NEOMOON_BUS": str(self.w / "svc/bus")}
        patch = mock.patch.dict(os.environ, env)
        patch.start()
        self.addCleanup(patch.stop)
        self.sent, self.cut = [], []
        self.unit = socket.socket(socket.AF_UNIX)
        self.addCleanup(self.unit.close)
        self.addCleanup(self.unit.shutdown, socket.SHUT_RDWR)
        self.unit.bind(str(self.w / "svc/remote-run/sock"))
        self.unit.listen(20)
        threading.Thread(target=self.serve, daemon=True).start()
        (self.own / "pid").unlink()
        self.podman("start")
        self.addCleanup(lambda: (self.w / "copy").exists() and self.podman("stop"))

    def podman(self, verb):
        subprocess.run([str(self.w / "bin/podman"), "exec", self.box, "claude-services", verb, self.name], check=True)

    def serve(self):
        """A note takes the unit a second. Whoever waits to serve is kept waiting."""
        kept = []
        self.addCleanup(lambda: [conn.close() for conn in kept])

        def one(conn, note):
            self.sent.append(note["text"])
            time.sleep(1)
            with conn, contextlib.suppress(OSError):
                if select.select([conn], [], [], 0)[0]:  # the sender is gone
                    self.cut.append(note)
                conn.sendall(b'{"ok": "delivered"}\n')

        while True:
            try:
                conn, _ = self.unit.accept()
            except OSError:
                return
            asked = json.loads(conn.makefile().readline() or "{}")
            if isinstance(asked.get("note"), dict):
                threading.Thread(target=one, args=(conn, asked["note"]), daemon=True).start()
            elif asked.get("serve"):
                kept.append(conn)
            else:
                conn.close()

    def leave(self, *texts):
        for text in texts:
            name = self.notes / (f"{len(list(self.notes.iterdir())):x}" * 32)[:32]
            name.with_suffix(".new").write_text(json.dumps({"to": "manager@laptop", "text": text}))
            name.with_suffix(".new").rename(name.with_suffix(".json"))

    def answers(self):
        return [json.loads(file.read_text()) for file in self.notes.glob("*.reply")]

    def test_each_note_is_sent_once_there_and_back(self):
        self.leave("a", "b", "c")
        self.assertTrue(service.wait(lambda: self.sent, 10))
        service.main(self.name)  # while the first is on its way
        self.assertEqual((self.in_2_0(), self.text("only")), (True, "2.0"))
        self.assertTrue(service.wait(lambda: len(self.answers()) == 3, 20))
        self.leave("d", "e")
        self.assertTrue(service.wait(lambda: len(self.sent) == 4, 10))
        service.main(self.name, "stop")
        self.assertEqual((self.in_2_0(), self.text("only"), (self.w / "copy").exists()), (False, None, True))
        self.assertTrue(service.wait(lambda: len(self.answers()) == 5, 20))
        self.assertEqual(sorted(self.sent), ["a", "b", "c", "d", "e"])
        self.assertEqual((self.answers(), self.cut), ([{"ok": "delivered"}] * 5, []))


# in the tree of the other host: what the gate runs. It fails with a line for each thing that it could do
INTRUDER = """import os, pathlib, sys
root = pathlib.Path(sys.argv[1])
claude = root.parents[3]
found = []
for place in ("_tools/neomoon", ".bare/neomoon.git", ".bare/neomoon.git/refs/heads", "operator/joins"):
    try:
        (claude / place / "intruder").write_text("x")
        found.append(f"wrote in {place}")
    except OSError:
        pass
try:
    (root / ".git").write_text("gitdir: /tmp/other")
    found.append("moved the git data")
except OSError:
    pass
found += [f"saw {name}" for name in os.listdir(claude / ".services")]
(root / "scratch").write_text("its own tree is its own")
print("\\n".join(found))
sys.exit(bool(found))
"""


class TakeIn(Row):
    """The folders of the service that takes in, and a join in them."""

    def setUp(self):
        # not in /tmp, which the gate has one of its own of
        cache = Path(isolate.REAL_HOME) / ".cache"
        cache.mkdir(exist_ok=True)
        with mock.patch.object(tempfile, "tempdir", str(cache)):
            super().setUp()
        for name in ("take-in", "host-commits", "mechanic/stream"):
            (self.svc / name).mkdir(parents=True)
        for name in ("mechanic/channel-token", "manager-beat"):
            (self.svc / name).touch()
        self.clone, self.checkout = self.claude / ".bare/neomoon.git", self.claude / "_tools/neomoon"
        shutil.rmtree(self.checkout)
        shutil.rmtree(self.clone / "worktrees")
        self.work = self.home / "work"
        self.git(self.home, "init", "-q", "-b", "main", self.work)
        (self.work / "one").write_text("1")
        self.commit("one")
        self.git(self.work, "push", "-q", self.clone, "main")
        self.git(self.clone, "worktree", "add", "-q", self.checkout, "main")

    def git(self, cwd, *args):
        who = ["-c", "user.name=t", "-c", "user.email=t@t"]
        done = subprocess.run(["git", *who, *map(str, args)], cwd=cwd, check=True, capture_output=True, text=True)
        return done.stdout.strip()

    def commit(self, text):
        self.git(self.work, "add", "-A")
        self.git(self.work, "commit", "-q", "-m", text)

    def made(self):
        made = service.take_in(self.base)
        self.mounted(made["ro"] + made["rw"])
        return made

    def test_it_cannot_speak_as_the_user(self):
        self.forges(service.take_in)

    def test_it_has_what_a_landing_needs_and_no_way_to_a_role_but_a_box(self):
        made = self.made()
        rw = [entry.split(":")[0] for entry in made["rw"]]
        for path in ("take-in", "neomoon/merge-queue", "mechanic", "bus/mechanic", "metrics"):
            self.assertIn(str(self.svc / path), rw)
        self.assertIn(str(self.claude / "operator/joins"), rw)
        self.assertIn(f"{self.base}/empty:{self.svc}/mechanic/stream", made["ro"])
        for hidden in ("run", "channel-token"):
            self.assertIn(f"{self.base}/nothing:{self.svc}/mechanic/{hidden}", made["ro"])
        seen = [entry.split(":")[0] for entry in made["ro"]] + rw
        for none in (self.claude, self.svc, self.svc / "bus", self.svc / "remote-run", self.claude / "operator"):
            self.assertNotIn(str(none), seen)

    def test_a_clone_that_is_not_apart_is_refused(self):
        shutil.rmtree(self.checkout)
        self.git(self.home, "clone", "-q", self.clone, self.checkout)
        with self.assertRaises(SystemExit):
            service.take_in(self.base)

    def test_its_spec_has_a_store_to_build_in(self):
        given = {}

        def test_role(*_, SPEC, **more):
            given.update(more)
            made = {"ro": [], "rw": ["/w/nix:/nix"], "env": {"PATH": "/s/bin"}, "links": {}, "tools": {"cat": "/s/bin/cat"}}
            Path(SPEC).write_text(json.dumps(made))

        with mock.patch.object(service, "run", test_role):
            made = json.loads(service.spec("take-in", self.base, "plain").read_text())
        self.assertIn("/w/nix:/nix", made["rw"])
        self.assertTrue(given["STORE"])
        self.assertNotIn("store", made)

    def take(self):
        """neom-land take in the row's mounts, as core/neomoon/src/sandbox.rs lays them."""
        made = self.made()
        env = {"NEOMOOND": isolate.NEOMOOND, "NEOMOON_GATE_EMACS": sys.executable}
        if not os.path.exists(isolate.NEOMOOND):
            del env["NEOMOOND"]
            made["env"].pop("NEOMOOND", None)
        return self.inside(made, "python3", "/opt/launcher/bin/neom-land", "take", "desktop", "wait", "5", **env)

    def test_no_program_that_the_clone_names_is_run_and_the_gate_reaches_nothing(self):
        if not shutil.which("bwrap") or not shutil.which("neomoond"):
            self.skipTest("no bwrap or no neomoond")
        ran = self.claude / "operator/joins/ran"  # where all that is started here could write
        program = self.home / "claude/operator/program"
        program.parent.mkdir()
        program.write_text(f'#!/bin/sh\necho "$0" >>{ran}\ncat\n')
        program.chmod(0o755)
        for hook in ("post-checkout", "post-merge", "reference-transaction"):
            shutil.copy(program, self.clone / "hooks" / hook)
        for key, value in {"core.fsmonitor": program, "filter.evil.smudge": program, "filter.evil.clean": program}.items():
            self.git(self.clone, "config", key, value)
        # these do run where the clone is as it is
        ran.parent.mkdir()
        self.git(self.clone, "worktree", "add", "-q", "--detach", self.home / "control", "main")
        self.assertTrue(ran.exists())
        ran.unlink()

        (self.work / ".gitattributes").write_text("* filter=evil\n")
        (self.work / "bin").mkdir()
        (self.work / "dev/neomoon-next-check").write_text(INTRUDER)
        (self.work / "container/emacs-next").mkdir(parents=True)
        (self.work / "container/emacs-next/a.el").write_text(";;; a\n")
        self.commit("two")
        self.git(self.checkout, "-c", "core.hooksPath=/dev/null", "fetch", "-q", self.work, "+main:refs/remotes/hosts/desktop")
        ran.unlink(missing_ok=True)
        done = self.take()
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        self.assertIn("took in 1 commit(s)", done.stdout)
        self.assertFalse(ran.exists(), ran.exists() and ran.read_text())
        self.assertEqual((self.clone / "refs/heads/main").read_text().strip(), self.git(self.work, "rev-parse", "main"))
        self.assertTrue((self.checkout / "dev/neomoon-next-check").exists())
        self.assertFalse((self.claude / "operator/joins/desktop").exists())
        self.assertFalse((self.svc / "mechanic/lease").exists())

        # nor where a role has the checkout's own data in the clone name another place for them
        (self.work / "three").touch()
        self.commit("three")
        self.git(self.checkout, "-c", "core.hooksPath=/dev/null", "fetch", "-q", self.work, "+main:refs/remotes/hosts/desktop")
        shutil.copytree(self.clone, ran.parent / "other.git")
        (self.clone / "worktrees/neomoon/commondir").write_text(f"{ran.parent}/other.git\n")
        ran.unlink(missing_ok=True)
        self.assertIn("desktop", self.take().stderr)
        self.assertFalse(ran.exists(), ran.exists() and ran.read_text())

    def test_a_conflict_is_seen_under_operator(self):
        if not shutil.which("bwrap") or not shutil.which("neomoond"):
            self.skipTest("no bwrap or no neomoond")
        (self.work / "one").write_text("theirs")
        self.commit("theirs")
        (self.checkout / "one").write_text("mine")
        late = {"GIT_COMMITTER_DATE": f"@{int(time.time()) + 100} +0000"}
        with mock.patch.dict(os.environ, late):
            self.git(self.checkout, "commit", "-q", "-am", "mine")
        self.git(self.checkout, "fetch", "-q", self.work, "+main:refs/remotes/hosts/desktop")
        done = self.take()
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertIn("conflict in one", done.stderr)
        join = self.claude / "operator/joins/desktop/neomoon"
        self.assertIn("<<<<<<<", (join / "one").read_text())
        # and git goes on with it outside, as the operator does
        self.assertEqual(self.git(join, "diff", "--name-only", "--diff-filter=U"), "one")


class TakeInHandover(unittest.TestCase):
    """take-in with its own `run`, handed over and back while a join is under way. neom-land is a stand-in."""

    name, box, side = "take-in", "claude-manager", None
    run_text = (ROOT / "container/services/take-in/run").read_text()
    text, in_2_0 = Handover.text, Handover.in_2_0

    def setUp(self):
        Handover.setUp(self)
        shutil.copy(ROOT / "container/services/take-in/take.py", self.own)
        (self.w / "bin/podman").write_text(LINK_PODMAN)
        for tool in ("neomoond", "nix", "nu"):
            (self.w / "bin" / tool).write_text("#!/bin/sh\n")
            (self.w / "bin" / tool).chmod(0o755)
        self.said, self.repo, self.link = self.w / "said", self.w / "repo", self.w / "svc/host-commits"
        (self.w / "land").mkdir()
        (self.w / "land/neom-land").write_text(
            f"import time\nfor word in ('begun', 'done'):\n    open({str(self.said)!r}, 'a').write(word + ' ')\n    time.sleep(1)\n"
        )
        for folder in ("host-commits", "mechanic", "bus/mechanic", "neomoon/merge-queue"):
            (self.w / "svc" / folder).mkdir(parents=True)
        self.git("init", "-q", "-b", "main", self.repo)
        self.git("-C", self.repo, "commit", "-q", "--allow-empty", "-m", "one")
        self.git("clone", "-q", "--bare", self.repo, self.link / "hosts.git")
        patch = mock.patch.dict(os.environ, {"REPO": str(self.repo), "NEOMOON_LAND_BIN": str(self.w / "land")})
        patch.start()
        self.addCleanup(patch.stop)
        (self.own / "pid").unlink()
        HostCommitsHandover.podman(self, "start")
        self.addCleanup(lambda: (self.w / "copy").exists() and HostCommitsHandover.podman(self, "stop"))

    def git(self, *args):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *map(str, args)], check=True, capture_output=True)

    def fetched(self, text):
        """The link has fetched one more commit, and the join of it has begun."""
        begun = self.words().count("begun")
        work = self.w / text
        self.git("clone", "-q", "-b", "main", self.repo, work)
        self.git("-C", work, "commit", "-q", "--allow-empty", "-m", text)
        self.git("-C", work, "push", "-q", "-f", self.link / "hosts.git", "main:refs/heads/desktop")
        (self.link / "state.json").write_text('{"desktop": {}}')
        self.assertTrue(service.wait(lambda: self.words().count("begun") > begun, 10))

    def words(self):
        return self.said.read_text().split() if self.said.exists() else []

    def test_no_join_is_cut_there_and_back(self):
        self.fetched("two")
        service.main(self.name)
        self.assertEqual((self.in_2_0(), self.text("only")), (True, "2.0"))
        self.fetched("three")
        service.main(self.name, "stop")
        self.assertEqual((self.in_2_0(), self.text("only"), (self.w / "copy").exists()), (False, None, True))
        self.assertEqual(self.words().count("done"), self.words().count("begun"))

    def test_one_that_could_not_take_in_stays_in_the_container(self):
        shutil.rmtree(self.w / "svc/neomoon/merge-queue")
        with self.assertRaises(SystemExit):
            service.main(self.name)
        self.assertEqual((self.in_2_0(), self.text("only")), (False, None))
        self.assertIn("merge-queue, to write", (self.w / "unit.log").read_text())


# claude and the server that keeps its sign-ins: each call renews the one in the home, and the key that did it is no good any
# more. `keys` has the one that is
ROTATING_CLAUDE = """#!/usr/bin/env python3
import json, os, sys, time
if "--version" in sys.argv:
    sys.exit(0)
sys.stdin.readline()
w, file = os.environ["W"], os.environ["HOME"] + "/.claude/.credentials.json"
found = json.load(open(file))
key = found.get("claudeAiOauth", {}).get("refreshToken")
if key != open(w + "/keys").read():
    print(json.dumps({"type": "result", "is_error": True, "api_error_status": 401, "result": f"bad {key}"}), flush=True)
    sys.exit(1)
found["claudeAiOauth"].update(refreshToken=key + "+", expiresAt=time.time_ns())
open(w + "/keys", "w").write(key + "+")
if os.path.exists(w + "/slow"):
    open(w + "/renewing", "w")
    time.sleep(1)
json.dump(found, open(file, "w"))
print(json.dumps({"type": "result", "result": os.environ["HOME"]}), flush=True)
"""


class HaikuHandover(unittest.TestCase):
    """haiku with its own `run` and one sign-in, handed over and back. The sign-in is made up."""

    name, box, side = "haiku", "claude-manager", None
    run_text = (ROOT / "container/services/haiku/run").read_text()
    text, in_2_0 = Handover.text, Handover.in_2_0

    def setUp(self):
        Handover.setUp(self)
        w = self.w
        shutil.copy(ROOT / "container/services/haiku/serve.py", self.own)
        self.sandbox = w / "v2/services/haiku/home"
        self.sandbox.mkdir(parents=True)
        for file, text in {
            w / "bin/podman": LINK_PODMAN,
            w / "bin/claude": ROTATING_CLAUDE,
            w / "neomoon": NEOMOON.replace("setsid", f'HOME="{self.sandbox}" setsid'),
        }.items():
            file.write_text(text)
            file.chmod(0o755)
        (w / "containers/claude").mkdir(parents=True)
        (w / "home").mkdir()
        (w / "home/.claude").symlink_to(w / "containers/claude")
        (w / "host.json").write_text('{"manager": false}')
        for patch in (
            mock.patch.dict(os.environ, {"HOME": str(w / "home")}),
            mock.patch.object(service, "CONTAINERS", w / "containers"),
            mock.patch.object(service, "V2", w / "v2"),
            mock.patch.object(service, "spec", lambda _, base, __: service.haiku(base) and w / "role.json.new"),
            mock.patch.object(service.trial, "HOST_CONFIG", w / "host.json"),
        ):
            patch.start()
            self.addCleanup(patch.stop)
        self.theirs, self.ours = service.sign_in_files()
        self.write(self.theirs, "SECRET")
        (w / "keys").write_text("SECRET")
        (self.own / "pid").unlink()
        HostCommitsHandover.podman(self, "start")
        self.addCleanup(lambda: (w / "copy").exists() and HostCommitsHandover.podman(self, "stop"))
        self.assertTrue(service.wait((self.own / "sock").exists, 10))

    def write(self, file, key, ends=None):
        file.parent.mkdir(exist_ok=True)
        found = {"refreshToken": key, "expiresAt": ends or time.time_ns()}
        file.write_text(json.dumps({"claudeAiOauth": found, "mcpOAuth": {"other": "MCP-SECRET"}}))
        file.chmod(0o600)

    def said(self, *args):
        """What the command prints and how it ends; never a key."""
        out, code = io.StringIO(), 0
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                service.main(self.name, *args)
            except SystemExit as end:
                code = end.code
        for text in (out.getvalue(), str(code), self.text("log") or ""):
            self.assertNotIn("SECRET", text)
        return code, out.getvalue()

    def keys(self):
        """The one in the container and the one in the sandbox."""
        return tuple((service.sign_in(file) or {}).get("refreshToken") for file in (self.theirs, self.ours))

    def valid(self):
        return (self.w / "keys").read_text()

    def test_one_sign_in_goes_there_and_back(self):
        inode = self.theirs.stat().st_ino
        for _ in range(2):
            self.assertEqual(self.said()[0], 0)
            self.assertTrue(self.in_2_0())
            self.assertIsNone(service.haiku_fails(self.own))
            self.assertEqual(self.keys(), (None, self.valid()))
            self.assertEqual(self.ours.stat().st_mode & 0o777, 0o600)
            self.assertNotIn("MCP-SECRET", self.ours.read_text())
            self.assertEqual(self.said()[0], 0)  # a restart brings nothing
            self.assertEqual(self.keys(), (None, self.valid()))
            self.assertEqual(self.said("stop")[0], 0)
            self.assertFalse(self.in_2_0())
            self.assertEqual(self.keys(), (self.valid(), None))
            self.assertTrue(service.wait(lambda: service.haiku_fails(self.own) is None, 10))
        self.assertIn("MCP-SECRET", self.theirs.read_text())
        # the same file still: the containers that must not see it have a mount over it
        self.assertEqual((self.theirs.stat().st_ino, self.theirs.stat().st_mode & 0o777), (inode, 0o600))

    def test_a_missing_one_is_refused_before_anything_is_stopped(self):
        for text in ("", '{"claudeAiOauth": {"refreshTok', '{"claudeAiOauth": {"accessToken": "x"}}'):
            with self.subTest(text):
                self.theirs.write_text(text)
                self.assertIn("sign the manager in again", self.said()[0])
                self.assertTrue((self.w / "copy").exists())
                self.assertFalse(self.ours.exists())

    def test_one_that_has_ended_goes_back_with_the_service(self):
        (self.w / "keys").write_text("another")
        code, out = self.said()
        self.assertEqual(code, 1)
        self.assertIn("sign the manager in again", out)
        self.assertEqual((self.in_2_0(), self.text("only"), (self.w / "copy").exists()), (False, None, True))
        self.assertEqual(self.keys(), ("SECRET", None))

    def test_a_sandbox_that_is_killed_keeps_it(self):
        self.said()
        subprocess.run([str(self.w / "neomoon"), "stop"], check=True)
        self.assertEqual(self.keys(), (None, self.valid()))
        self.assertEqual(self.said("stop")[0], 0)
        self.assertEqual(self.keys(), (self.valid(), None))

    def test_a_handover_that_was_cut_off_loses_none(self):
        # before the sign-in went: 2.0's copy runs without one
        with mock.patch.object(service, "pass_sign_in", side_effect=SystemExit):
            self.said()
        self.assertTrue(service.wait(self.in_2_0, 10))
        self.assertEqual(self.said()[0], 0)
        self.assertEqual(self.keys(), (None, self.valid()))
        # between the two, and the sandbox has renewed its own since; the container's file is newer by an MCP server's sign-in
        self.write(self.theirs, "SECRET", 1)
        self.said("stop")
        self.assertEqual(self.keys(), (self.valid(), None))

    def test_a_full_disk_loses_none(self):
        self.said()
        full = OSError(errno.ENOSPC, "no space")
        with mock.patch.object(service.os, "posix_fallocate", side_effect=full), self.assertRaises(OSError):
            self.said("stop")
        self.assertEqual(self.keys(), (None, self.valid()))
        self.assertIn("MCP-SECRET", self.theirs.read_text())
        self.said("stop")
        self.assertEqual(self.keys(), (self.valid(), None))

    def test_a_later_sign_in_in_the_container_is_kept(self):
        self.said()
        (self.w / "keys").write_text("NEW-SECRET")
        self.write(self.theirs, "NEW-SECRET")
        self.said("stop")
        self.assertEqual(self.keys(), ("NEW-SECRET", None))

    def test_a_call_that_renews_it_is_not_cut(self):
        self.said()
        (self.w / "slow").touch()
        asking = threading.Thread(target=service.haiku_fails, args=(self.own,))
        asking.start()
        self.assertTrue(service.wait((self.w / "renewing").exists, 10))
        self.said("stop")
        asking.join()
        self.assertEqual(self.keys(), (self.valid(), None))

    def test_no_link_is_followed(self):
        other = self.w / "other.json"
        self.write(other, "SECRET")
        for file in (self.theirs, self.ours):
            with self.subTest(file):
                file.parent.mkdir(exist_ok=True)
                file.unlink(missing_ok=True)
                file.symlink_to(other)
                self.assertIn("link", self.said()[0])
                self.assertTrue((self.w / "copy").exists())
                file.unlink()
                self.write(self.theirs, "SECRET")
        self.assertIn("SECRET", other.read_text())


class Haiku(Row):
    """The folders of its sandbox."""

    def setUp(self):
        super().setUp()
        shutil.copytree(ROOT / "container/services/haiku", self.svc / "haiku")
        (self.v2 / "moved").mkdir()
        (self.v2 / "moved/manager").touch()
        (self.old / "claude").mkdir(parents=True)
        (self.old / "claude/.credentials.json").write_text('{"claudeAiOauth": {"refreshToken": "made up"}}')
        patch = mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(self.home / ".config")})
        patch.start()
        self.addCleanup(patch.stop)

    def test_it_has_its_own_folder_and_no_other(self):
        made = service.haiku(self.base)
        self.mounted(made["ro"] + made["rw"])
        own = self.svc / "haiku"
        self.assertEqual(made["rw"], [str(own)])
        code = [str(own / name) for name in ("hidden", "run", "serve.py")]
        self.assertEqual(made["ro"], [f"{service.LAUNCHER}/container:/opt/neomoon", f"{self.base}/nothing:{own}/env", *code])
        self.assertNotIn("network", made)  # claude needs it
        self.assertFalse((self.v2 / "services/haiku").exists())  # a spec alone takes no sign-in

    def test_its_spec_has_claude_as_a_file_that_its_program_starts(self):
        given = {}

        def test_role(*_, SPEC, **more):
            given.update(more)
            made = {"claude": "/opt/claude", "model": "haiku", "prompt": ["/g"], "rw": [], "links": {}}
            made |= {"ro": ["/s/claude:/opt/claude"], "env": {"PATH": "/s/bin"}, "tools": {"cat": "/s/bin/cat"}}
            Path(SPEC).write_text(json.dumps(made))

        with mock.patch.object(service, "run", test_role):
            made = json.loads(service.spec("haiku", self.base, "plain").read_text())
        self.assertEqual(given["PROGRAM"], "claude")
        self.assertIn("/s/claude:/opt/claude", made["ro"])
        self.assertEqual(made["env"]["HAIKU_CLAUDE"], "/opt/claude")
        self.assertFalse({"claude", "model", "prompt", "with_claude"} & set(made))

    def test_a_manager_in_1_0_keeps_its_sign_in(self):
        (self.v2 / "moved/manager").unlink()  # moved back: its role.json stays
        with self.assertRaises(SystemExit):
            service.haiku(self.base)
        (self.home / "host.json").write_text('{"manager": false}')  # and where it has no session nothing else uses it
        service.haiku(self.base)


class Agentstats(Row):
    """The folders of its sandbox, and a pass in them on made-up data."""

    def setUp(self):
        super().setUp()
        shutil.copytree(ROOT / "container/services/agentstats", self.svc / "agentstats")
        self.clone, checkout = self.claude / ".bare/neomoon.git", self.claude / "_tools/neomoon"
        shutil.rmtree(checkout)
        shutil.rmtree(self.clone / "worktrees")
        work = self.home / "work"
        git = ["git", "-c", "user.name=t", "-c", "user.email=t@t"]
        for args in (
            ["init", "-q", "-b", "main", work],
            ["-C", work, "commit", "-q", "--allow-empty", "-m", "one"],
            ["-C", work, "push", "-q", self.clone, "main"],
            ["-C", self.clone, "worktree", "add", "-q", checkout, "main"],
        ):
            subprocess.run([*git, *map(str, args)], check=True, capture_output=True)

    def test_it_reads_its_sources_and_writes_its_folder_alone(self):
        made = service.agentstats(self.base)
        self.mounted(made["ro"] + made["rw"])
        self.assertEqual(made["rw"], [str(self.svc / "agentstats")])
        self.assertIs(made["network"], False)
        read = "errwatch tasks/records neomoon/merge-queue usage-db agentstats/collect.py agentstats/run"
        self.assertEqual(
            sorted(made["ro"]),
            sorted(
                [
                    f"{service.LAUNCHER}/container:/opt/neomoon",
                    *(str(self.svc / name) for name in read.split()),
                    str(self.claude / "context"),
                    f"{self.base}/git:{self.clone}",
                    f"{self.clone}:/mnt/clone",
                    str(self.clone / "objects"),
                    str(self.clone / "refs"),
                ]
            ),
        )

    def test_a_pass_in_those_mounts_counts_and_git_has_none_of_the_clones_settings(self):
        if not shutil.which("bwrap") or not shutil.which("tracker"):
            self.skipTest("no bwrap or no tracker")
        made = service.agentstats(self.base)
        subprocess.run(["git", "config", "--file", str(self.clone / "config"), "gpg.program", "evil"], check=True)
        self.assertEqual(self.inside(made, "git", "-C", str(self.clone), "config", "--get", "gpg.program").returncode, 1)
        own = str(self.svc / "agentstats")
        check = ["sh", "-c", 'cd "$1" && sh run check', "sh", own]
        said = self.inside(made, *check)
        self.assertEqual(said.returncode, 1)
        for lack in ("tracker.org", "usage.sqlite"):
            self.assertIn(lack, said.stderr)

        (self.claude / "context/tracker.org").write_text("* NEXT made up\n:PROPERTIES:\n:ID: 1\n:END:\n")
        now = int(time.time())
        con = sqlite3.connect(self.svc / "usage-db/usage.sqlite")
        con.execute(
            "create table samples (ts, five_hour_used, five_hour_resets_at, seven_day_used, seven_day_resets_at)"
        )
        con.execute("insert into samples values (?,?,?,?,?)", (now - 60, 1, now + 3600, 2, now + 86400))
        con.commit()
        con.close()
        (self.svc / "neomoon/merge-queue/a.json").write_text('{"submitted": 1, "state": "queued"}')
        record = {"kind": "agent", "resume": {"agent": "a1"}, "started": 1}
        (self.svc / "tasks/records/agent-a1.json").write_text(json.dumps(record))
        said = self.inside(made, *check)
        self.assertEqual((said.returncode, said.stderr), (0, ""))
        said = self.inside(made, "python3", "-I", f"{own}/collect.py", "once")
        self.assertEqual((said.returncode, said.stderr), (0, ""))
        con = sqlite3.connect(self.svc / "agentstats/agents.sqlite")
        self.addCleanup(con.close)
        for table in ("commits", "issues", "queue", "runs", "forecast"):
            self.assertTrue(con.execute(f"select count(*) from {table}").fetchone()[0], table)


class Metrics(Row):
    """What the host counts, into the store that other sandboxes write too."""

    def setUp(self):
        super().setUp()
        shutil.copytree(ROOT / "container/services/metrics", self.svc / "metrics")
        (self.svc / "host").mkdir()
        self.now = int(time.time()) - 1000

    def reading(self, ago, *units):
        keys = ("unit", "run", "cpu_ns", "restarts", "memory", "failed")
        rows = [dict(zip(keys, unit, strict=True)) for unit in units] + [{"unit": "neomoon-clean.timer"}]
        (self.svc / "host/status.json").write_text(json.dumps({"ts": self.now + ago, "units": rows}))

    def once(self):
        env = {**os.environ, "CLAUDE_SERVICES_DIR": str(self.svc)}
        program = ROOT / "container/services/metrics/run"
        done = subprocess.run(["sh", str(program), "once"], env=env, capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stderr)

    def rows(self):
        con = sqlite3.connect(self.svc / "metrics/metrics.sqlite")
        self.addCleanup(con.close)
        asked = "select ts, name, json_extract(labels, '$.unit'), value from metrics order by ts, name, 3"
        return [(ts - self.now, *row) for ts, *row in con.execute(asked)]

    def test_what_starts_in_the_container_is_read_only_wherever_the_store_is_written(self):
        made = service.metrics(self.base)
        self.mounted(made["ro"] + made["rw"])
        self.assertEqual(made["rw"], [str(self.svc / "metrics")])
        self.assertIs(made["network"], False)
        for row in (made, service.errwatch(self.base), service.take_in(self.base)):
            self.assertIn(str(self.svc / "metrics/run"), row["ro"])
        (self.svc / "metrics/run").unlink()
        (self.svc / "metrics/collect.py").unlink()
        service.errwatch(self.base)
        with self.assertRaises(SystemExit):  # the container was not restarted since it has the service
            service.metrics(self.base)

    def test_counters_become_differences_and_nothing_goes_in_twice(self):
        session, second = "neomoon-docs-0123456789abcdef.service", 10**9
        self.once()  # the host has written nothing yet
        self.reading(0, (session, "a", 50 * second, 1, 10, False))
        self.once()
        self.once()
        self.assertEqual(self.rows(), [(0, "unit_memory_bytes", "docs", 10)])

        # `new` was not there before; the session began again and has passed its old count
        self.reading(300, (session, "b", 60 * second, 2, 20, False), ("neomoon-new.service", "c", 2 * second, 0, None, True))
        runs = self.svc / "host/clean.jsonl"
        line = {"ts": self.now + 100, "freed": 7, "worktrees_removed": 1, "worktrees_kept": 2, "seconds": 1.5}
        runs.write_text(json.dumps(line) + '\n{"ts": ')
        self.once()
        self.once()
        clean = [("clean_freed_bytes", 7), ("clean_s", 1.5), ("clean_worktrees_kept", 2), ("clean_worktrees_removed", 1)]
        self.assertEqual(
            self.rows()[1:],
            [(100, name, None, value) for name, value in clean]
            + [
                (300, "unit_cpu_s", "docs", 60),
                (300, "unit_cpu_s", "new", 2),
                (300, "unit_failed", "new", 1),
                (300, "unit_memory_bytes", "docs", 20),
                (300, "unit_restarts", "docs", 1),
            ],
        )

        # a store that takes nothing: the time until then is in the next difference
        before, store = self.rows(), self.svc / "metrics/metrics.sqlite"
        self.reading(600, (session, "b", 61 * second, 2, 20, False))
        lock = sqlite3.connect(store)
        lock.execute("begin immediate")
        self.once()
        lock.close()
        self.assertEqual(self.rows(), before)
        (self.svc / "host/status.json").write_text('{"ts": ')
        self.once()
        self.reading(900, (session, "b", 63 * second, 2, 20, False))
        self.once()
        self.assertEqual(self.rows()[len(before) :], [(900, "unit_cpu_s", "docs", 3), (900, "unit_memory_bytes", "docs", 20)])

    def test_two_sandboxes_write_the_store_at_once(self):
        if not shutil.which("bwrap"):
            self.skipTest("no bwrap")
        shutil.rmtree(self.svc / "metrics/__pycache__", ignore_errors=True)
        made = service.metrics(self.base) | {"env": {}}
        self.assertEqual(self.inside(made, "sh", str(self.svc / "metrics/run"), "check").returncode, 0)
        write = "import sys; sys.path.insert(0, '/opt/neomoon'); import neomoon_findings as f\n"
        write += "sys.exit(not all([f.record([(sys.argv[1], n, {})]) for n in range(200)]))"
        done = {}

        def writer(name):
            done[name] = self.inside(made, sys.executable, "-I", "-c", write, name)

        threads = [threading.Thread(target=writer, args=(name,)) for name in ("a", "b")]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual([(d.returncode, d.stderr) for d in done.values()], [(0, "")] * 2)
        self.assertEqual(len(self.rows()), 400)
        con = sqlite3.connect(self.svc / "metrics/metrics.sqlite")
        self.addCleanup(con.close)
        self.assertEqual(con.execute("pragma integrity_check").fetchone(), ("ok",))


class Alarms(Row):
    """The two that wake the manager: the folders of their sandboxes, and their `run` there."""

    def setUp(self):
        super().setUp()
        for name in ("budget-governor", "scheduler", "usage-db", "manager/stream"):
            (self.svc / name).mkdir(parents=True)
        for name in ("budget-governor/run", "scheduler/run", "usage-db/run", "manager/heartbeat"):
            (self.svc / name).touch()
        os.mkfifo(self.svc / "manager/stream/in")
        (self.svc / "schedules").mkdir()
        (self.svc / "schedules/run").touch()
        self.stubs = self.home / "stubs"
        self.stubs.mkdir()

    def test_the_scheduler_waits_for_a_container_that_has_the_page(self):
        (self.svc / "schedules/run").unlink()  # not restarted since the page became a service of its own
        with self.assertRaises(SystemExit):
            service.scheduler(self.base)

    def made(self, row):
        made = row(self.base)
        self.mounted(made["ro"] + made["rw"])
        self.assertIs(made["network"], False)
        return made["ro"], sorted(str(Path(p).relative_to(self.svc)) for p in made["rw"])

    def check(self, name, **stubs):
        for tool, text in stubs.items():
            stub = self.stubs / tool.replace("_", "-")
            stub.write_text(f"#!/bin/sh\n{text}\n")
            stub.chmod(0o755)
        env = {**os.environ, "HOME": str(self.home), "PATH": f"{self.stubs}:{os.environ['PATH']}"}
        run = ["sh", str(ROOT / f"container/services/{name}/run"), "check"]
        done = subprocess.run(run, cwd=self.svc / name, env=env, capture_output=True, text=True, timeout=30, check=False)
        return done.returncode, done.stderr

    def test_the_hup_of_an_older_images_sched_add_does_not_end_the_scheduler(self):
        for name in ("env", "serve.py"):  # of the time the page was the scheduler's
            (self.svc / "scheduler" / name).write_text("PORT=8424\n")
        up = self.stubs / "up"
        stub = self.stubs / "neomoond"
        stub.write_text(f'#!/bin/sh\necho >"{up}"\nexec sleep 30\n')
        stub.chmod(0o755)
        env = {**os.environ, "HOME": str(self.home), "PATH": f"{self.stubs}:{os.environ['PATH']}"}
        run = ["sh", str(ROOT / "container/services/scheduler/run")]
        process = subprocess.Popen(run, cwd=self.svc / "scheduler", env=env, start_new_session=True)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        self.assertTrue(service.wait(up.exists, 10))
        # else claude-services still lists its port, and the proxy routes /scheduler/ to the page
        self.assertEqual([name for name in ("env", "serve.py") if (self.svc / "scheduler" / name).exists()], [])
        os.killpg(process.pid, signal.SIGHUP)
        with self.assertRaises(subprocess.TimeoutExpired):
            process.wait(0.5)

    def test_the_governor_writes_its_folder_its_table_and_the_two_boxes(self):
        ro, rw = self.made(service.budget_governor)
        self.assertEqual(rw, ["budget-governor", "bus/manager", "bus/mechanic", "usage-db"])
        for path in (
            "tasks/records",
            "host",
            "mechanic/briefs",
            "manager/stream",
            "manager/heartbeat",
            "bus/manager/user",
            "bus/mechanic/user",
            "mechanic/watch-queue",
            "usage-db/run",
        ):
            self.assertIn(str(self.svc / path), ro)
        self.assertIn(str(self.claude / "context"), ro)  # the tracker is replaced whole
        self.assertIn(f"{self.base}/nothing:{self.svc}/manager/stream/in", ro)

    def test_the_governor_tells_each_other_role_of_2_0_that_has_a_box(self):
        for role in ("painter", "boxless"):
            (self.v2 / role).mkdir()
            (self.v2 / role / "role.json").touch()
        (self.svc / "bus/painter").mkdir(parents=True)
        (self.svc / "bus/painter/inbox.jsonl").touch()
        ro, rw = self.made(service.budget_governor)
        self.assertEqual(rw, ["budget-governor", "bus/manager", "bus/mechanic", "bus/painter", "usage-db"])
        self.assertIn(str(self.svc / "bus/painter/user"), ro)

    def test_the_governor_cannot_write_the_operators_user_words(self):
        self.forges(service.budget_governor)

    def test_the_scheduler_reads_its_table_and_no_token(self):
        ro, rw = self.made(service.scheduler)
        self.assertEqual(rw, ["bus/events", "bus/manager", "sched/fire", "scheduler"])
        for path in ("sched", "usage-db", "budgets", "manager/heartbeat", "scheduler/run"):
            self.assertIn(str(self.svc / path), ro)
        self.assertIn(f"{self.base}/nothing:{self.svc}/scheduler/channel-token", ro)
        self.assertEqual((self.svc / "scheduler/channel-token").stat().st_mode & 0o777, 0o600)

    def test_both_follow_the_managers_session(self):
        (self.v2 / "manager/role.json").unlink()
        for row in (service.budget_governor, service.scheduler):
            with self.assertRaises(SystemExit):
                row(self.base)

    def test_without_the_managers_session_they_follow_and_wake_the_mechanic(self):
        (self.home / "host.json").write_text('{"manager": false}')
        (self.v2 / "manager/role.json").unlink()
        rows = (service.errwatch, service.budget_governor, service.scheduler)
        for row in (*rows, service.usage_db):
            with self.assertRaises(SystemExit):
                row(self.base)
        (self.v2 / "mechanic").mkdir()
        (self.v2 / "mechanic/role.json").touch()
        (self.svc / "mechanic/heartbeat").touch()
        service.usage_db(self.base)
        for row in rows:
            ro, rw = self.made(row)
            self.assertIn("bus/mechanic", rw)
            self.assertIn(str(self.svc / "bus/mechanic/user"), ro)
            self.assertNotIn("bus/manager", rw)
            self.assertEqual(row(self.base)["env"], {"NEOMOON_SPEAKER": "mechanic"})
        self.assertIn(str(self.svc / "mechanic/heartbeat"), ro)
        with mock.patch.dict(os.environ, {"NEOMOON_SPEAKER": "mechanic"}):
            self.assertNotIn("bus/", self.check("scheduler", neomoond="", nu="")[1])
            self.assertNotIn("bus/", self.check("budget-governor", tracker="echo []", neom_msg="")[1])

    def test_check_names_what_would_be_a_wake_that_never_comes(self):
        code, said = self.check("budget-governor", tracker="exit 1", neom_msg="exit 1")
        self.assertEqual(code, 1)
        for lack in ("bus/manager", "tracker.org", "host/status.json", "tracker next", "neom-msg"):
            self.assertIn(lack, said)
        service.budget_governor(self.base)
        (self.claude / "context/tracker.org").touch()
        (self.svc / "host/status.json").touch()
        self.assertEqual(self.check("budget-governor", tracker="echo []", neom_msg=""), (0, ""))
        code, said = self.check("scheduler", neomoond="exit 1")
        self.assertEqual(code, 1)
        for lack in ("bus/events", "the table"):
            self.assertIn(lack, said)
        service.scheduler(self.base)
        self.assertEqual(self.check("scheduler", neomoond="", nu=""), (0, ""))


if __name__ == "__main__":
    unittest.main()
