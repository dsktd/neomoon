# python3 -I swap.py: the test role under 2.0's trial on this host, with a real claude. A new
# generation takes over in the middle of its turn, then the starter restarts in the middle of the
# next one. claude, its messages and its journal must come through both.
#
# Needs programs.neomoon.v2Trial (docs/operating.md) and the signed-in role that try.sh makes. The new
# generation is the running one's program under the next number, so nothing is built.

import json
import os
import random
import re
import socket
import subprocess
import sys
import time
from pathlib import Path

HOME = Path.home()
TRIAL = HOME / ".local/state/neomoon-v2"
STATE = TRIAL / "state"
GENERATIONS = TRIAL / "generations"
SPEC = HOME / ".local/state/neomoon-try/unit/role.json"
UNIT = "neomoon-v2-trial.service"
SESSION = f"swap-{int(time.time())}"
# how long claude's tool call lasts: the swap must fit into it
TOOL_S = int(os.environ.get("SWAP_TOOL_S", "45"))

failed = False


def point(ok, what):
    global failed
    failed |= not ok
    print(f"{'PASS' if ok else 'FAIL'} {what}", flush=True)


def run(*args):
    done = subprocess.run([str(a) for a in args], capture_output=True, text=True)
    if done.returncode != 0:
        sys.exit(f"{Path(str(args[0])).name} {args[1]} failed: {done.stderr.strip()}")
    return done.stdout


def health(limit=60):
    """The answer, and how long it took: a call made during a swap waits for the new one."""
    begin = time.monotonic()
    line = ""
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(limit)
        try:
            s.connect(str(STATE / "neomoon.sock"))
            s.sendall(b'{"ask":"health"}\n')
            line = s.makefile().readline()
        except OSError:
            pass  # one that ended while it was asked
    return (json.loads(line) if line else {}), time.monotonic() - begin


def until(what, limit, test):
    end = time.monotonic() + limit
    while time.monotonic() < end:
        found = test()
        if found:
            return found
        time.sleep(0.2)
    sys.exit(f"{what}: not within {limit} s")


def show(unit, *properties):
    lines = run("systemctl", "--user", "show", *(f"-p{p}" for p in properties), unit)
    return dict(line.split("=", 1) for line in lines.splitlines())


class Session:
    def __init__(self, neomoon):
        self.neomoon = neomoon
        self.said = []
        self.unit = self.journal = None

    def say(self, text):
        self.said.append(run(self.neomoon, "say", STATE, SESSION, text).split()[0])

    def start(self):
        out = run(self.neomoon, "start", STATE, SESSION, SPEC)
        found = re.search(r"^run (\d+) in ([^;]+);", out, re.M)
        if not found:
            sys.exit(f"start said: {out}")
        self.unit = found[2]
        self.journal = STATE / "sessions" / SESSION / f"{found[1]}.journal"

    def lines(self):
        whole = self.journal.read_bytes().rpartition(b"\n")[0] if self.journal else b""
        return [json.loads(line) for line in whole.splitlines()]

    def results(self):
        return [e for e in self.lines() if e.get("type") == "result"]

    def in_tool(self, word):
        """claude has called the tool that will say this word."""
        return any(
            part.get("type") == "tool_use" and word in json.dumps(part)
            for e in self.lines()
            if e.get("type") == "assistant"
            for part in e["message"]["content"]
        )

    def status(self):
        """What the store says: the session's own fields and each message's state."""
        out = run(self.neomoon, "status", STATE)
        found = re.search(rf"^{SESSION} (.*)\n((?:  .*\n)*)", out, re.M)
        fields = dict(f.split("=", 1) for f in found[1].split())
        return fields, dict(line.split()[:2] for line in found[2].splitlines())

    def settled(self):
        fields, messages = self.status()
        return (
            fields["state"] == "idle"
            and all(messages.get(uuid) == "confirmed" for uuid in self.said)
            and int(fields["read"]) == self.journal.stat().st_size
        )

    def through(self, what, change):
        """One turn with `change` in the middle of its tool call, and a second message after it."""
        word, second = (f"moon{random.randrange(10**8):08}" for _ in range(2))
        before = len(self.results())
        self.say(
            f"Run exactly this with your Bash tool, in the foreground, with a timeout of 120000: "
            f"sleep {TOOL_S}; echo {word}\nThen tell me the word it printed."
        )
        if not self.unit:
            self.start()
        until("claude calls the tool", 90, lambda: self.in_tool(word))
        claude = show(self.unit, "InvocationID", "MainPID")
        changed = change()
        point(len(self.results()) == before, f"{what}: it was over while the turn was open")
        self.say(f"Tell me this word too: {second}")
        until("the end of the turn", TOOL_S + 120, self.settled)
        answers = " ".join(str(e.get("result")) for e in self.results()[before:])
        point(word in answers and second in answers, f"{what}: claude answered both messages")
        same = show(self.unit, "InvocationID", "MainPID") == claude and claude["MainPID"] != "0"
        point(same, f"{what}: it is the same claude")
        replays = [e.get("uuid") for e in self.lines() if e.get("isReplay")]
        once = all(replays.count(uuid) == 1 for uuid in self.said)
        point(once, f"{what}: each message reached it once")
        return changed


def add_generation(old):
    out = run("neomoon-v2-add", (GENERATIONS / old).resolve())
    new = re.search(r"^generation (\d+):", out, re.M)[1]
    longest = 0

    def taken():
        nonlocal longest
        answer, took = health()
        longest = max(longest, took)
        return answer.get("generation") == new and answer["ok"]

    until(f"generation {new} answers", 90, taken)
    print(f"     generation {new} took over from {old}; the longest call waited {longest:.1f} s")
    return new


def restart():
    before = show(UNIT, "MainPID")
    run("systemctl", "--user", "restart", UNIT)
    until("the starter answers", 60, lambda: health()[0].get("ok"))
    point(show(UNIT, "MainPID") != before, "the starter is a new process")


def main():
    # neomoon-v2-add would wait for another build, longer than claude's turn lasts: so all of this is one build
    if "NEOMOON_TURN" not in os.environ:
        turn = Path(__file__).resolve().parents[3] / "container/shims/neom-turn"
        python = [sys.executable, "-I"]
        os.execv(sys.executable, [*python, str(turn), "--", *python, __file__])
    if not SPEC.exists():
        sys.exit(f"no {SPEC}: run try.sh first")
    answer, _ = health()
    if not answer.get("ok"):
        sys.exit(f"the trial is not well: {answer}")
    old = answer["generation"]
    session = Session((GENERATIONS / old).resolve() / "bin/neomoon")
    print(f"generation {old} runs; session {SESSION}", flush=True)
    try:
        new = session.through("swap", lambda: add_generation(old))
        session.through("restart", restart)
        # one that was judged bad would have been taken back
        point(health()[0].get("generation") == new, f"generation {new} still runs")
    finally:
        if session.unit:
            subprocess.run([session.neomoon, "stop", STATE, SESSION])
    return failed


sys.exit(main())
