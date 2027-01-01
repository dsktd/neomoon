"""The agents that work in the sessions 2.0 runs, from each session's stream (`<role>/stream/stream.jsonl`).

No hook writes their task record there, and their processes are not to be seen from a container. Stdlib only.
"""

import json
import re
import time
from pathlib import Path

RESTART = b'"type":"shim_restart"'
CARD = r"((?:[A-Za-z]+-)?\d+)"  # 12, and of a project with its own prefix WOW-99
STALE = 600  # seconds after which a role's heartbeat says that nothing keeps its session running


def last_run(stream):
    """The stream's lines since claude was last started, the rotated file's too when that was before the rotation."""
    data = b""
    for name in ("stream.jsonl", "stream.jsonl.1"):
        try:
            data = (stream / name).read_bytes() + data
        except OSError:
            continue
        if RESTART in data:
            break
    return data[max(0, data.rfind(RESTART)) :].splitlines()


def card_id(text):
    """The id as `tracker` prints it: a card of the first project, `TASK-12`, is its number."""
    text = text.upper().removeprefix("TASK-")
    return int(text) if text.isdigit() else text


def running(services):
    """Each agent at work, as {agent, role, desc, item, commands}: `item` is the tracker id it works on, if it names one
    (`#<n>` opening its description, else a `task: <n>` line of its brief, as neomoon-task reads it), `commands` has the call id of each command that runs in
    its session, with the time it began. An agent whose turn is over until its own command ends is not at work."""
    for stream in sorted(services.glob("*/stream")):
        try:
            if time.time() - (stream.parent / "heartbeat").stat().st_mtime > STALE:
                continue
        except OSError:
            continue
        tasks, items = {}, {}  # a start by a message has no brief: the item is kept from the first
        for line in last_run(stream):
            if b'"subtype":"task_started"' not in line and b'"subtype":"task_notification"' not in line:
                continue
            try:
                event = json.loads(line)
            except ValueError:
                continue
            # only 2.0 marks its lines so: the agents of a 1.0 session have records
            if event.get("type") != "system" or "copied" not in event:
                continue
            if event["subtype"] == "task_started":
                tasks[event.get("task_id")] = event
                item = re.match(rf"\s*#{CARD}", event.get("description") or "")
                item = item or re.search(rf"(?m)^\s*task:\s*#?{CARD}\s*$", event.get("prompt") or "")
                if item:
                    items[event.get("task_id")] = card_id(item[1])
            else:
                tasks.pop(event.get("task_id"), None)
        kinds = {kind: [t for t in tasks.values() if t.get("task_type") == kind] for kind in ("local_agent", "local_bash")}
        commands = {t.get("tool_use_id"): t.get("at", 0) for t in kinds["local_bash"]}
        for t in kinds["local_agent"]:
            yield {"agent": t["task_id"], "role": stream.parent.name, "desc": t.get("description"),
                   "item": items.get(t["task_id"]), "commands": commands}


if __name__ == "__main__":
    for agent in running(Path.home() / "claude/.services"):
        print(agent["role"], agent["desc"], sep="\t")
