"""container/neomoon-task: the lost alarm, the agent hook's parsing and resume, against a fake daemon
that logs its argv and answers `task sweep` and `task get` from files."""

import isolate  # noqa: F401, I001
import loadbin
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "container" / "neomoon-task"
FAKE = """#!/bin/sh
printf '%s\\n' "$*" >>"$FAKE_LOG"
case "$1 $2" in
"task sweep") cat "$FAKE_DIR/sweep" 2>/dev/null ;;
"task get") cat "$FAKE_DIR/get" ;;
"list id") cat "$FAKE_DIR/tracker" ;;
esac
exit 0
"""


def load():
    module = loadbin.load("neomoon_task", SCRIPT)
    return module


def rec(id, kind="agent", **extra):
    return {"id": id, "kind": kind, "title": f"title {id}", "state": "lost", "lost": "restart", **extra}


class NeomoonTask(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        fake = self.dir / "fake"
        fake.write_text(FAKE)
        fake.chmod(0o755)
        self.env = dict(os.environ, NEOMOON_DAEMON=str(fake), FAKE_DIR=str(self.dir),
                        FAKE_LOG=str(self.dir / "log"), NEOMOON_TASKS_DIR=str(self.dir / "records"))

    def run_task(self, *args):
        return subprocess.run([str(SCRIPT), *args], env=self.env, capture_output=True, text=True, check=False)

    def calls(self):
        log = self.dir / "log"
        return log.read_text().splitlines() if log.exists() else []

    def test_lost_alarm_sends_one_message_without_services(self):
        lines = [rec("agent-a1", resume={"worktree": "~/claude/fix/repo"}, note="half done"),
                 rec("svc-proxy", kind="service"), rec("build-x-1", kind="build")]
        (self.dir / "sweep").write_text("".join(json.dumps(r) + "\n" for r in lines))
        out = self.run_task("lost-alarm")
        self.assertEqual(out.returncode, 0)
        sends = [c for c in self.calls() if c.startswith("msg send manager tasks-lost ")]
        self.assertEqual(len(sends), 1)
        msg = sends[0].split("tasks-lost ", 1)[1]
        self.assertIn("2 tasks lost", msg)
        self.assertIn("agent-a1 title agent-a1 [~/claude/fix/repo]: half done", msg)
        self.assertIn("build-x-1", msg)
        self.assertNotIn("svc-proxy", msg)

    def test_lost_alarm_silent_when_nothing_lost(self):
        (self.dir / "sweep").write_text(json.dumps(rec("svc-proxy", kind="service")) + "\n")
        self.run_task("lost-alarm")
        self.assertEqual(self.calls(), ["task archive", "task sweep"])

    def test_lost_message_fits(self):
        mod = load()
        msg = mod.lost_message([rec(f"agent-{n}", note="x" * 80) for n in range(20)])
        self.assertLessEqual(len(msg), mod.MSG_MAX)
        self.assertIn("more (neomoon-task list lost)", msg)

    def test_worktree_and_branch_from_brief(self):
        mod = load()
        brief = ("Read ~/claude/design/x/DESIGN.md. `git -C ~/claude/.bare/repo.git worktree add -q "
                 "~/claude/tasks-step2/repo -b feature/tasks-step2 main`.")
        self.assertEqual(mod.worktree_of(brief), ("~/claude/tasks-step2/repo", "feature/tasks-step2"))
        self.assertEqual(mod.worktree_of("no paths"), (None, None))

    def test_resume_prints_brief_and_queues(self):
        brief = self.dir / "brief.md"
        brief.write_text("do the thing")
        resume = {"kind": "agent", "agent": "a1", "worktree": "~/claude/w/r", "branch": "feature/w", "brief": str(brief)}
        (self.dir / "get").write_text(json.dumps(rec("agent-a1", resume=resume, note="step 2 of 3")))
        out = self.run_task("resume", "agent-a1", "queue")
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn("worktree: ~/claude/w/r (branch feature/w)", out.stdout)
        self.assertIn("Read the branch first", out.stdout)
        self.assertIn("do the thing", out.stdout)
        self.assertIn("task update agent-a1 state queued", self.calls())

    def test_passthrough(self):
        self.run_task("list", "lost")
        self.assertEqual(self.calls(), ["task list lost"])

    def test_agent_start_records_brief_worktree_and_branch(self):
        sub = self.dir / "proj" / "s1" / "subagents"
        sub.mkdir(parents=True)
        line = {"type": "user", "message": {"content": "Work in ~/claude/fix-it/repo -b feature/fix-it, then land."}}
        (sub / "agent-a9.jsonl").write_text(json.dumps(line) + "\n")
        (sub / "agent-a9.meta.json").write_text(json.dumps({"description": "Fix it"}))
        event = {"agent_id": "a9", "agent_type": "implementer", "session_id": "s1",
                 "transcript_path": str(self.dir / "proj" / "s1.jsonl")}
        code = ("import importlib.machinery as m, json, sys; mod = m.SourceFileLoader('t', sys.argv[1]).load_module(); "
                "mod.agent_start(json.loads(sys.argv[2]), wait=5)")
        subprocess.run([sys.executable, "-c", code, str(SCRIPT), json.dumps(event)], env=self.env, check=True)
        for _ in range(100):
            updates = [c for c in self.calls() if c.startswith("task update agent-a9 ")]
            if updates:
                break
            time.sleep(0.05)
        self.assertTrue(self.calls()[0].startswith("task start agent-a9 agent implementer owner "))
        self.assertIn(" beat 1200 ", self.calls()[0])
        resume = json.loads(updates[0].split(" resume ", 1)[1])
        self.assertEqual((resume["worktree"], resume["branch"]), ("~/claude/fix-it/repo", "feature/fix-it"))
        self.assertIn("title Fix it", updates[0])
        self.assertEqual(resume["brief_head"], "Work in ~/claude/fix-it/repo -b feature/fix-it, then land.")
        self.assertIn("land.", Path(resume["brief"]).read_text())

    def test_an_agents_end_sweeps_the_silent_ones(self):
        event = {"hook_event_name": "SubagentStop", "agent_id": "A9"}
        code = ("import importlib.machinery as m, io, sys; mod = m.SourceFileLoader('t', sys.argv[1]).load_module(); "
                "mod.in_role_session = lambda: True; mod.agent_hook(io.StringIO(sys.argv[2]))")
        subprocess.run([sys.executable, "-c", code, str(SCRIPT), json.dumps(event)], env=self.env, check=True)
        self.assertEqual(self.calls(), ["task end agent-a9 done", "task sweep"])

    def test_a_stop_ends_the_agents_it_stopped(self):
        (self.dir / "records").mkdir()
        for tid, state, where in [("agent-a1", "running", "workflows/wf_1-a/"), ("agent-a2", "done", "workflows/wf_1-a/"),
                                  ("agent-a3", "running", "workflows/wf_1-ab/"), ("agent-a4", "running", "")]:
            record = {"id": tid, "state": state, "resume": {"transcript": f"/p/s1/subagents/{where}{tid}.jsonl"}}
            (self.dir / "records" / f"{tid}.json").write_text(json.dumps(record))
        launch = "Task ID: w1\nTranscript dir: /p/s1/subagents/workflows/wf_1-a\nScript file: /p/s1/workflows/scripts/x-wf_1-a.js"
        (self.dir / "s1.jsonl").write_text(json.dumps({"content": "hi"}) + "\n" + json.dumps({"content": launch}) + "\n")
        code = ("import importlib.machinery as m, io, sys; mod = m.SourceFileLoader('t', sys.argv[1]).load_module(); "
                "mod.in_role_session = lambda: True; mod.agent_hook(io.StringIO(sys.argv[2]))")
        for stop in ("w1", "a4"):
            event = {"hook_event_name": "PostToolUse", "tool_name": "TaskStop", "tool_input": {"task_id": stop},
                     "transcript_path": str(self.dir / "s1.jsonl")}
            subprocess.run([sys.executable, "-c", code, str(SCRIPT), json.dumps(event)], env=self.env, check=True)
        self.assertEqual(self.calls(), ['task end agent-a1 failed {"cancelled": true}', 'task end agent-a4 failed {"cancelled": true}'])

    def test_item_from_description_or_task_line(self):
        mod = load()
        self.assertEqual(mod.item_of("#369 add item", "x"), "369")
        self.assertEqual(mod.item_of("add item", "Do it.\ntask: 42\nmore"), "42")
        self.assertEqual(mod.item_of("fix #5", "see task: 7 inline"), None)
        self.assertEqual(mod.item_of("", ""), None)

    def test_agent_start_files_the_item(self):
        sub = self.dir / "proj" / "s1" / "subagents"
        sub.mkdir(parents=True)
        line = {"type": "user", "message": {"content": "Go.\ntask: WOW-9\n"}}
        (sub / "agent-b1.jsonl").write_text(json.dumps(line) + "\n")
        (self.dir / "tracker").write_text(json.dumps([{"id": "WOW-9", "state": "NEXT"}]))
        self.env["NEOMOON_TRACKER"] = self.env["NEOMOON_DAEMON"]
        event = {"agent_id": "b1", "agent_type": "implementer", "session_id": "s1",
                 "transcript_path": str(self.dir / "proj" / "s1.jsonl")}
        code = ("import importlib.machinery as m, json, sys; mod = m.SourceFileLoader('t', sys.argv[1]).load_module(); "
                "mod.agent_start(json.loads(sys.argv[2]), wait=5)")
        subprocess.run([sys.executable, "-c", code, str(SCRIPT), json.dumps(event)], env=self.env, check=True)
        for _ in range(100):
            updates = [c for c in self.calls() if c.startswith("task update agent-b1 ")]
            if updates:
                break
            time.sleep(0.05)
        self.assertIn(" item WOW-9 ", updates[0])
        for _ in range(100):
            if "state WOW-9 doing" in self.calls():
                break
            time.sleep(0.05)
        self.assertIn("list id WOW-9", self.calls())
        self.assertIn("state WOW-9 doing", self.calls())

    def test_agent_hook_ignores_other_sessions(self):
        event = {"hook_event_name": "SubagentStart", "agent_id": "a1"}
        env = dict(self.env, CLAUDE_ROLE_PID="")
        r = subprocess.run([str(SCRIPT), "agent"], input=json.dumps(event), env=env, text=True, check=False)
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.calls(), [])

    def step(self, event, record=None, age=10):
        """Run the step hook on EVENT against a record file aged AGE seconds; the daemon calls made."""
        file = self.dir / "records" / "agent-a1.json"
        if record is not None:
            file.parent.mkdir(exist_ok=True)
            file.write_text(json.dumps(record))
            os.utime(file, (time.time() - age,) * 2)
        event = {"agent_id": "a1", "hook_event_name": "PreToolUse", **event}
        r = subprocess.run([str(SCRIPT), "step"], input=json.dumps(event), env=self.env, text=True, check=False)
        self.assertEqual(r.returncode, 0)
        return self.calls()

    def test_step_is_the_bash_description_or_tool_and_hint(self):
        calls = self.step({"tool_name": "Bash", "tool_input": {"command": "ls", "description": "List files"}}, {})
        self.assertEqual(calls, ["task update agent-a1 step List files wait "])
        (self.dir / "log").unlink()
        calls = self.step({"tool_name": "Read", "tool_input": {"file_path": "/a/b/c/d.py"}})
        self.assertEqual(calls, ["task update agent-a1 step Read c/d.py wait "])
        mod = load()
        self.assertEqual(len(mod.step_text("Grep", {"pattern": "x" * 200})), 80)

    def test_step_wait_classes(self):
        for tool, args, name, wait in [("Agent", {"description": "d"}, "PreToolUse", "agent"),
                                       ("Bash", {"command": "bin/neom-land x"}, "PreToolUse", "lock"),
                                       ("Bash", {"command": "flock l sleep 1"}, "PreToolUse", "lock"),
                                       ("Bash", {"command": "ls"}, "PermissionRequest", "user")]:
            (self.dir / "log").unlink(missing_ok=True)
            calls = self.step({"tool_name": tool, "tool_input": args, "hook_event_name": name}, {})
            self.assertTrue(calls[0].endswith(f" wait {wait}"), calls)

    def test_step_post_clears_a_set_wait_only(self):
        post = {"tool_name": "Bash", "hook_event_name": "PostToolUse"}
        self.assertEqual(self.step(post, {"wait": "lock"}), ["task update agent-a1 wait "])
        (self.dir / "log").unlink()
        self.assertEqual(self.step(post, {"step": "x"}), [])

    def test_step_quick_tools_wait_two_seconds(self):
        read = {"tool_name": "Read", "tool_input": {"file_path": "/x/y"}}
        self.assertEqual(self.step(read, {}, age=0.2), [])
        self.assertEqual(self.step({"tool_name": "Bash", "tool_input": {"command": "ls"}}, {}, age=0.2),
                         ["task update agent-a1 step Bash ls wait "])
        (self.dir / "log").unlink()
        self.assertEqual(len(self.step(read, {}, age=3)), 1)

    def test_step_todos_give_progress_and_next(self):
        todos = [{"content": "a", "status": "completed"}, {"content": "b", "status": "in_progress"},
                 {"content": "c", "status": "pending"}]
        calls = self.step({"tool_name": "TodoWrite", "tool_input": {"todos": todos}}, {})
        self.assertIn(' progress {"done": 1, "total": 3} next c', calls[0])
        (self.dir / "log").unlink()
        calls = self.step({"tool_name": "TaskCreate", "tool_input": {"subject": "do it"}},
                          {"progress": {"done": 1, "total": 2}})
        self.assertIn(' progress {"done": 1, "total": 3} next do it', calls[0])

    def test_step_never_fails_without_record_or_agent(self):
        self.assertEqual(self.step({"tool_name": "Bash", "tool_input": {}}), [])
        self.assertEqual(self.step({"agent_id": "", "tool_name": "Bash"}, {}), [])


if __name__ == "__main__":
    unittest.main()
