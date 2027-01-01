"""Tests of container/services/errwatch/watch.py (one scan) with a stub `neom-msg`."""

import isolate  # noqa: F401, I001
import json
import os
import sqlite3
import subprocess
import tempfile
import time
import unittest
from datetime import datetime, timezone
from pathlib import Path

WATCH = Path(__file__).resolve().parents[2] / "container/services/errwatch/watch.py"


class ErrwatchTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        self.msg = self.root / "msg"
        self.msg.write_text(f'#!/bin/sh\n[ "$2" = manager ] || set -- "$1" "$2" "$2 $3" "$4"\nprintf "%s|%s\\n" "$3" "$4" >>"{self.root}/bus.log"\n')
        self.msg.chmod(0o755)
        for d in ("host", "emacs", "svc"):
            (self.root / d).mkdir()
        (self.root / "svc/log").write_text("old\n")
        (self.root / "emacs/errors.jsonl").write_text("")

    def record(self, aid, title, state):
        """An agent task record whose transcript is proj/p/S/subagents/agent-<aid>.jsonl."""
        records = self.root / "tasks/records"
        records.mkdir(parents=True, exist_ok=True)
        resume = {"agent": aid, "transcript": str(self.root / f"proj/p/S/subagents/agent-{aid}.jsonl")}
        (records / f"agent-{aid}.json").write_text(json.dumps(
            {"id": f"agent-{aid}", "kind": "agent", "title": title, "state": state, "resume": resume}))

    def scan(self):
        env = {
            **os.environ,
            "NEOMOON_SERVICES": str(self.root),
            "NEOMOON_MSG": str(self.msg),
            "NEOMOON_REPO": str(self.root / "repo"),
            "NEOMOON_STATES": str(self.root / "mnt"),
        }
        subprocess.run(["python3", "-I", str(WATCH)], env=env, check=True)
        bus = self.root / "bus.log"
        return bus.read_text().splitlines() if bus.exists() else []

    def append(self, path, text):
        with (self.root / path).open("a") as f:
            f.write(text)

    def test_sources_batch_into_one_alarm(self):
        self.scan()  # offsets start at the end
        (self.root / "host/status.json").write_text(
            json.dumps({"journal": ["2026-11-29T10:00:00-0500 box homun-host[12]: boom 7"]})
        )
        self.append("svc/log", "Traceback\nValueError: x\nclaude-services: exit 1 now\n")
        self.append("emacs/errors.jsonl", self.rec("timer", "f", "bad") + self.rec("warning", "g", "meh"))
        out = self.scan()
        self.assertEqual(len(out), 1)
        self.assertTrue(out[0].startswith("error|3 new errors: journal: "))
        self.assertIn("svc exited 1", out[0])
        self.assertIn("ValueError", out[0])
        self.append("svc/log", "claude-services: exit 1 later\nclaude-services: exit -1 stop\n")
        self.assertEqual(len(self.scan()), 1)
        state = json.loads((self.root / "errwatch/state.json").read_text())
        self.assertEqual([e["count"] for e in state["seen"].values() if e["source"] == "service"], [2])

    def test_an_editors_error_goes_to_the_mechanic_while_it_is_up(self):
        self.scan()
        (self.root / "mechanic").mkdir()
        beat = self.root / "mechanic/heartbeat"
        beat.write_text("")
        self.append("emacs/errors.jsonl", self.rec("fallback", "f", "no font\nhere") + self.rec("timer", "h", "late"))
        self.append("svc/log", "claude-services: exit 1 now\n")
        out = self.scan()
        self.assertEqual(len(out), 2)  # one wake for both of the editor's; the service's stays the manager's
        self.assertRegex(out[0], r"^mechanic repair\|errwatch: \[error: \w+\] fallback f: no font here \| \[error: \w+\] timer h: late$")
        self.assertRegex(out[1], r"^error\|1 new error: service: ")
        os.utime(beat, (1, 1))  # it is down: the manager hears it
        self.append("emacs/errors.jsonl", self.rec("timer", "g", "other"))
        self.assertRegex(self.scan()[-1], r"^error\|.*other")
        beat.touch()  # up, but its box takes nothing
        self.msg.write_text(self.msg.read_text() + '[ "$2" != mechanic ] || echo "neom-msg: could not deliver" >&2\n')
        self.append("emacs/errors.jsonl", self.rec("timer", "i", "third"))
        self.assertRegex(self.scan()[-1], r"^error\|.*third")

    def test_check_names_what_a_pass_would_take_as_quiet(self):
        def check():
            env = {**os.environ, "NEOMOON_SERVICES": str(self.root), "NEOMOON_MSG": str(self.msg), "NEOMOON_REPO": str(repo)}
            run = WATCH.with_name("run")
            return subprocess.run(["sh", str(run), "check"], env=env, capture_output=True, text=True, check=False)

        repo = self.root / "repo"
        for d in ("errwatch", "bus/manager", "bus/mechanic", "metrics"):
            (self.root / d).mkdir(parents=True)
        (self.root / "host/status.json").write_text("{}")
        said = check()
        self.assertEqual((said.returncode, said.stderr.count("git: ")), (1, 1), said.stderr)
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        me = ["-c", "user.name=t", "-c", "user.email=t@t"]
        subprocess.run(["git", "-C", str(repo), *me, "commit", "-q", "--allow-empty", "-m", "x"], check=True)
        self.assertEqual(check().returncode, 0, check().stderr)
        self.assertFalse((self.root / "errwatch/state.json").exists())  # it only looks
        (self.root / "host/status.json").unlink()
        self.assertIn("host/status.json", check().stderr)

    def test_first_pass_takes_backlog_as_seen(self):
        (self.root / "host/status.json").write_text(json.dumps({"journal": ["old boom"]}))
        self.assertEqual(self.scan(), [])
        self.assertEqual(self.scan(), [])

    def test_user_signals_dropped_and_foreign_commands_warn(self):
        self.scan()
        self.append(
            "emacs/errors.jsonl",
            self.rec("command", "evil-line-move", "Beginning of buffer")
            + self.rec("command", "x", "end-of-buffer")
            + self.rec("command", "lsp-organize-imports", "Wrong type argument: commandp, x")
            + self.rec("command", "neomoon-a", "Wrong type argument: stringp, nil", "/h/container/emacs-next/neomoon-a.el"),
        )
        out = self.scan()
        self.assertEqual(len(out), 1)
        self.assertIn("1 new error: emacs: command neomoon-a", out[0])
        state = json.loads((self.root / "errwatch/state.json").read_text())
        self.assertEqual(sorted(e["warning"] for e in state["seen"].values()), [False, True])

    def state(self):
        return json.loads((self.root / "errwatch/state.json").read_text())

    def test_noise_purged_and_ids_given(self):
        self.scan()
        self.append("emacs/errors.jsonl", self.rec("timer", "f", "bad 1"))
        self.scan()
        state = self.state()
        state["seen"]["emacs:command byte-code: error: \"Non-character input-event\""] = {
            "source": "emacs", "line": "command byte-code: error: \"Non-character input-event\"",
            "last": 1, "count": 1, "sent": True}
        (self.root / "errwatch/state.json").write_text(json.dumps(state))
        self.append("emacs/errors.jsonl", self.rec("command", "apply", 'Search failed: "x"'))
        self.scan()
        seen = list(self.state()["seen"].values())
        self.assertEqual([e["line"] for e in seen], ["timer f: bad 1"])
        self.assertRegex(seen[0]["id"], r"^[0-9a-f]{6}$")

    def test_resolved_by_commit_line_and_cli(self):
        repo = self.root / "repo"
        git = ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t"]
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "fix x\n\nfixes-error: abc123"], check=True)
        self.scan()
        self.assertEqual(list(self.state()["resolved"]), ["abc123"])
        subprocess.run(["python3", "-I", str(WATCH), "resolve", "def456", "1234567"],
                       env={**os.environ, "NEOMOON_SERVICES": str(self.root)}, check=True)
        self.assertEqual(self.state()["resolved"]["def456"]["commit"], "1234567")
        self.scan()
        self.assertEqual(sorted(self.state()["resolved"]), ["abc123", "def456"])

    def test_variants_of_one_error_are_one_entry(self):
        self.scan()
        ht = "#s(hash-table test equal data (\"error\" \"TimeoutExpired: timed out after %d seconds\"))"
        self.append(
            "emacs/errors.jsonl",
            self.rec("sentinel", "unknown", "wrong-type-argument: sequencep, " + ht % 15)
            + self.rec("timer", "claude-dashboard--tick", "wrong-type-argument: sequencep, " + ht % 16)
            + self.rec("command", "f", "Args out of range: #<marker at 139260 in *b 1*>, 7")
            + self.rec("command", "f", "Args out of range: #<marker at 5 in *b 2*>, 9")
            + self.rec("timer", "#[nil ((a 1)) ((x . #<buffer q>))]", "boom 1")
            + self.rec("timer", "#[nil ((a 2)) ((x . #<buffer r>))]", "boom 2"),
        )
        self.scan()
        self.assertEqual(sorted(e["count"] for e in self.state()["seen"].values()), [2, 2, 2])

    def test_sigterm_exits_are_info_unless_a_crash_loop(self):
        self.scan()
        self.append("svc/log", "claude-services: exit 143 stop\n")
        self.assertEqual(self.scan(), [])
        (e,) = self.state()["seen"].values()
        self.assertTrue(e["warning"])
        self.append("svc/log", "claude-services: exit 15 a\nclaude-services: exit 15 b\n")
        out = self.scan()
        self.assertEqual(len(out), 1)
        self.assertIn("svc exited 143", out[0])

    def test_a_deliberate_restart_is_not_an_exit(self):
        self.scan()
        for _ in range(4):
            self.append("svc/log", "svc: source changed, restarting to rebuild\nTerminated\nclaude-services: exit 143 t\n")
        self.assertEqual(self.scan(), [])
        self.assertEqual(self.state()["seen"], {})

    def test_old_sigterm_entries_are_reclassified(self):
        e = self.put("svc exited 15", 60, source="service", warning=False)
        self.assertTrue(e["warning"])

    def put(self, line, age, source="emacs", **extra):
        """An entry last seen AGE seconds ago, in the state file."""
        self.scan()
        state = self.state()
        now = time.time()
        state["seen"][f"{source}:{line}"] = {"source": source, "line": line, "lines": [], "first": now - age,
                                             "last": now - age, "count": 1, "sent": True, **extra}
        (self.root / "errwatch/state.json").write_text(json.dumps(state))
        self.scan()
        return next(e for e in self.state()["seen"].values() if e["line"] == line)

    def age_history(self, secs):
        """Every entry's times (last seen, history) SECS older."""
        state = self.state()
        for e in state["seen"].values():
            e["last"] -= secs
            for h in e["history"]:
                h[1] -= secs
        (self.root / "errwatch/state.json").write_text(json.dumps(state))

    def commit(self, path, text, age):
        repo = self.root / "repo"
        if not repo.exists():
            subprocess.run(["git", "init", "-q", str(repo)], check=True)
        (repo / path).parent.mkdir(parents=True, exist_ok=True)
        (repo / path).write_text(text)
        when = str(int(time.time() - age))
        env = {**os.environ, "GIT_COMMITTER_DATE": when, "GIT_AUTHOR_DATE": when}
        subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t",
                        "commit", "-q", "-m", "change"], env=env, check=True)

    def test_a_record_has_a_state_and_a_history(self):
        e = self.put("timer f: bad", 60)
        self.assertEqual(e["state"], "tracked")
        self.assertEqual([h[0] for h in e["history"]], ["tracked"])

    def test_a_fix_commit_line_resolves_with_its_commit(self):
        e = self.put("timer f: bad", 3600)
        subprocess.run(["git", "init", "-q", str(self.root / "repo")], check=True)
        subprocess.run(["git", "-C", str(self.root / "repo"), "-c", "user.name=t", "-c", "user.email=t@t",
                        "commit", "-q", "--allow-empty", "-m", f"fix\n\nfixes-error: {e['id']}"], check=True)
        self.scan()
        e = next(iter(self.state()["seen"].values()))
        self.assertEqual(e["state"], "resolved")
        self.assertIn("fixed by", e["history"][-1][2])

    def test_a_landed_change_of_the_source_is_fixing_then_resolved(self):
        self.commit("container/emacs-next/neomoon-a.el", "(defun neomoon-a ())\n", 60)
        e = self.put("timer neomoon-a: bad", 3600)
        self.assertEqual(e["state"], "fixing")
        self.assertIn("fixed?", e["history"][-1][2])
        self.commit("container/emacs-next/neomoon-a.el", "(defun neomoon-a (x))\n", 1200)  # 20 min ago: quiet since
        self.scan()
        e = next(iter(self.state()["seen"].values()))
        self.assertEqual(e["state"], "resolved")
        self.assertRegex(e["history"][-1][2], r"[0-9a-f]{7,} changed container/emacs-next/neomoon-a.el")

    def test_an_error_after_the_change_is_not_fixed_by_it(self):
        self.commit("container/emacs-next/neomoon-a.el", "(defun neomoon-a ())\n", 1800)
        e = self.put("timer neomoon-a: bad", 600)
        self.assertEqual(e["state"], "tracked")

    def test_a_service_error_follows_its_directory(self):
        self.commit("container/services/svc/run", "exec x\\n", 1800)
        e = self.put("svc exited 1", 7200, source="service")
        self.assertEqual(e["state"], "resolved")

    def test_unseen_a_day_is_resolved_by_age_and_reopens_on_return(self):
        e = self.put("timer f: bad", 25 * 3600)
        self.assertEqual(e["state"], "resolved")
        self.assertRegex(e["history"][-1][2], r"unseen 25 h")
        self.age_history(3600)
        self.append("emacs/errors.jsonl", self.rec("timer", "f", "bad"))
        self.scan()
        e = next(iter(self.state()["seen"].values()))
        self.assertEqual([h[0] for h in e["history"]][-2:], ["resolved", "tracked"])

    def test_a_workaround_is_never_resolved_by_age_only(self):
        e = self.put("timer f: bad", 60)
        subprocess.run(["python3", "-I", str(WATCH), "workaround", e["id"], "reloaded f.el by hand"],
                       env={**os.environ, "NEOMOON_SERVICES": str(self.root)}, check=True)
        self.age_history(30 * 3600)
        self.scan()
        (e,) = self.state()["seen"].values()
        self.assertEqual(e["state"], "workaround")
        self.assertEqual(e["history"][-1][2], "reloaded f.el by hand")

    def test_triage_marks_an_error_triaged_until_it_is_fixed(self):
        e = self.put("timer f: bad", 60)
        subprocess.run(["python3", "-I", str(WATCH), "triage", e["id"], "needs a real fix"],
                       env={**os.environ, "NEOMOON_SERVICES": str(self.root)}, check=True)
        self.scan()
        (e,) = self.state()["seen"].values()
        self.assertEqual(e["state"], "triaged")
        self.assertEqual(e["history"][-1][2], "needs a real fix")

    def test_a_workaround_resolves_on_a_landed_change_that_stays_quiet(self):
        self.commit("container/emacs-next/neomoon-a.el", "(defun neomoon-a ())\n", 1200)
        e = self.put("timer neomoon-a: bad", 3600, state="workaround",
                     history=[["workaround", time.time() - 7200, "set by hand"]])
        self.assertEqual(e["state"], "resolved")
        self.assertIn("changed container/emacs-next/neomoon-a.el", e["history"][-1][2])

    def test_resolved_for_a_week_moves_to_the_archive(self):
        self.put("timer f: bad", 25 * 3600)
        self.age_history(8 * 86400)
        self.scan()
        self.assertEqual(self.state()["seen"], {})
        (row,) = [json.loads(ln) for ln in (self.root / "errwatch/archive.jsonl").read_text().splitlines()]
        self.assertEqual(row["state"], "archived")
        self.assertEqual(row["history"][-1][0], "archived")

    def test_old_keys_merge_keeping_the_busiest_id(self):
        self.scan()
        old = lambda n, i: {"source": "emacs", "line": f"timer f: bad {n}", "lines": [], "first": 1,
                            "last": time.time() - 60 + n, "count": n, "sent": True, "id": i}
        state = self.state()
        state["seen"] = {"emacs:timer f: bad 1": old(1, "aaaaaa"), "emacs:timer f: bad 2": old(2, "bbbbbb")}
        (self.root / "errwatch/state.json").write_text(json.dumps(state))
        self.scan()
        (e,) = self.state()["seen"].values()
        self.assertEqual((e["count"], e["id"]), (3, "bbbbbb"))

    def rec(self, kind, source, message, file=None, count=1):
        self.clock = getattr(self, "clock", 1_800_000_000) + 1
        ts = datetime.fromtimestamp(self.clock, timezone.utc).isoformat()
        return json.dumps({"ts": ts, "kind": kind, "source": source, "message": message, "file": file, "count": count}) + "\n"

    def test_trimmed_file_is_not_recounted(self):
        old = self.rec("timer", "f", "bad")
        self.append("emacs/errors.jsonl", old)
        self.scan()
        new = self.rec("timer", "f", "bad")
        self.append("emacs/errors.jsonl", new)
        self.scan()
        (self.root / "emacs/errors.jsonl").write_text(new)  # trimmed: smaller than the old offset
        self.scan()
        state = json.loads((self.root / "errwatch/state.json").read_text())
        self.assertEqual([e["count"] for e in state["seen"].values()], [1])

    def test_a_slow_redraw_is_news_at_its_tenth_time(self):
        self.append("emacs/errors.jsonl", self.rec("timer", "f", "bad"))
        self.scan()
        for count, alarms in ((1, 0), (10, 1), (100, 1)):  # so far
            self.append("emacs/errors.jsonl", self.rec("slow-flush", "view", f"a flush took 10{count} ms", count=count))
            self.assertEqual(len([x for x in self.scan() if "slow-flush" in x]), alarms, count)

    def test_a_short_stall_is_news_only_when_it_names_something(self):
        self.append("emacs/errors.jsonl", self.rec("timer", "f", "bad"))
        self.scan()
        clock = "neomoon-heal-stall 0.0s"
        for slowest, alarms in (("none", 0), (clock, 0), (clock + ", top: f", 1), ("view 0.6s", 2)):  # so far
            self.append("emacs/errors.jsonl", self.rec("stall", "neomoon-heal-stall", f"stall of 0.7s, slowest run: {slowest}"))
            self.assertEqual(len([x for x in self.scan() if "stall of" in x]), alarms, slowest)

    def test_agent_stall_once_per_episode(self):
        sub = self.root / "proj/p/S/subagents"
        sub.mkdir(parents=True)
        self.record("a1", "Do x", "running")
        self.record("a2", "Done", "done")
        t = sub / "agent-a1.jsonl"
        t.write_text(json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": "hi"}]}}) + "\n")
        (sub / "agent-a2.jsonl").write_text("{}\n")
        self.assertEqual([x for x in self.scan() if x.startswith("agent-stall")], [])
        old = __import__("time").time() - 400
        os.utime(t, (old, old))
        out = [x for x in self.scan() if x.startswith("agent-stall")]
        self.assertEqual(len(out), 1)
        self.assertIn("a1 (Do x)", out[0])
        self.assertEqual([x for x in self.scan() if x.startswith("agent-stall")], out)  # no new one
        old += 5
        os.utime(t, (old, old))  # new write, still stalled: a new episode
        self.assertEqual(len([x for x in self.scan() if x.startswith("agent-stall")]), 2)

    def test_a_2_0_agent_stalls_unless_its_command_runs(self):
        """Its processes are not to be seen from here: the session's stream says which commands run."""
        sub = self.root / "mnt/manager-claude/projects/p/S/subagents"
        sub.mkdir(parents=True)
        t = sub / "agent-a1.jsonl"
        call = {"type": "tool_use", "id": "x", "name": "Bash", "input": {"command": "cargo test"}}
        t.write_text(json.dumps({"type": "assistant", "message": {"content": [call]}}) + "\n")
        now = time.time()
        os.utime(t, (now - 600, now - 600))
        started = {"type": "system", "subtype": "task_started", "copied": [1, 0], "at": now - 600}
        (self.root / "manager/stream").mkdir(parents=True)
        (self.root / "manager/heartbeat").touch()
        write = lambda e: self.append("manager/stream/stream.jsonl", json.dumps(e, separators=(",", ":")) + "\n")
        write({**started, "task_id": "a1", "task_type": "local_agent", "description": "Do x"})
        write({**started, "task_id": "b1", "task_type": "local_bash", "tool_use_id": "x"})
        stalls = lambda: [x for x in self.scan() if x.startswith("agent-stall")]
        self.assertEqual(stalls(), [])
        write({"type": "system", "subtype": "task_notification", "copied": [1, 0], "task_id": "b1"})
        out = stalls()
        self.assertEqual(len(out), 1)
        self.assertIn("a1 (Do x): pending Bash call", out[0])

    def test_an_agent_waiting_to_land_is_not_stalled(self):
        sub = self.root / "proj/p/S/subagents"
        sub.mkdir(parents=True)
        self.record("a1", "d", "running")
        t = sub / "agent-a1.jsonl"
        call = {"type": "tool_use", "id": "x", "name": "Bash", "input": {"command": "bin/neom-land feature/x ~/w wait 7200 as manager"}}
        t.write_text(json.dumps({"type": "assistant", "message": {"content": [call]}}) + "\n")
        mq = self.root / "neomoon/merge-queue"
        mq.mkdir(parents=True)
        old = __import__("time").time() - 3600
        os.utime(t, (old, old))
        stalls = lambda: [x for x in self.scan() if x.startswith("agent-stall")]
        self.assertEqual(len(stalls()), 1)  # no entry for its branch: stalled
        (mq / "1-1.json").write_text(json.dumps({"branch": "feature/x", "state": "queued"}))
        os.utime(t, (old - 5, old - 5))  # a new episode
        self.assertEqual(len(stalls()), 1)  # still only the first alarm
        call = {"type": "tool_use", "id": "y", "name": "mcp__git__neom_land", "input": {"branch": "feature/x"}}
        t.write_text(json.dumps({"type": "assistant", "message": {"content": [call]}}) + "\n")
        os.utime(t, (old - 10, old - 10))  # the git tool's call waits the same way
        self.assertEqual(len(stalls()), 1)

    def test_pending_tool_call_waits_sooner(self):
        sub = self.root / "proj/p/S/subagents"
        sub.mkdir(parents=True)
        self.record("a1", "d", "running")
        t = sub / "agent-a1.jsonl"
        t.write_text(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "x"}]}}) + "\n")
        # An open tool call waits 4 minutes (builds take 2 and more), a quiet transcript 5
        old = __import__("time").time() - 120
        os.utime(t, (old, old))
        self.assertEqual([x for x in self.scan() if x.startswith("agent-stall")], [])
        old -= 140
        os.utime(t, (old, old))
        out = [x for x in self.scan() if x.startswith("agent-stall")]
        self.assertEqual(len(out), 1)
        self.assertIn("no live process", out[0])

    def test_calls_behind_a_foreground_subagent_are_not_stalled(self):
        sub = self.root / "proj/p/S/subagents"
        sub.mkdir(parents=True)
        self.record("a1", "d", "running")
        self.record("a2", "child", "running")
        t = sub / "agent-a1.jsonl"
        use = lambda i, name, **args: {"type": "assistant", "message": {"id": "m1", "content": [
            {"type": "tool_use", "id": i, "name": name, "input": args}]}}
        rows = [use("u0", "Read"), use("u1", "Agent", prompt="x"), use("u2", "Bash", command="cd x && curl y"),
                {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "u0"}]}}]
        t.write_text("".join(json.dumps(r) + "\n" for r in rows))
        (sub / "agent-a2.jsonl").write_text("{}\n")
        (sub / "agent-a2.meta.json").write_text(json.dumps({"toolUseId": "u1"}))
        old = time.time() - 1000
        os.utime(t, (old, old))
        self.assertEqual(self.load_watch().pending_call(t)["id"], "u1")
        stalls = lambda: [x for x in self.scan() if x.startswith("agent-stall")]
        self.assertEqual(stalls(), [])
        self.record("a2", "child", "done")  # its subagent is gone and the call still open
        self.assertIn("pending Agent call", "".join(stalls()))

    def fake_proc(self, command, ticks, start=100, snapshot=True):
        """A /proc with a bash -c tree for `command`: root 10 (idle) and its child 11 (rustc)."""
        proc = self.root / "fakeproc"
        (proc / "10").mkdir(parents=True, exist_ok=True)
        (proc / "11").mkdir(exist_ok=True)
        quoted = command.replace("'", "'\"'\"'")
        snap = "source /h/.claude/shell-snapshots/s.sh && eval '" + quoted + "'" if snapshot else command
        (proc / "10/cmdline").write_bytes(("bash\0-c\0" + snap).encode())
        (proc / "11/cmdline").write_bytes(b"rustc\0x")
        (proc / "stat").write_text(f"btime {int(time.time()) - 10000}\n")
        for pid, ppid, name, t, st in ((10, 1, "bash", 0, start), (11, 10, "rustc", ticks, start)):
            f = [str(ppid), "0", "0", "0", "0", "0", "0", "0", "0", "0", str(t), "0", "0", "0", "0", "0", "0", "0", str(st)]
            (proc / str(pid) / "stat").write_text(f"{pid} ({name}) S " + " ".join(f) + "\n")
        return proc

    def load_watch(self):
        from loadbin import load
        m = load("errwatch_watch", WATCH)
        return m

    def test_triage_busy_when_the_process_tree_uses_cpu(self):
        w = self.load_watch()
        cmd = "cargo build 'x y'"
        proc = self.fake_proc(cmd, 5, start=100)
        call = {"name": "Bash", "input": {"command": cmd}}

        def bump(_):  # the child used CPU during the nap
            p = proc / "11/stat"
            p.write_text(p.read_text().replace(" 5 ", " 50 ", 1))

        real = w.time.sleep
        w.time.sleep = bump
        self.addCleanup(setattr, w.time, "sleep", real)
        kind, text, secs = w.triage(call, proc, 0)
        self.assertEqual(kind, "busy")
        self.assertIn("building: rustc (cargo build)", text)
        self.assertGreater(secs, 9000)

    def test_a_backgrounded_build_is_waited_on_not_idle(self):
        w = self.load_watch()
        cmd = "cargo build --target wasm32"
        t = self.root / "agent.jsonl"
        use = {"type": "tool_use", "id": "u1", "name": "Bash", "input": {"command": cmd, "run_in_background": True}}
        res = {"type": "tool_result", "tool_use_id": "u1", "content": "Command running in background with ID: bx1. Output is"}
        rows = [{"type": "assistant", "message": {"content": [use]}}, {"type": "user", "message": {"content": [res]}}]
        t.write_text("".join(json.dumps(r) + "\n" for r in rows))
        self.assertEqual(w.background_calls(t), [use])
        self.assertIsNone(w.pending_call(t))  # the result came back at once: not pending
        proc = self.fake_proc(cmd, 5)

        def bump(_):
            p = proc / "11/stat"
            p.write_text(p.read_text().replace(" 5 ", " 50 ", 1))

        real = w.time.sleep
        w.time.sleep = bump
        self.addCleanup(setattr, w.time, "sleep", real)
        kind, text, _ = w.triage(None, proc, 0, None, w.background_calls(t))
        self.assertEqual(kind, "bg")
        self.assertIn("waiting on background: rustc (cargo build)", text)
        note = {"type": "user", "message": {"content": "<task-notification><task-id>bx1</task-id></task-notification>"}}
        with t.open("a") as f:
            f.write(json.dumps(note) + "\n")
        self.assertEqual(w.background_calls(t), [])  # it finished: no longer waited on

    def stat(self, proc, pid, ppid, name, ticks=0, cticks=0, start=100):
        (proc / str(pid)).mkdir(parents=True, exist_ok=True)
        f = [str(ppid), "0", "0", "0", "0", "0", "0", "0", "0", "0", str(ticks), "0", str(cticks), "0", "0", "0", "0", "0", str(start)]
        (proc / str(pid) / "stat").write_text(f"{pid} ({name}) S " + " ".join(f) + "\n")

    def test_work_under_wrappers_counts_even_when_its_processes_come_and_go(self):
        w = self.load_watch()
        cmd = "nix develop -c cargo build"
        proc = self.fake_proc(cmd, 0)  # 10 bash (root), 11 child
        for pid, ppid, name in ((11, 10, "nix"), (12, 11, "bash"), (13, 12, "cargo")):
            self.stat(proc, pid, ppid, name)
            (proc / str(pid) / "cmdline").write_bytes(name.encode())
        (proc / "stat").write_text(f"btime {int(time.time()) - 10000}\n")

        def churn(_):  # cargo reaped a finished rustc and started a new one during the nap
            self.stat(proc, 13, 12, "cargo", cticks=30)
            self.stat(proc, 14, 13, "rustc", ticks=20)
            (proc / "14/cmdline").write_bytes(b"rustc")

        real = w.time.sleep
        w.time.sleep = churn
        self.addCleanup(setattr, w.time, "sleep", real)
        kind, text, _ = w.triage({"name": "Bash", "input": {"command": cmd}}, proc, 0)
        self.assertEqual(kind, "busy")
        self.assertIn("rustc", text)

    def test_a_dead_call_still_alarms_with_idle_wrappers(self):
        w = self.load_watch()
        w.time.sleep = lambda _: None
        cmd = "nix develop -c cargo build"
        proc = self.fake_proc(cmd, 0)
        self.stat(proc, 12, 11, "cargo")
        (proc / "12/cmdline").write_bytes(b"cargo")
        self.assertEqual(w.triage({"name": "Bash", "input": {"command": cmd}}, proc, 0)[0], "dead")

    def test_triage_dead_without_cpu_or_process_idle_without_call(self):
        w = self.load_watch()
        w.time.sleep = lambda _: None
        cmd = "cargo build"
        proc = self.fake_proc(cmd, 5)
        self.assertEqual(w.triage({"name": "Bash", "input": {"command": cmd}}, proc, 0)[0], "dead")  # no CPU
        self.assertEqual(w.triage({"name": "Bash", "input": {"command": "other"}}, proc, 0)[0], "dead")  # no process
        self.assertEqual(w.triage({"name": "Task", "input": {}}, proc, 0)[0], "dead")
        self.assertEqual(w.triage(None, proc, 0)[0], "idle")

    def test_a_call_queued_on_a_lock_is_not_a_permission_prompt(self):
        w = self.load_watch()
        w.time.sleep = lambda _: None
        cmd = "neom-turn -- cargo test"
        kind, text, _ = w.triage({"name": "Bash", "input": {"command": cmd}}, self.fake_proc(cmd, 5), 0)
        self.assertEqual(kind, "busy")
        self.assertIn("lock", text)

    def test_a_foreground_poll_loop_is_named_not_a_permission_prompt(self):
        w = self.load_watch()
        w.time.sleep = lambda _: None
        cmd = "for i in 1 2; do grep x log; sleep 10; done"
        proc = self.fake_proc(cmd, 5, start=100)
        kind, text, secs = w.triage({"name": "Bash", "input": {"command": cmd}}, proc, 0)
        self.assertEqual(kind, "poll")
        self.assertGreater(secs, 9000)
        tail = "timeout 590 tail -f log | grep -m1 ok"
        self.assertEqual(w.triage({"name": "Bash", "input": {"command": tail}}, self.fake_proc(tail, 5), 0)[0], "poll")
        plain = "cargo build"
        self.assertEqual(w.triage({"name": "Bash", "input": {"command": plain}}, self.fake_proc(plain, 5), 0)[0], "dead")

    def stall_agent(self, rows, age):
        sub = self.root / "proj/p/S/subagents"
        sub.mkdir(parents=True)
        self.record("a1", "d", "running")
        t = sub / "agent-a1.jsonl"
        t.write_text("".join(json.dumps(r) + "\n" for r in rows))
        old = time.time() - age
        os.utime(t, (old, old))

    RESULT = [{"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "x", "name": "Read", "input": {}}]}},
              {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "x", "content": "ok"}]}}]

    def test_a_model_writing_after_a_tool_result_gets_a_grace_period(self):
        self.stall_agent(self.RESULT, 400)  # past the 5 min stall, inside the 12 min grace
        self.assertEqual([x for x in self.scan() if x.startswith("agent-stall")], [])

    def test_nothing_after_a_tool_result_past_the_grace_alarms(self):
        self.stall_agent(self.RESULT, 800)
        out = [x for x in self.scan() if x.startswith("agent-stall")]
        self.assertEqual(len(out), 1)
        self.assertIn("has produced nothing for 13 min after its last tool result", out[0])

    def test_a_quiet_agent_with_no_open_tool_call_is_not_alarmed_at_four_minutes(self):
        sub = self.root / "proj/p/S/subagents"
        sub.mkdir(parents=True)
        self.record("a1", "d", "running")
        t = sub / "agent-a1.jsonl"
        t.write_text(json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": "hi"}]}}) + "\n")
        old = __import__("time").time() - 260
        os.utime(t, (old, old))
        self.assertEqual([x for x in self.scan() if x.startswith("agent-stall")], [])

    def test_a_missing_homun_msg_does_not_end_the_scan_or_lose_the_state(self):
        self.scan()
        self.append("emacs/errors.jsonl", self.rec("timer", "f", "bad"))
        self.msg.unlink()
        self.assertEqual(self.scan(), [])  # exit 0 (scan checks it), nothing on the bus
        seen = list(self.state()["seen"].values())
        self.assertEqual([(e["line"], e["count"]) for e in seen], [("timer f: bad", 1)])
        # the offsets were saved too: the same line is not read a second time
        self.scan()
        self.assertEqual([e["count"] for e in self.state()["seen"].values()], [1])

    def test_an_error_with_a_nul_byte_is_sent_without_it(self):
        self.scan()
        self.append("emacs/errors.jsonl", self.rec("error", "#[257 \x07\x00\x1b", "bad"))
        out = self.scan()
        self.assertEqual(len(out), 1)
        self.assertIn("bad", out[0])
        self.assertNotRegex(out[0], r"[\x00-\x1f]")
        self.assertEqual(len(self.scan()), 1)  # taken: the state was saved

    def test_a_merge_that_waits_for_its_test_is_told_once_and_spooled_numbers_come_in(self):
        repo = self.root / "repo"

        def git(*a, age=0):
            when = f"@{int(time.time()) - age} +0000"
            env = {**os.environ, **{f"GIT_{r}_{k}": v for r in ("AUTHOR", "COMMITTER")
                                    for k, v in (("NAME", "t"), ("EMAIL", "t@t"), ("DATE", when))}}  # fmt: skip
            subprocess.run(["git", "-C", str(repo), *a], env=env, check=True, capture_output=True)

        repo.mkdir()
        git("init", "-qb", "main")
        git("commit", "-qm", "a", "--allow-empty", age=90000)
        git("branch", "tested")
        git("commit", "-qm", "b", "--allow-empty", age=3600)
        queue = self.root / "neomoon/merge-queue"
        queue.mkdir(parents=True)
        now = int(time.time())
        (queue / "metrics.jsonl").write_text(f'[{now}, "batch_s", "{{}}", 7.0]\n[{now}, "other", "{{}}", 1]\nno\n')
        self.assertEqual(self.scan(), [])
        self.scan()
        with sqlite3.connect(Path.home() / "claude/.services/metrics/metrics.sqlite") as con:
            self.assertEqual(con.execute("select ts, value from metrics where name in ('batch_s', 'other')").fetchall(), [(now, 7.0)])
        git("commit", "-q", "--amend", "-m", "b", "--allow-empty", age=4 * 3600)
        self.scan()
        told = self.scan()
        self.assertEqual(len(told), 1, told)
        self.assertRegex(told[0], "mechanic repair.*waited 4 h")

    def test_rate_limit_holds(self):
        self.scan()
        for i in range(8):
            self.append("svc/log", "claude-services: exit 1 x\n")
            self.append("emacs/errors.jsonl", self.rec("timer", f"f{chr(97 + i)}", "m"))
            self.assertEqual(len(self.scan()), min(i + 1, 4))


if __name__ == "__main__":
    unittest.main()
