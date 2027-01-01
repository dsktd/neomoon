"""Turn new errors from three sources into one `error` alarm each to the manager.

The errors of the editor go to the mechanic instead, as one `errwatch:` repair request a pass, while
its heartbeat is fresh.

Sources, each read from its last offset or as a whole small file:
- journal: host/status.json `journal`, the host units' error lines of the last hour;
- service: `claude-services: exit N` lines (N > 0) in ~/claude/.services/*/log;
- emacs: emacs/errors.jsonl records whose kind is not a warning.

It also sends one `agent-stall` alarm per stall episode of a running subagent (an agent
record in tasks/records, or one of a session that 2.0 runs, whose transcript has not been written for STALL seconds, or, when its last entry is a tool call with no result, for WAIT
seconds; one that waits for its own running subagent is not stalled).  A new write starts a new episode.  The
open stalls are kept in state.json `stalls` for the Work page.

A signature is the source plus the line with digits and hex blanked.  A new signature is
alarmed once; the new ones of a pass go out as one alarm, at most RATE alarms an hour (held ones
go out later); repeats only bump its count.  The first pass, with no state yet, only takes
everything as seen.  User signals (motions at a buffer's edge, quit, read-only) are dropped;
an Emacs command error outside Neomoon's code is a warning: kept for the Work page, never
alarmed.

Lifecycle: each signature has a short `id` (sig_id) and is kept 30 days.  `resolved` maps an id
to the commit that fixed it and when that was recorded: a `fixes-error: <id>` line in a commit of
the launcher checkout (read when its HEAD moves) or `watch.py resolve <id> <commit>`.

Each entry also has a `state` (tracked, fixing, workaround, resolved, archived) and a `history` of
[state, time, reason] (see `heal`).  `watch.py workaround <id> <what was done>` marks a live patch
(a reload, a variable set by hand, a restarted service): it stays open until a landed change of
its source has been quiet, never by age.  `watch.py hotfix` (a JSON record on stdin, see `hotfix`)
adds the same kind of entry for a visual breakage that raised no error: the hotfix agents' triage record.  Resolved for a week, an entry moves to archive.jsonl.
"""

import hashlib
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parents[2]), "/opt/neomoon"]  # container/ in the repo, /opt/neomoon deployed
import editor_slots  # noqa: E402
import neomoon_findings as shared  # noqa: E402
import session_agents  # noqa: E402

del sys.path[:2]


SERVICES = Path(os.environ.get("NEOMOON_SERVICES", Path.home() / "claude/.services"))
STATE = SERVICES / "errwatch/state.json"
STATES = Path(os.environ.get("NEOMOON_STATES", "/mnt"))  # <role>-claude: another role's Claude state


def merge_queue():
    return SERVICES / "neomoon/merge-queue"
RATE = 4  # passes an hour that alarm; each sends the mechanic and the manager one message at most
KEEP = 30 * 86400
UNTESTED = 3 * 3600  # a batch takes minutes
# Noise: what only the user's own input causes (motions at an edge, quit, a failed search, an
# unbound key, a non-character event read as a character).  Never recorded; old records dropped.
USER = re.compile(
    r"^(beginning-of-buffer|end-of-buffer|beginning-of-line|end-of-line|quit|user-error|text-read-only|buffer-read-only)\b"
    r"|^(Beginning|End) of (buffer|line)|^Quit$|^Text is read-only|^Buffer is read-only"
    r"|Non-character input-event|^Search failed|is undefined\"?$|[Bb]efore.first.heading"
)
def launcher():
    return shared.launcher(Path(os.environ.get("NEOMOON_REPO", Path.home() / "claude/_tools/neomoon")))


REPO = launcher()
FIXES = re.compile(r"^fixes-error: ([0-9a-f]{6})\s*$", re.M)


def sig_id(sig):
    """The short id commits and the tracker name a signature by (`fixes-error: <id>`)."""
    return hashlib.sha1(sig.encode()).hexdigest()[:6]


def noise(e):
    return USER.search(e["line"].split(": ", 1)[-1] if e["source"] == "emacs" else "") is not None


def resolve(state, ident, commit, now):
    """Record COMMIT as the fix of IDENT; the newest fix wins, a repeat changes nothing."""
    resolved = state.setdefault("resolved", {})
    if resolved.get(ident, {}).get("commit") != commit:
        resolved[ident] = {"commit": commit, "at": now}


def fixes(state, now):
    """Resolve each id a `fixes-error: <id>` line of a recent commit of REPO names, once per HEAD."""
    out = subprocess.run(["git", "-C", str(REPO), "log", "-200", "--format=%h%x1f%B%x1e"],
                         capture_output=True, text=True, check=False)
    if out.returncode:
        return
    for rec in reversed(out.stdout.split("\x1e")):
        commit, _, body = rec.strip().partition("\x1f")
        for ident in FIXES.findall(body):
            if ident not in state.get("resolved", {}):
                resolve(state, ident, commit, now)
RESOLVE = float(os.environ.get("NEOMOON_ERR_RESOLVE_HOURS", 24)) * 3600  # unseen this long: resolved
QUIET = float(os.environ.get("NEOMOON_ERR_QUIET_MIN", 10)) * 60  # quiet this long after a change of its source
ARCHIVE = float(os.environ.get("NEOMOON_ERR_ARCHIVE_DAYS", 7)) * 86400  # resolved this long: archived
GRACE = 300  # a repeat this soon after a fix does not reopen it: the fix may not be loaded yet
HISTORY = 20


def move(e, to, now, reason):
    """Put E in state TO, with the reason in its history (nothing when it is there already)."""
    if e.get("state") != to:
        e["state"] = to
        e["history"] = (e.get("history", []) + [[to, now, reason]])[-HISTORY:]


def hotfix(state, rec, now):
    """Record a hotfix agent's triage RECORD (a dict: symptom, observation, patch, undo, cause,
    files, agent, state `workaround` or `triaged`, optional id of an earlier record) as an entry of
    the store the errors use, so the fix agent reads it as triage input.  Returns the entry's id."""
    seen = state.setdefault("seen", {})
    ident = rec.get("id")
    e = next((x for x in seen.values() if ident and ident in (x.get("id"), *x.get("aliases", []))), None)
    if e is None:
        key = "hotfix:" + re.sub(r"\s+", " ", rec["symptom"])[:200]
        e = seen.setdefault(key, {"source": "hotfix", "line": rec["symptom"][:300], "lines": [], "first": now,
                                  "count": 0, "warning": False, "sent": True, "id": sig_id(key)})
    e["last"] = now
    e["count"] += 1
    e["lines"] = [str(rec.get("observation", ""))[:300]]
    e["triage"] = {k: rec.get(k) for k in ("symptom", "observation", "patch", "undo", "cause", "files", "agent")}
    files = rec.get("files") or []
    e["file"] = files[0] if files else e.get("file", "")
    to = {"workaround": "workaround", "triaged": "triaged"}[rec.get("state", "workaround")]
    move(e, to, now, f"{rec.get('agent') or 'hotfix'}: {str(rec.get('cause') or rec['symptom'])[:120]}")
    return e["id"]


def commits():
    """(hash, time, files) of the launcher's last 200 commits, newest first."""
    out = subprocess.run(["git", "-C", str(REPO), "log", "-200", "--format=%x1e%h %ct", "--name-only"],
                         capture_output=True, text=True, check=False).stdout
    rows = []
    for rec in out.split("\x1e")[1:]:
        head, *files = rec.strip().splitlines()
        h, _, ts = head.partition(" ")
        rows.append((h, int(ts), [f for f in files if f]))
    return rows


def locate(e):
    """Where the code behind entry E is: a path, or a directory (service) ending in /; '' unknown."""
    if e["source"] == "service":
        return f"container/services/{e['line'].split(' ', 1)[0]}/"
    parts = e["line"].split(": ", 1)[0].split(" ")
    if e["source"] != "emacs" or len(parts) < 2 or parts[1].startswith("#"):
        return ""
    pat = re.compile(r"^\(\s*(?:cl-)?def\w*\s+" + re.escape(parts[1]) + r"[\s)]", re.M)
    for f in sorted((REPO / "container/emacs-next").rglob("*.el")):
        try:
            if pat.search(f.read_text(errors="replace")):
                return str(f.relative_to(REPO))
        except OSError:
            pass
    return ""


def heal(state, seen, now):
    """Move each entry along its states: tracked, fixing (`fixed?`: its source changed in a landed
    commit, waiting to see it stay quiet), resolved (a fix commit, a change that stayed quiet, or
    age without a repeat), archived (resolved a week: appended to errwatch/archive.jsonl).
    A repeat after a resolve reopens it as tracked."""
    log = None
    fixed = state.get("resolved", {})
    for k, e in list(seen.items()):
        if not e.get("history"):
            move(e, "tracked", e["first"], "first seen")
        cur, last = e["state"], e["last"]
        if cur == "resolved":
            at = e["history"][-1][1]
            if last > at + GRACE:
                move(e, "tracked", now, "recurred after it was resolved")
            elif now - at > ARCHIVE:
                move(e, "archived", now, "resolved for a week")
                with (SERVICES / "errwatch/archive.jsonl").open("a") as f:
                    f.write(json.dumps(e) + "\n")
                del seen[k]
            continue
        fix = next((fixed[i] for i in [e["id"], *e.get("aliases", [])] if i in fixed), None)
        if fix and last <= fix["at"] + GRACE:
            move(e, "resolved", now, f"fixed by {fix['commit']}")
            continue
        if "file" not in e:
            e["file"] = locate(e)
        log = log if log is not None else commits()
        change = next((c for c in log if c[1] > last and any(f == e["file"] or f.startswith(e["file"])
                                                              for f in c[2] if e["file"])), None)
        if change and now - change[1] >= QUIET:
            move(e, "resolved", now, f"{change[0]} changed {e['file']}, quiet {int((now - change[1]) // 60)} min")
        elif cur == "workaround":
            pass  # patched live: only a landed change that stays quiet resolves it, never age
        elif change:
            move(e, "fixing", now, f"fixed? {change[0]} changed {e['file']}, waiting to see it stay quiet")
        elif now - last > RESOLVE:
            move(e, "resolved", now, f"unseen {int((now - last) // 3600)} h")
        elif cur == "fixing":
            move(e, "tracked", now, "recurred after the change")


# A stall that names nothing but the stall clock itself; a long or repeated one has its own alarm
UNNAMED = re.compile(r"slowest run: (none|neomoon-heal-stall [0-9.]+s)$")
# Neomoon's own code: the tree, and the compiled copy beside GNU Emacs or any slot
COCKPIT = re.compile(r"/container/emacs-next/|/\.services/(?:emacs|claude-neomacs(?:-[a-z0-9-]+)?)/elc/")
STALL = int(os.environ.get("NEOMOON_STALL", 300))
# A tool call open this long reads as a permission wait; builds and device runs often take 2+ min
WAIT = int(os.environ.get("NEOMOON_STALL_WAIT", 240))
EXIT = re.compile(r"claude-services: exit (-?\d+)")


def strip_balanced(text, opener):
    """TEXT with each OPENER...matching close paren cut out (to the end when unbalanced)."""
    while (i := text.find(opener)) >= 0:
        depth, j = 0, len(text)
        for k in range(i, len(text)):
            depth += (text[k] == "(") - (text[k] == ")")
            if depth == 0 and k >= i + len(opener):
                j = k + 1
                break
        text = text[:i] + opener[:2] + text[j:]
    return text


def signature(source, line):
    """The key of a line: what changes between occurrences is blanked.

    Hash tables, objects (#<...>), numbers, positions and closure text are dropped, and an
    anonymous function as the source is one name.  A hash-table payload names the cause, so
    the kind and function in front of it are dropped too: one cause, one entry."""
    line = re.sub(r"^\S+T\S+ \S+ ", "", line)  # short-iso timestamp and host
    data = "#s(hash-table" in line
    line = strip_balanced(line, "#s(hash-table")
    line = re.sub(r"#<[^>]*(>|$)", "#<>", line)
    head, sep, rest = line.partition(": ")
    if source == "emacs" and "#[" in head:
        head = head.split(" ", 1)[0] + " #[]"
    if source == "emacs" and data:
        head, sep = "", ""
    return source + ":" + re.sub(r"0x[0-9a-f]+|\d+", "#", head + sep + rest)[:200]


def merge(seen):
    """SEEN re-keyed by `signature`: entries of one key merge (counts add, the busiest keeps
    its id and line), so a change of the rule folds the old variants together."""
    out = {}
    for e in seen.values():
        k = signature(e["source"], e["line"])
        o = out.get(k)
        if o is None:
            out[k] = e
            continue
        big, small = (e, o) if e["count"] > o["count"] else (o, e)
        big["count"] = e["count"] + o["count"]
        big["first"] = min(e["first"], o["first"])
        big["last"] = max(e["last"], o["last"])
        big["sent"] = e["sent"] and o["sent"]
        ids = {*big.get("aliases", []), *small.get("aliases", []), *filter(None, [small.get("id")])}
        big["aliases"] = sorted(ids - {big.get("id")})
        out[k] = big
    return out


def tail(path, offset):
    """New lines of `path` after byte `offset` (from 0 when it shrank) and the new offset."""
    try:
        size = path.stat().st_size
        if size < offset:
            offset = 0
        with path.open("rb") as f:
            f.seek(offset)
            data = f.read()
    except OSError:
        return [], offset
    return data.decode(errors="replace").splitlines(), offset + len(data)


def journal():
    try:
        lines = json.loads((SERVICES / "host/status.json").read_text()).get("journal") or []
    except (OSError, ValueError):
        return []
    return [("journal", ln, [ln], False) for ln in lines if ln.strip() and not CONMON.search(ln)]


# conmon's side of a create that lost to a recreate of the same container: a start that really fails
# is raised by ensure-container, the health gate (role-failed) and supervise, not by this line
CONMON = re.compile(r"conmon\b.*(Failed to create container|Failed to receive console file descriptor)")


TERM = ("15", "143")  # SIGTERM, bare or as a shell reports it: a deliberate stop or restart
LOOP = 3  # this many in LOOP_WINDOW seconds is a crash loop, not a restart
LOOP_WINDOW = 600
TERM_LINE = re.compile(r"^(\S+) exited (15|143)$")
# A deliberate stop leaves one of these just before the exit line: not an error, not a loop count.
DELIBERATE = re.compile(r"restarting to rebuild|source changed|stopped by request")


def looping(exits, name):
    return len(exits.get(name, [])) >= LOOP


def services(offsets, exits, now):
    """Exit lines of the services' logs.  A SIGTERM exit is info (the warning flag) unless the
    service has LOOP of them within LOOP_WINDOW: that is a crash loop and an error."""
    found = []
    for log in sorted(SERVICES.glob("*/log")):
        name = log.parent.name
        if name == "errwatch":
            continue
        start = offsets.get(name)
        lines, offsets[name] = tail(log, start if start is not None else log.stat().st_size)
        rows = []
        for i, ln in enumerate(lines):
            m = EXIT.search(ln)
            if m and int(m.group(1)) > 0 and not DELIBERATE.search(" ".join(lines[max(0, i - 3) : i])):
                rows.append((m.group(1), lines[max(0, i - 5) : i + 1]))
        exits[name] = [t for t in exits.get(name, []) if now - t < LOOP_WINDOW]
        exits[name] += [now for code, _ in rows if code in TERM]
        for code, ctx in rows:
            found.append(("service", f"{name} exited {code}", ctx, code in TERM and not looping(exits, name)))
    return found


def stamp(r):
    """Epoch seconds of a record's `ts` (0 when missing or unreadable)."""
    try:
        return datetime.fromisoformat(r["ts"]).timestamp()
    except (KeyError, TypeError, ValueError):
        return 0.0


def active_slot():
    """The service of the active Neomacs slot (editor/use names it; the first slot without one).
    The other slots are where agents develop: their errors are theirs, never the user's alarms."""
    try:
        word = (SERVICES / "editor" / "use").read_text().strip()
    except OSError:
        word = ""
    table = editor_slots.load()
    return (editor_slots.find(table, word) or table[0])["service"]


def emacs(offsets):
    """New records of each daemon's errors.jsonl, by record time, not byte offset.

    The writer trims or rotates the file, so a byte offset cannot tell new lines from old
    ones (a shrunk file was re-read whole).  The mark kept per daemon is the newest `ts`
    taken; only later records count.  With no mark, the file's records are taken as seen."""
    found = []
    for key in ("emacs", active_slot()):
        recs = []
        try:
            lines = (SERVICES / key / "errors.jsonl").read_text(errors="replace").splitlines()
        except OSError:
            continue
        for ln in lines:
            try:
                r = json.loads(ln)
            except ValueError:
                continue
            if isinstance(r, dict):
                recs.append(r)
        mark = offsets.get(key + "-ts")
        offsets[key + "-ts"] = max([mark or 0.0] + [stamp(r) for r in recs])
        for r in recs if mark is not None else []:
            kind, message = str(r.get("kind")), str(r.get("message"))
            if stamp(r) <= mark or "warning" in kind or USER.search(message):
                continue
            if kind == "slow-flush" and (r.get("count") or 1) < 10:
                continue  # one redraw just over the limit is no fault; a longer one is a stall, which has its own alarm
            if kind == "stall" and UNNAMED.search(message):
                continue  # nothing to look at; the freeze metrics still count it
            warn = kind == "command" and not COCKPIT.search(str(r.get("file")))
            text = f"{kind} {r.get('source')}: {message}"
            found.append(("emacs", text, [text, " ".join(r.get("frames") or [])[:300], f"error: {r.get('id')}"], warn))
    return found


def alarm(kind, text, to="manager"):
    """Send one alarm; a missing or failing neom-msg is logged, never fatal
    (an exception here ends the watch before the state is saved, and a restart re-sends).
    Control characters go: byte code in an error's text holds NULs, which no argument can.
    False when it was not delivered: neom-msg exits 0 then too, and says so."""
    text = re.sub(r"[\x00-\x1f\x7f]", " ", text)
    try:
        done = subprocess.run([os.environ.get("NEOMOON_MSG", "neom-msg"), "send", to, kind, text],
                              stderr=subprocess.PIPE, text=True, check=False)
        if not done.returncode and "neom-msg: " not in done.stderr:
            return True
        why = done.stderr.strip()
    except OSError as e:
        why = e
    print(f"errwatch: {kind} alarm not sent: {why}", file=sys.stderr, flush=True)
    return False


def ask_mechanic(entries):
    """Ask the mechanic to repair an editor's errors, in one message; False when it is not up to take it."""
    try:
        if time.time() - (SERVICES / "mechanic/heartbeat").stat().st_mtime > 600:
            return False
    except OSError:
        return False
    room = 480 // len(entries) - 3
    return alarm("repair", "errwatch: " + " | ".join(f"[{e['lines'][-1]}] {e['line']}"[:room] for e in entries), "mechanic")


def send(entries):
    editors = [e for e in entries if e["source"] == "emacs"]
    if editors and ask_mechanic(editors):
        entries = [e for e in entries if e["source"] != "emacs"]
    if not entries:
        return
    one = [f"{e['source']}: {e['line']} | " + " / ".join(e["lines"][-3:])[:400] for e in entries]
    msg = f"{len(entries)} new error{'s' * (len(entries) > 1)}: " + " || ".join(one)
    alarm("error", msg[:3000])


def pending_call(path):
    """The first tool call (a dict) of the last message that has no result yet, else None.  Calls of
    one message can wait for the one before them: the first open one is what the agent waits on."""
    try:
        with path.open("rb") as f:
            f.seek(max(0, path.stat().st_size - 65536))
            lines = f.read().decode(errors="replace").splitlines()
    except OSError:
        return None
    message, calls = None, {}
    for ln in lines:
        try:
            r = json.loads(ln)
        except ValueError:
            continue
        m = r.get("message") or {}
        content = m.get("content")
        blocks = [c for c in content if isinstance(c, dict)] if isinstance(content, list) else []
        if r.get("type") == "assistant":  # one record per block, with the id of their message
            if m.get("id") is None or m.get("id") != message:
                message, calls = m.get("id"), {}
            calls.update((c.get("id"), c) for c in blocks if c.get("type") == "tool_use")
        elif r.get("type") == "user":
            results = [c.get("tool_use_id") for c in blocks if c.get("type") == "tool_result"]
            if not results:  # a new prompt
                calls = {}
            for i in results:
                calls.pop(i, None)
    return next(iter(calls.values()), None)


def child_of(path, call):
    """The id of the subagent that `call` of the agent with this transcript started, else None."""
    for p in path.parent.glob("agent-*.meta.json"):
        try:
            if json.loads(p.read_text()).get("toolUseId") == call.get("id"):
                return p.name[len("agent-"):-len(".meta.json")]
        except (OSError, ValueError, AttributeError):
            continue
    return None


def after_result(path):
    """True when the last message of a transcript is a tool result: the model is writing its next turn."""
    try:
        with path.open("rb") as f:
            f.seek(max(0, path.stat().st_size - 65536))
            lines = f.read().decode(errors="replace").splitlines()
    except OSError:
        return False
    for ln in reversed(lines):
        try:
            r = json.loads(ln)
        except ValueError:
            continue
        if r.get("type") in ("assistant", "user"):
            content = (r.get("message") or {}).get("content")
            return r["type"] == "user" and isinstance(content, list) and any(
                isinstance(c, dict) and c.get("type") == "tool_result" for c in content)
    return False


GEN = int(os.environ.get("NEOMOON_STALL_GEN", 12)) * 60  # the model may write a long reply this long
POLL = re.compile(r"\bsleep\b|\btail\s+-\w*f|\bwatch\b|\b(?:while|for)\b.*\bdo\b", re.S)
LOCK = re.compile(r"\b(?:flock|neom-turn)\b")  # queued on a lock: no CPU, but nothing is asking the user
PROC = Path("/proc")
LONG = int(os.environ.get("NEOMOON_STALL_LONG", 45)) * 60  # busy this long: wake once
NAP = 1.0  # seconds between the two CPU readings
SNAPSHOT = "shell-snapshots/"
QUOTE = "'\"'\"'"  # how Claude Code writes a ' inside the eval'd command


def procs(proc=PROC):
    """pid -> (ppid, cpu ticks, start ticks, comm, cmdline, waited-for children's ticks) of every
    readable process."""
    out = {}
    for d in proc.iterdir():
        if not d.name.isdigit():
            continue
        try:
            st = (d / "stat").read_text()
            f = st[st.rindex(")") + 2:].split()  # fields from the state on: f[0] is field 3
            cmd = (d / "cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace").strip()
            out[int(d.name)] = (int(f[1]), int(f[11]) + int(f[12]), int(f[19]), st[st.index("(") + 1:st.rindex(")")], cmd, int(f[13]) + int(f[14]))
        except (OSError, ValueError, IndexError):
            continue
    return out


def tree_of(table, roots):
    seen = set(roots)
    todo = list(roots)
    while todo:
        p = todo.pop()
        for q, v in table.items():
            if v[0] == p and q not in seen:
                seen.add(q)
                todo.append(q)
    return seen


def bash_busy(command, proc=PROC, nap=1.0, now=None):
    """None when no live process was started for this Bash command, else (busy, name, seconds).
    The call runs as `bash -c 'source shell-snapshots/... && eval <command>'`: that process is
    found by the command text in its arguments.  Its tree is busy when its utime+stime moved over
    `nap` seconds; the name is the process that used most, the seconds the root's run time."""
    command = command.strip()
    if not command:
        return None
    table = procs(proc)
    roots = [p for p, v in table.items() if SNAPSHOT in v[4] and command in v[4].replace(QUOTE, "'")]
    if not roots:
        return None
    time.sleep(nap)
    after = procs(proc)
    # The tree as it is after the nap: a build starts new processes (rustc, cc) and ends old ones,
    # so a process born during the nap counts in full and a child that was reaped counts through
    # its parent's waited-for ticks.
    live = tree_of(after, [p for p in roots if p in after] or roots)
    delta = {p: after[p][1] - (table[p][1] if p in table else 0) for p in live if p in after}
    reaped = sum(after[p][5] - table[p][5] for p in live if p in after and p in table)
    top = max(delta, key=delta.get, default=None)
    root = min(roots)
    try:
        boot = next(int(x.split()[1]) for x in (proc / "stat").read_text().splitlines() if x.startswith("btime"))
        secs = (now or time.time()) - boot - table[root][2] / os.sysconf("SC_CLK_TCK")
    except (OSError, StopIteration, ValueError):
        secs = 0
    name = after[top][3] if top in after else table[root][3]
    return (sum(delta.values()) + reaped > 0, name, max(0, secs))


def background_calls(path):
    """The Bash calls of a transcript's tail that run in the background (their result says so)
    and have no completion notification yet, as a list of tool_use dicts."""
    try:
        with path.open("rb") as f:
            f.seek(max(0, path.stat().st_size - 524288))
            lines = f.read().decode(errors="replace").splitlines()
    except OSError:
        return []
    uses, ids, done = {}, {}, set()
    for ln in lines:
        try:
            r = json.loads(ln)
        except ValueError:
            continue
        content = (r.get("message") or {}).get("content")
        if isinstance(content, str):
            content = [{"type": "text", "text": content}]
        for c in content if isinstance(content, list) else []:
            if not isinstance(c, dict):
                continue
            if c.get("type") == "tool_use" and c.get("name") == "Bash":
                uses[c.get("id")] = c
            elif c.get("type") == "tool_result":
                m = re.search(r"running in background with ID: (\w+)", json.dumps(c.get("content")))
                if m:
                    ids[m[1]] = c.get("tool_use_id")
            elif c.get("type") == "text":
                done.update(re.findall(r"<task-id>(\w+)</task-id>", str(c.get("text"))))
    return [uses[u] for i, u in ids.items() if i not in done and u in uses]


def triage(call, proc=PROC, nap=1.0, now=None, background=()):
    """Classify a stalled agent: ("busy", text, seconds) when a process of its pending Bash call
    is using CPU, ("bg", text, seconds) when one of its background Bash calls is, ("dead", "", 0)
    for a pending call with no live process, ("poll", text, seconds) for
    a live sleep/tail/watch/loop call that uses no CPU, ("idle", "", 0) else."""
    def probe(c):
        cmd = str((c.get("input") or {}).get("command", ""))
        r = bash_busy(cmd, proc, nap, now) if str(c.get("name")) == "Bash" else None
        return r and (r, " ".join(cmd.split()[:2]))

    r = call and probe(call)
    if r and not r[0][0] and LOCK.search(str((call.get("input") or {}).get("command", ""))):
        return ("busy", f"queued on a lock: {r[0][1]}, {int(r[0][2] // 60)} min", r[0][2])
    if r and not r[0][0] and POLL.search(str((call.get("input") or {}).get("command", ""))):
        return ("poll", f"{int(r[0][2] // 60)} min", r[0][2])
    r = r and r[0][0] and r
    if r:
        return ("busy", f"building: {r[0][1]} ({r[1]}), {int(r[0][2] // 60)} min", r[0][2])
    for c in background:
        r = probe(c)
        if r:
            return ("bg", f"waiting on background: {r[0][1]} ({r[1]}), {int(r[0][2] // 60)} min", r[0][2])
    return ("dead" if call else "idle", "", 0)


def waiting_to_land(path):
    """True when the last message of a transcript is a neom-land call (Bash or the git tool) whose
    branch still has a queued or landing entry in the merge queue: it blocks for hours by design."""
    try:
        with path.open("rb") as f:
            f.seek(max(0, path.stat().st_size - 65536))
            lines = f.read().decode(errors="replace").splitlines()
    except OSError:
        return False
    call = None
    for ln in reversed(lines):
        try:
            r = json.loads(ln)
        except ValueError:
            continue
        if r.get("type") in ("assistant", "user"):
            content = (r.get("message") or {}).get("content")
            if r["type"] == "assistant" and isinstance(content, list):
                call = next((c for c in reversed(content) if c.get("type") == "tool_use"), None)
            break
    if not call:
        return False
    args = call.get("input") or {}
    if str(call.get("name", "")).endswith("_land"):
        branch = args.get("branch")
    else:
        m = re.search(r"neom-land\s+(?!queue\b)(\S+)", str(args.get("command", "")))
        branch = m and m[1]
    if not branch:
        return False
    spool = Path(os.environ.get("NEOMOON_MERGE_QUEUE") or merge_queue())
    for p in spool.glob("*.json"):
        try:
            e = json.loads(p.read_text())
        except (OSError, ValueError):
            continue
        if e.get("branch") == branch and e.get("state") in ("queued", "landing"):
            return True
    return False


def running_agents():
    """The running agents, as {agent, desc, transcript}: those with a task record, then those of the sessions 2.0
    runs, which also have `commands` (session_agents)."""
    seen = set()
    for p in sorted((SERVICES / "tasks/records").glob("agent-*.json")):
        try:
            r = json.loads(p.read_text())
            if r.get("state") == "running":
                yield {"agent": r["resume"]["agent"], "desc": r.get("title"), "transcript": Path(r["resume"]["transcript"])}
                seen.add(r["resume"]["agent"])
        except (OSError, ValueError, KeyError, TypeError):
            continue
    for a in session_agents.running(SERVICES):
        path = next(STATES.glob(f"{a['role']}-claude/projects/*/*/subagents/agent-{a['agent']}.jsonl"), None)
        if path and a["agent"] not in seen:
            yield {**a, "transcript": path}


def triage_by_stream(call, commands, now):
    """As `triage`, for an agent whose processes are not to be seen from here: its command runs until its session says it ended."""
    if call and call.get("id") in commands:
        secs = now - commands[call["id"]]
        command = " ".join(str((call.get("input") or {}).get("command", "")).split()[:2])
        return ("busy", f"running: {command}, {int(secs // 60)} min", secs)
    return ("dead" if call else "idle", "", 0)


def stalls(state, now):
    """One `agent-stall` alarm per stalled running subagent and episode; open ones in state."""
    open_ = {}
    busy, busy_ = state.get("busy", {}), {}
    old = state.get("stalls", {})
    agents = list(running_agents())
    running = {r["agent"] for r in agents}
    for r in agents:
        path = r["transcript"]
        try:
            last = path.stat().st_mtime
        except OSError:  # the transcript is gone
            continue
        idle = now - last
        if idle > WAIT and waiting_to_land(path):  # waiting to land, not stalled
            continue
        call = pending_call(path) if idle > WAIT else None
        if call and call.get("name") in ("Agent", "Task") and child_of(path, call) in running:
            continue  # waiting for its own subagent, which is looked at itself
        waiting = call is not None
        if idle <= STALL and not waiting:
            continue
        if "commands" in r:
            what, text, secs = triage_by_stream(call, r["commands"], now)
        else:
            what, text, secs = triage(call, PROC, NAP, None, background_calls(path))
        e = old.get(r["agent"])
        after = what == "idle" and after_result(path)
        if after and idle <= GEN:  # the model is writing its next turn: not stalled yet
            b = busy.get(r["agent"], {})
            if b.get("last") != last:
                b = {"last": last, "long": False}
                print(f"{time.strftime('%FT%T')} agent {r['agent']} ({r.get('desc')}): generating ({int(idle // 60)} min)", flush=True)
            busy_[r["agent"]] = b
            continue
        if what in ("busy", "bg"):  # a live process is using CPU: log it, wake only when it runs long
            b = busy.get(r["agent"], {})
            if b.get("last") != last:
                b = {"last": last, "long": False}
                print(f"{time.strftime('%FT%T')} agent {r['agent']} ({r.get('desc')}): {text}", flush=True)
            if secs > LONG and not b["long"]:
                b["long"] = True
                msg = (f"agent {r['agent']} ({r.get('desc')}): still waiting on a background command after "
                       f"{int(secs // 60)} min ({text})" if what == "bg" else
                       f"agent {r['agent']} ({r.get('desc')}): blocked in a foreground command for "
                       f"{int(secs // 60)} min ({text}); it should run in the background")
                alarm("agent-stall", msg)
                print(f"{time.strftime('%FT%T')} {msg}", flush=True)
            b["text"] = text
            busy_[r["agent"]] = b
            continue
        if not e or e["last"] != last:
            if what == "poll":
                msg = (f"agent {r['agent']} ({r.get('desc')}) is polling in the foreground (sleep/tail loop, "
                       f"{int(secs // 60)} min); its brief should use a background run and wait for the notification")
            elif after:
                msg = (f"agent {r['agent']} ({r.get('desc')}) has produced nothing for "
                       f"{int(idle // 60)} min after its last tool result")
            else:
                shown = (call or {}).get("input") or {}
                shown = " ".join(str(shown.get("command") or shown.get("file_path") or "").split())[:120]
                kind = (f"pending {call.get('name')} call with no live process: {shown}" if waiting
                        else "truly idle: no tool call running, no transcript activity")
                msg = (f"agent {r['agent']} ({r.get('desc')}): {kind}, last activity "
                       f"{time.strftime('%T', time.localtime(last))}, idle {int(idle // 60)} min")
            alarm("agent-stall", msg)
            print(f"{time.strftime('%FT%T')} {msg}", flush=True)
            e = {"desc": r.get("desc"), "last": last, "since": now, "waiting": waiting}
        open_[r["agent"]] = e
    state["stalls"] = open_
    state["busy"] = busy_  # agent -> {text, ...}: working, not stalled


EVERY = 60


STALLED = re.compile(r"stall of ([0-9.]+)s")


def new_stalls(path, offset):
    """({slot id: [seconds]}, new offset) of the stalls the editors logged after byte OFFSET; None starts at the end."""
    try:
        size = path.stat().st_size
        offset = size if offset is None else 0 if size < offset else offset
        with path.open("rb") as f:
            f.seek(offset)
            data = f.read()
    except OSError:
        return {}, 0
    data, found = data[: data.rfind(b"\n") + 1], {}
    for line in data.decode(errors="replace").splitlines():
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if isinstance(r, dict) and r.get("kind") == "stall" and (m := STALLED.match(str(r.get("message")))):
            found.setdefault(r.get("slot"), []).append(float(m[1]))
    return found, offset + len(data)


def metrics(state, now, seen):
    """Once a minute, per editor its freezes and the longest (labels daemon, the slot's name), from the stalls it
    logged, and the count of errors per state (errwatch_errors, labels state), into the metrics store. The editor's
    other numbers are container/neomacs-metrics'."""
    old = state.setdefault("metrics", {})
    if now - old.get("ts", 0) < EVERY:
        return
    old["ts"] = int(now)
    states = {"alarmed": 0, "warning": 0, "held": 0}
    for e in seen.values():
        states["warning" if e.get("warning") else "alarmed" if e.get("sent") else "held"] += 1
    rows = [("errwatch_errors", n, {"state": k}) for k, n in states.items()]
    stalled, old["offset"] = new_stalls(SERVICES / "emacs/errors.jsonl", old.get("offset"))
    for slot in editor_slots.load():
        gaps = stalled.get(slot["id"], [])
        rows += [(name, v, {"daemon": slot["name"]}) for name, v in
                 (("emacs_freezes", len(gaps)), ("emacs_max_freeze_s", max(gaps, default=0.0)))]
    shared.record(rows, now, keep_days=30)


def spooled(state):
    """Take the numbers that a role's sandbox could not write into the store itself (neomoon_findings.record). Any role
    can write there: only the names of merges and batches count."""
    offsets = state.setdefault("offsets", {})
    lines, offsets["metrics"] = tail(merge_queue() / "metrics.jsonl", offsets.get("metrics", 0))
    for line in lines:
        try:
            ts, name, labels, value = json.loads(line)
            if re.match(r"(land|gate|batch|elisp)_", name):
                shared.record([(name, value, json.loads(labels))], ts)
        except (ValueError, TypeError):
            pass


def untested(state, now):
    """Tell the mechanic, once a day, of a merge that has waited hours for its test (dev/batch)."""
    log = subprocess.run(["git", "-C", str(REPO), "log", "--format=%ct", "refs/heads/tested..refs/heads/main"],
                         capture_output=True, text=True, check=False).stdout.split()  # nothing where nothing is ever tested
    if log and now - int(log[-1]) > UNTESTED and now - state.get("untested", 0) > 86400:
        hours = int((now - int(log[-1])) / 3600)
        if alarm("repair", f"batch: a merge has waited {hours} h for its test: dev/batch status, and batch.log in the merge queue", "mechanic"):
            state["untested"] = now


def scan(now=None):
    now = now or time.time()
    first = not STATE.exists()
    try:
        state = json.loads(STATE.read_text())
    except (OSError, ValueError):
        state = {}
    offsets = state.setdefault("offsets", {})
    exits = state.setdefault("exits", {})
    seen = state["seen"] = merge(state.get("seen", {}))
    sent = [t for t in state.get("sent", []) if now - t < 3600]
    for source, line, lines, warn in journal() + services(offsets, exits, now) + emacs(offsets):
        sig = signature(source, line)
        e = seen.get(sig)
        if e:
            if source != "journal":  # journal lines repeat on every tick for an hour
                e["count"] += 1
                e["last"] = now
            continue
        seen[sig] = {
            "source": source,
            "line": line[:300],
            "lines": [x[:300] for x in lines[-5:]],
            "first": now,
            "last": now,
            "count": 1,
            "warning": warn,
            "sent": first or warn,
        }
    for k, e in list(seen.items()):
        if noise(e):
            del seen[k]
        else:
            e.setdefault("id", sig_id(k))
            if e["source"] == "service" and (m := TERM_LINE.match(e["line"])):
                loop = looping(exits, m.group(1))  # info, or a crash loop (alarmed as it starts)
                again = loop and e.get("warning") and e["last"] > e.get("sent_at", 0)
                e["sent"] = e["sent"] and not again
                e["warning"] = not loop
    new = sorted((e for e in seen.values() if not e["sent"]), key=lambda e: e["first"])
    if new and len(sent) < RATE:
        send(new)
        for e in new:
            e["sent"] = True
            e["sent_at"] = now
        sent.append(now)
        print(f"{time.strftime('%FT%T')} {len(new)} new errors", flush=True)
    for step in (lambda: stalls(state, now), lambda: metrics(state, now, seen), lambda: spooled(state), lambda: untested(state, now)):
        try:  # a failing extra must not lose the state of the alarms just sent
            step()
        except Exception as e:
            print(f"errwatch: {e!r}", file=sys.stderr, flush=True)
    head = subprocess.run(["git", "-C", str(REPO), "rev-parse", "HEAD"], capture_output=True, text=True).stdout
    if head and head != state.get("head"):
        fixes(state, now)
        state["head"] = head
    heal(state, seen, now)
    state["seen"] = {k: e for k, e in seen.items() if now - e["last"] < KEEP or not e["sent"]}
    state["sent"] = sent
    save(state)


def missing():
    """What the watch lacks here, by name.  A pass takes a source it cannot read as one without
    errors, so only this tells an empty sandbox from a quiet day."""
    msg = os.environ.get("NEOMOON_MSG", "neom-msg")
    box = SERVICES / "bus" / (os.environ.get("NEOMOON_SPEAKER") or "manager")
    writes = (STATE.parent, box, SERVICES / "bus/mechanic", SERVICES / "metrics")
    found = [str(p) for p in writes if not os.access(p, os.W_OK)]
    found += [str(p) for p in (SERVICES / "host/status.json", SERVICES / "emacs/errors.jsonl") if not os.access(p, os.R_OK)]
    found += [] if any(SERVICES.glob("*/log")) else ["the services' logs"]
    for command in (["git", "-C", str(REPO), "rev-parse", "HEAD"], [msg, "--help"]):
        try:
            done = subprocess.run(command, capture_output=True, text=True, check=False)
            why = done.returncode and (done.stderr.strip() or f"exit {done.returncode}")
        except OSError as e:
            why = str(e)
        found += [f"{command[0]}: {why}"] if why else []
    return found


def save(state):
    STATE.parent.mkdir(parents=True, exist_ok=True)
    tmp = STATE.with_suffix(".tmp")
    tmp.write_text(json.dumps(state))
    tmp.replace(STATE)


if __name__ == "__main__":
    if sys.argv[1:] == ["check"]:  # watch.py check: exits 1 and names what is not there
        lacks = missing()
        sys.exit("errwatch: missing: " + "; ".join(lacks) if lacks else 0)
    if sys.argv[1:2] == ["resolve"] and len(sys.argv) == 4:  # watch.py resolve <id> <commit>
        state = json.loads(STATE.read_text())
        resolve(state, sys.argv[2], sys.argv[3], time.time())
        save(state)
        sys.exit()
    if sys.argv[1:2] == ["hotfix"]:  # watch.py hotfix < record.json; prints the entry's id
        state = json.loads(STATE.read_text()) if STATE.exists() else {}
        print(hotfix(state, json.load(sys.stdin), time.time()))
        save(state)
        sys.exit()
    if sys.argv[1:2] in (["workaround"], ["triage"]) and len(sys.argv) == 4:
        # watch.py workaround <id> <what was done>; watch.py triage <id> <why it waits for a real fix>
        state = json.loads(STATE.read_text())
        for e in state["seen"].values():
            if sys.argv[2] in (e.get("id"), *e.get("aliases", [])):
                move(e, {"workaround": "workaround", "triage": "triaged"}[sys.argv[1]], time.time(), sys.argv[3])
        save(state)
        sys.exit()
    while True:
        try:
            scan()
        except Exception as e:  # a bad pass is retried, never a crash loop
            print(f"errwatch: scan failed: {e!r}", file=sys.stderr, flush=True)
        if sys.argv[1:] != ["loop"]:
            break
        time.sleep(15)
