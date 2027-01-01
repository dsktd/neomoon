"""Budget governor: tell the manager how many agents it may start now, when there is work to start.

The usage forecast (usage-db) is the one adviser: its `slots` is how many agents may run at once so
the week lands under its limit.  Every INTERVAL seconds: free = slots - agents at work, 0 while a
game runs or the disk is low -> state.json -> a `budget` alarm when more is free than was told, and
again every ASK_AGAIN seconds while it stays free and the tracker has a startable entry.  An idle
operator of 2.0 is told its next job (`queue-next`), which `tracker next` leaves out.  Every GO_INTERVAL
seconds a role is told of the cards that someone else changed for it (`card_check`).
"""

import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parents[2]), "/opt/neomoon"]  # container/ in the repo, /opt/neomoon deployed
import session_agents  # noqa: E402

del sys.path[:2]

SERVICES = Path(os.environ.get("CLAUDE_SERVICES_DIR", Path.home() / "claude/.services"))
DIR = Path(os.environ.get("BUDGET_DIR", Path(__file__).resolve().parent))
FORECAST = SERVICES / "usage-db/forecast.json"
OLD = 600  # seconds after which the forecast file says that usage-db no longer writes it
INTERVAL = int(os.environ.get("BUDGET_INTERVAL", "60"))
GO_INTERVAL = int(os.environ.get("BUDGET_GO_INTERVAL", "20"))
ASK_AGAIN = 900  # seconds free slots stay unfilled until the manager is asked again
MIN_DISK_GB = 100
STALE = 1800  # seconds of counted tokens after the newest usage sample until it no longer describes the week
WEEK_H = 7 * 24
RESUMED = 600  # seconds a transcript that has not ended its turn counts as working
OPERATOR = "mechanic"  # the role whose tracker entries are its queue
QUIET = 300 + INTERVAL  # seconds of a quiet stream; over the old watch's 300, so that it names first where both look
NAME_AGAIN = 4 * 3600
OWN = ("neomoon", "dotfiles")  # the operator looks after these projects, the manager after the rest
CARD_WORDS = {"new": "new, to triage", "yours": "given to you", "answered": "answered"}
CARDS = 12  # in one message: neom-msg cuts it at 500 bytes
CARD_PAUSE = 40  # seconds between two messages about cards to one role
CARD_HOUR = 20  # such messages to one role in an hour
CARD_DAY = 10  # of them in a day that name the same card: one that flips forever wakes no one forever


def advise(week, slots, agents, hold):
    """The advice from the forecast's WEEK (its `seven_day`) and SLOTS, with AGENTS at work."""
    free = 0 if hold else max(0, slots - agents)
    ends = f"the week ends at {week['projected_at_reset']:.0f}% as is"
    return {
        "target_used": round(week["line"], 2),  # an even pace to the reset
        "line_end": week["line_end"],
        "actual_used": week["used"],
        "projected": round(week["projected_at_reset"], 1),
        "agents": agents,
        "target_agents": slots,
        "slots": free,
        "hold": hold,
        "advice": f"hold ({hold})" if hold else f"+{free} slots ({ends})" if free else f"steady ({ends})",
    }


def unusable(fc, now):
    """Why the forecast FC says nothing about now, or None."""
    if not fc or not fc.get("series"):
        return "no usage forecast"
    if now - fc["now"] > OLD:
        return "the usage forecast is old: is usage-db running?"
    if (fc["tokens_ts"] or 0) - fc["series"][-1]["ts"] > STALE:
        return "usage data is stale"
    if not fc["seven_day"]["hours_left"]:
        return "the week ended and no newer usage data"
    return None


# I/O


def read_json(path, default):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return default


def write_json(path, data):
    tmp = Path(str(path) + ".tmp")
    tmp.write_text(json.dumps(data, indent=1) + "\n")
    tmp.replace(path)


def read_forecast():
    try:
        return json.loads(FORECAST.read_text())
    except (OSError, ValueError) as e:
        print(f"budget-governor: {FORECAST}: {e}", file=sys.stderr, flush=True)
        return None


SCHEMA = (
    "create table if not exists governor (ts integer primary key, actual_used real, "
    "target_used real, projected real, slots integer, agents integer, rate real, "
    "deadline integer, advice text, origin_ts integer, origin_pct real, end_pct real)"
)


def record_tick(path, out, rate, reset):
    """Append one row of this tick to the `governor` table of usage.sqlite (Grafana's page
    Budget reads it).  A busy or missing database costs the row, never the pass."""
    row = (
        out["ts"], out["actual_used"], out["target_used"], out["projected"], out["slots"],
        out["agents"], rate, reset, out["advice"], reset - WEEK_H * 3600, 0, out["line_end"],
    )
    try:
        c = sqlite3.connect(path, timeout=5)
        try:
            c.execute(SCHEMA)
            c.execute("create index if not exists governor_ts on governor (ts)")
            c.execute("insert or replace into governor values (?,?,?,?,?,?,?,?,?,?,?,?)", row)
            c.commit()
        finally:
            c.close()
    except sqlite3.Error as e:
        print(f"budget-governor: {path}: {e}", file=sys.stderr, flush=True)


def gaming():
    """The host service's look for a game (lib/games.nu); a file older than 5 minutes says nothing."""
    st = read_json(SERVICES / "host/status.json", {})
    running = (st.get("game") or {}).get("running") and time.time() - st.get("ts", 0) < 300
    return "game running" if running else None


def resumed(r):
    """An agent reported done that a message set to work again.  One that only waits on a command of
    its own spends nothing, so it is not counted."""
    f = Path((r.get("resume") or {}).get("transcript") or "/")
    try:
        return r.get("state") == "done" and time.time() - f.stat().st_mtime < RESUMED and not handed_back(f)
    except OSError:
        return False


def handed_back(path):
    """True when the last user/assistant record of a transcript ends its turn (as errwatch)."""
    with path.open("rb") as f:
        f.seek(max(0, path.stat().st_size - 65536))
        lines = f.read().decode(errors="replace").splitlines()
    for ln in reversed(lines):
        try:
            r = json.loads(ln)
        except ValueError:
            continue
        if r.get("type") == "user":
            return r.get("toolEndsTurn") is True
        if r.get("type") == "assistant":
            return (r.get("message") or {}).get("stop_reason") == "end_turn"
    return False


def count_agents():
    """Agents at work per role: from the task records, and those of the sessions 2.0 runs from their streams."""
    owners = {f"agent-{a['agent']}".lower(): a["role"] for a in session_agents.running(SERVICES)}
    for p in (SERVICES / "tasks/records").glob("agent-*.json"):
        r = read_json(p, {})
        if r.get("state") == "running" or resumed(r):
            owners[p.stem] = r.get("owner") or "manager"
    return dict(Counter(owners.values()))


def listed(*args):
    """The entries that `tracker ARGS` prints, none when the tracker does not answer."""
    try:
        p = subprocess.run(["tracker", *args], capture_output=True, text=True, timeout=30)
        rows = json.loads(p.stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return []
    return rows if isinstance(rows, list) else []


def queue_top():
    """The first queued agent (`tracker next`: a NEXT entry with its AGENT, BRIEF, MODEL, GO), or
    None when the queue is empty or the tracker does not answer."""
    rows = listed("next")
    return rows[0] if rows else None


def age(path, now):
    try:
        return now - path.stat().st_mtime
    except OSError:
        return None


def queue_next(now, named):
    """Tell the operator its top NEXT entry when it is idle: its session of 2.0 beats, its stream is quiet, and no agent
    works on an entry it has DOING.  The old container's watch names while its stamp `watch-queue` is under an hour old.
    NAMED (id -> when) keeps an entry from being told again within NAME_AGAIN; returns it anew."""
    named = {i: t for i, t in named.items() if now - t < NAME_AGAIN}
    home = SERVICES / OPERATOR
    beat, quiet = age(home / "heartbeat", now), age(home / "stream/stream.jsonl", now)
    stamp = age(home / "watch-queue", now)
    if beat is None or beat > session_agents.STALE or quiet is None or quiet < QUIET or (stamp is not None and stamp < 3600):
        return named
    todo = [e for e in listed("list", "state", "next") if e.get("owner") == OPERATOR]
    if not todo:
        return named
    # priority, then the tracker's queue order, as `claude-mechanic-request queue next` picks
    top = min(todo, key=lambda e: (e.get("priority") or "C", e["order"] if e.get("order") is not None else 10**9, str(e["id"]).zfill(12)))
    if str(top["id"]) in named:
        return named
    doing = {e["id"] for e in listed("list", "state", "doing") if e.get("owner") == OPERATOR}
    if doing & {a["item"] for a in session_agents.running(SERVICES)}:
        return named
    kind = {"A": "bugfix", "B": "feature"}.get(top.get("priority"), "chore")
    text = f"queue-next: {top['id']} ({kind}), {len(todo)} queued; run claude-mechanic-request queue next"
    if alarm(text, "queue-next", OPERATOR):
        named[str(top["id"])] = int(now)
    return named


def launch_alarm(text, top):
    """The alarm text that lets the manager launch the top queued agent in one step: the advice,
    `next: #ID title`, then the `tracker next` entry as JSON, brief included."""
    return f"{text}; next: #{top['id']} {top['title']}\n{json.dumps(top, ensure_ascii=False)}"


def alarm(text, kind="budget", to="manager"):
    """False when it was not delivered: neom-msg exits 0 then too, and says so."""
    msg = os.environ.get("NEOMOON_MSG") or shutil.which("neom-msg") or "neom-msg"
    try:
        done = subprocess.run([msg, "send", to, kind, text], stderr=subprocess.PIPE, text=True, check=False)
        if not done.returncode and "neom-msg: " not in done.stderr:
            return True
        why = done.stderr.strip()
    except OSError as e:
        why = e
    print(f"budget-governor: {kind} alarm not sent: {why}", file=sys.stderr, flush=True)
    return False


def once(now=None):
    now = now or time.time()
    state = read_json(DIR / "state.json", {})
    fc = read_forecast()
    why = unusable(fc, now)
    if why:  # no advice and no alarm; the reason is logged once per stretch
        if state.get("quiet") != why:
            print(f"budget-governor: {why}; no advice", flush=True)
            write_json(DIR / "state.json", {**state, "quiet": why, "ts": int(now)})
        return None
    disk = shutil.disk_usage(DIR).free / 1e9  # in a sandbox SERVICES itself is not on the disk
    hold = gaming() or (f"disk {disk:.0f} GB free" if disk < MIN_DISK_GB else None)
    by_container = count_agents()
    out = {"ts": int(now), "by_container": by_container,
           **advise(fc["seven_day"], fc["slots"], sum(by_container.values()), hold)}
    top = queue_top() if out["slots"] else None
    out["next"] = top and {"id": top["id"], "title": top["title"]}
    # told: the slots the manager knows of, since told_at.  It falls as agents start, which gives the
    # manager the time anew to fill the rest.
    told, before = out["slots"] if top else 0, state.get("told", 0)
    ask = told > before or (told and now - state.get("told_at", 0) >= ASK_AGAIN)
    out["told"], out["told_at"] = told, int(now) if ask or told != before else state.get("told_at", 0)
    if ask:
        alarm(launch_alarm(out["advice"], top))
    # the plan has no 5h window now; the forecast shows one only while it is live
    out["five_back"] = bool(fc["five_hour"])
    if out["five_back"] and not state.get("five_back"):
        alarm(f"5h window is back, resets {fc['five_hour']['resets_at']}; pacing ignores it", "usage-limit")
    out["named"] = queue_next(now, state.get("named", {})) if out["slots"] else state.get("named", {})
    write_json(DIR / "state.json", out)
    record_tick(SERVICES / "usage-db/usage.sqlite", out, fc["agent_slot"]["seven_day_per_hour"],
                fc["seven_day"]["resets_at"])
    return out


def go_check():
    """A queued agent the user marked go-now (S on the board) alarms at once, slots or not, once."""
    top = queue_top()
    go = top["id"] if top and top.get("go") is True else None
    if go != read_json(DIR / "go.json", {}).get("sent"):
        if go is not None:
            alarm(launch_alarm("go now (the user asked for it)", top))
        write_json(DIR / "go.json", {"sent": go})


def reader(role):
    """The role that gets what is sent to ROLE, as neom-msg has it."""
    return os.environ.get("NEOMOON_SPEAKER") or role if role == "manager" else role


def is_role(name):
    """An owner or author is text of a card: a person, or anything.  A role has a heartbeat, an old one when it is off."""
    return bool(name and re.fullmatch("[a-z0-9_-]+", name)) and (SERVICES / reader(name) / "heartbeat").exists()


def card_news(card, old):
    """[(role, kind)] to tell of CARD, whose owner and number of answers per question were OLD at the last look (None: it
    is new).  Nothing of what a role did itself."""
    was_owner, was_answers = old or (None, {})
    owner, news = card.get("owner"), []
    keeper = OPERATOR if card["repo"] in OWN and is_role(OPERATOR) else "manager"
    if card["state"] not in ("DONE", "DROP"):
        if owner and owner != was_owner:
            news.append((owner, "yours", card.get("owner_by")))
        elif not owner and old is None:
            news.append((keeper, "new", card.get("created_by")))
    for q in card["questions"]:
        to = next(filter(is_role, (q["by"], owner)), keeper)
        news += [(to, "answered", a["by"]) for a in q["answers"][was_answers.get(str(q["number"]), 0):]]
    return [(reader(to), kind) for to, kind, by in news if is_role(to) and reader(to) != reader(by)]


def still(card, role, kind):
    """Whether what waited for ROLE still holds."""
    if kind == "answered":
        return True
    owner = card.get("owner")
    return card["state"] not in ("DONE", "DROP") and (reader(owner) == role if kind == "yours" else not owner)


def card_text(cards):
    """Only ids and our own words: any program on the host can write a card."""
    named = [f"card {i}: {', '.join(CARD_WORDS[k] for k in kinds)}" for i, kinds in cards.items()]
    which = f"it with backlog task {next(iter(cards))}" if len(cards) == 1 else "each with backlog task <number>"
    return f"{'; '.join(named)}; read {which} --plain"


def card_check(now=None):
    """Tell each role, in one message, of the cards that someone else gave it, answered or made since the last look.  What a
    role that is off or was told enough is not told waits in cards.json, once per card.  The first look tells nothing."""
    now = now or time.time()
    # the org file does not say who changes an item; an id is checked, as it goes into a message
    cards = {str(c["id"]): c for c in listed("list") if "questions" in c and re.fullmatch("([A-Z]+-)?[0-9]+", str(c["id"]))}
    if not cards:
        return
    state = read_json(DIR / "cards.json", None)
    before = json.dumps(state)
    first = state is None
    state = state or {"seen": {}, "waiting": {}, "told": []}
    seen, waiting = state["seen"], state["waiting"]
    for i, card in cards.items():
        number = i.rpartition("-")[2]  # by which a card was known until it got a project
        old = seen.get(i) or (None if number in cards else seen.pop(number, None))
        for role, kind in [] if first else card_news(card, old):
            kinds = waiting.setdefault(role, {}).setdefault(i, [])
            kinds += [] if kind in kinds else [kind]
        seen[i] = [card.get("owner"), {str(q["number"]): len(q["answers"]) for q in card["questions"]}]
    told = state["told"] = [t for t in state["told"] if now - t[0] < 24 * 3600]
    for role in list(waiting):
        held = {i: [k for k in kinds if still(cards[i], role, k)] for i, kinds in waiting[role].items() if i in cards}
        waiting[role] = held = {i: kinds for i, kinds in held.items() if kinds}
        mine = [(now - at, ids) for at, to, ids in told if to == role]
        beat = age(SERVICES / role / "heartbeat", time.time())
        off = beat is None or beat > session_agents.STALE or not os.access(SERVICES / "bus" / role, os.W_OK)
        if off or any(ago < CARD_PAUSE for ago, _ in mine) or sum(ago < 3600 for ago, _ in mine) >= CARD_HOUR:
            continue
        due = [i for i in held if sum(i in ids for _, ids in mine) < CARD_DAY][:CARDS]
        if due and alarm(card_text({i: held[i] for i in due}), "board", role):
            told.append([int(now), role, due])
            for i in due:
                del held[i]
    state["waiting"] = {role: held for role, held in waiting.items() if held}
    if json.dumps(state) != before:
        write_json(DIR / "cards.json", state)


def missing():
    """What the governor lacks here, by name: a pass takes a source it cannot read as nothing to say."""
    boxes = dict.fromkeys((os.environ.get("NEOMOON_SPEAKER") or "manager", OPERATOR))
    writes = (DIR, SERVICES / "usage-db", *(SERVICES / "bus" / box for box in boxes))
    found = [f"{p}, writable" for p in writes if not os.access(p, os.W_OK)]
    reads = (SERVICES / "tasks/records", SERVICES / "host/status.json", Path.home() / "claude/context/tracker.org")
    found += [str(p) for p in reads if not os.access(p, os.R_OK)]
    for command in (["tracker", "next"], [os.environ.get("NEOMOON_MSG", "neom-msg"), "--help"]):
        try:
            done = subprocess.run(command, capture_output=True, text=True, timeout=30, check=False)
            why = done.returncode and (done.stderr.strip() or f"exit {done.returncode}")
        except (OSError, subprocess.SubprocessError) as e:
            why = str(e)
        found += [f"{' '.join(command)}: {why}"] if why else []
    return found


def main():
    if sys.argv[1:] == ["check"]:
        lacks = missing()
        sys.exit("budget-governor: missing: " + "; ".join(lacks) if lacks else 0)
    if sys.argv[1:] == ["once"]:
        print(json.dumps(once(), indent=1))
        return
    due = 0.0
    while True:
        try:
            if time.time() >= due:
                due = time.time() + INTERVAL
                once()
            go_check()
            card_check()
        except Exception as e:  # one bad pass must not end the timer
            print(f"budget-governor: pass failed: {e!r}", file=sys.stderr, flush=True)
        time.sleep(min(GO_INTERVAL, INTERVAL))


if __name__ == "__main__":
    main()
