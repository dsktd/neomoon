#!/usr/bin/env python3
"""netwatch: says in one plain line what is wrong with the network, or nothing.

`watch.py loop` (the service) looks every 10 s; `watch.py` looks once and prints what it saw.

One look (`look`) asks four things from inside the container, where the sessions run: how long a name takes,
how many of a few packets to the internet come back, whether the router answers, whether Claude's API does.
What only the machine knows, the device and the router's address, comes from host/status.json.
`verdict` turns the looks into (KIND, TEXT). BREAK bad looks in a row make it broken, so one lost packet says
nothing. MEND good ones make it sound again; after an outage one is enough when the API answered: the line stood
for half a minute after a start while the answers came (#82).

state.json: {"ok", "kind", "text", "since", "at"}, written when one of them but `at` changes.
log.jsonl:  a line for each change. On a break the user gets one desktop notification and the host is asked
for its side (request kind `netlog`, bin/neom-netlog), which lands in evidence/. Both wait QUIET s after the
last time, so a network that comes and goes is one notification, not twenty.
"""

import json
import os
import socket
import struct
import subprocess
import sys
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SERVICES = Path(os.environ.get("NEOMOON_SERVICES", Path.home() / "claude/.services"))
HERE = SERVICES / "netwatch"
API = "api.anthropic.com"
OUTSIDE = ("1.1.1.1", "8.8.8.8")
EVERY = 10
PACKETS = 3  # to each of OUTSIDE in one look
WINDOW = 3  # looks the packet loss is counted over
LOSS = 0.25
SLOW = 2.0  # seconds for a name; a dead first name server costs 5
BREAK, MEND = 2, 3
OUTAGE = ("unplugged", "network", "internet", "dns", "api")  # gone, not just bad: over with the first answer
QUIET = 600
API_EVERY = 60  # while all is well; at every look otherwise


def ask(server, timeout=1.5):
    """Does the name server SERVER answer one question?"""
    query = struct.pack(">HHHHHH", os.getpid() & 0xFFFF, 0x100, 1, 0, 0, 0) + b"\x03api\x09anthropic\x03com\x00" + struct.pack(">HH", 1, 1)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(timeout)
        try:
            s.sendto(query, (server, 53))
            return bool(s.recv(512))
        except OSError:
            return False


def name_time():
    """Seconds to look the API's name up as every program here does, None when it fails."""
    start = time.monotonic()
    try:
        done = subprocess.run(["getent", "ahostsv4", API], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=8)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return time.monotonic() - start if done.returncode == 0 else None


def api_answers():
    """Does the API answer over HTTPS, whatever it says? 5xx is not an answer."""
    try:
        out = subprocess.run(["curl", "-s", "-o", "/dev/null", "-m", "12", "-w", "%{http_code}", f"https://{API}/"],
                             capture_output=True, text=True, timeout=15).stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    return out.isdigit() and 100 <= int(out) < 500


def host_net(now):
    """The machine's {device, wifi, gateway} from host/status.json; {} when that is old or missing."""
    try:
        status = json.loads((SERVICES / "host/status.json").read_text())
        net = status["net"]
        return net if now - status["ts"] < 90 and isinstance(net, dict) else {}
    except (OSError, ValueError, KeyError, TypeError):
        return {}


def look(now, check_api=True):
    net = host_net(now)
    with ThreadPoolExecutor(16) as pool:
        name = pool.submit(name_time)
        api = pool.submit(api_answers) if check_api else None
        router = pool.submit(ask, net["gateway"]) if net.get("gateway") else None
        packets = [pool.submit(ask, server) for _ in range(PACKETS) for server in OUTSIDE]
        return {
            "net": net,
            "name": name.result(),
            "api": api.result() if api else None,  # None: not asked
            "router": router.result() if router else None,
            "sent": len(packets),
            "back": sum(p.result() for p in packets),
        }


def verdict(looks):
    """(KIND, TEXT) of what is wrong by the newest of LOOKS, (None, "") when nothing is.

    What the sessions need decides: a name and the API. That the outside name servers do not answer alone is
    no fault: some networks block them."""
    now = looks[-1]
    net, name, api, back = now["net"], now["name"], now["api"], now["back"]
    if net and not net.get("device") and not back:
        return "unplugged", "No network: the machine is not connected"
    if name is None:
        if back:
            return "dns", "DNS does not answer: names cannot be looked up, the network itself works"
        if now["router"]:
            return "internet", "No internet: the router answers, nothing behind it does"
        return "network", "No network: nothing answers" + (", the router neither" if now["router"] is False else "")
    recent = looks[-WINDOW:]
    sent, lost = sum(x["sent"] for x in recent), sum(x["sent"] - x["back"] for x in recent)
    # none came back at all: they are blocked here, not lost
    if any(x["back"] for x in recent) and lost / sent >= LOSS:
        return "loss", f"{'Wi-Fi' if net.get('wifi') else 'The network'} is dropping packets: {lost} of {sent} lost"
    if name >= SLOW:
        return "slow-dns", f"DNS is slow: {name:.0f} s per lookup"
    if api is False:
        return "api", "Claude's API does not answer; the network works"
    return None, ""


class Watch:
    """The state over the looks; `step` takes one look and says what changed: "broke", "mended" or None."""

    def __init__(self, state=None):
        self.state = {"ok": True, "kind": None, "text": "", "since": None, **(state or {})}
        self.looks, self.bad, self.good = [], 0, 0

    def step(self, seen, now):
        back = self.state["kind"] in OUTAGE and seen["name"] is not None and seen["api"]
        # the packets of an outage are not packets lost since
        self.looks = [seen] if back else [*self.looks, seen][-WINDOW:]
        kind, text = verdict(self.looks)
        self.bad, self.good = (self.bad + 1, 0) if kind else (0, self.good + 1)
        if kind and (self.bad >= BREAK or not self.state["ok"]):
            broke = self.state["ok"]
            # counted numbers in the text change at every look: the line keeps the first of a kind
            if broke or kind != self.state["kind"]:
                self.state.update(ok=False, kind=kind, text=text)
            if broke:
                self.state["since"] = int(now)
                return "broke"
        elif not kind and not self.state["ok"] and (back or self.good >= MEND):
            self.state = {"ok": True, "kind": None, "text": "", "since": int(now)}
            return "mended"
        return None

    def woke(self):
        """The machine slept: what was seen before says nothing about now."""
        self.looks, self.bad, self.good = [], 0, 0


def write(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data) + "\n")
    tmp.replace(path)


def notify(title, text):
    try:
        subprocess.run(["notify-send", "-a", "Neomoon", title, text], timeout=5, check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired):
        pass  # the editor shows it all the same


def ask_host(now):
    """Have the host save what its network did (answered by bin/neom-host)."""
    spool = SERVICES / "host/requests"
    ident = f"netlog-{int(now)}-{uuid.uuid4().hex[:6]}"
    try:
        tmp = spool / f".{ident}.tmp"
        tmp.write_text(json.dumps({"id": ident, "kind": "netlog", "from": "manager", "ts": int(now), "args": {}}))
        tmp.replace(spool / f"{ident}.json")
    except OSError as e:
        print(f"netwatch: could not ask the host: {e}", flush=True)


def span(seconds):
    return f"{seconds:.0f} s" if seconds < 90 else f"{seconds / 60:.0f} min"


class Teller:
    """Tells the user of a break and of its end, and asks for evidence, at most once in QUIET s."""

    def __init__(self):
        self.last, self.told, self.since = -QUIET, False, 0

    def tell(self, change, state, now):
        if change == "broke":
            self.since = now
            self.told = now - self.last >= QUIET
            if self.told:
                self.last = now
                notify("Network trouble", state["text"])
                ask_host(now)
        elif change == "mended" and self.told:
            self.told = False
            notify("The network is back", f"It was gone or bad for {span(now - self.since)}.")


def loop():
    HERE.mkdir(parents=True, exist_ok=True)
    file = HERE / "state.json"
    try:
        old = json.loads(file.read_text())
        old = {k: old[k] for k in ("ok", "kind", "text", "since")}
    except (OSError, ValueError, KeyError, TypeError):
        old = None
    watch, teller, shown, asked, last = Watch(old), Teller(), None, 0, time.time()
    while True:
        now = time.time()
        if now - last > EVERY + 60:
            watch.woke()
        last = now
        check_api = watch.bad > 0 or not watch.state["ok"] or now - asked >= API_EVERY
        if check_api:
            asked = now
        change = watch.step(look(now, check_api), now)
        if watch.state != shown:
            write(file, {**watch.state, "at": int(now)})
            shown = dict(watch.state)
        if change:
            with (HERE / "log.jsonl").open("a") as f:
                f.write(json.dumps({"ts": int(now), "change": change, **watch.state}) + "\n")
            print(f"{time.strftime('%FT%T')} {change}: {watch.state['text']}", flush=True)
            teller.tell(change, watch.state, now)
        time.sleep(max(1, EVERY - (time.time() - now)))


if __name__ == "__main__":
    if sys.argv[1:] == ["loop"]:
        loop()
    elif not sys.argv[1:]:
        seen = look(time.time())
        print(json.dumps({**seen, "verdict": verdict([seen])[1] or "fine"}))
    else:
        sys.exit(__doc__)
