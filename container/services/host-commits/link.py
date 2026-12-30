"""host-commits: the container end of the link between the user's hosts. Each host has the others' launcher
commits within minutes (docs/host-commits.md), a role can send a role of another host a short note
(docs/remote-run.md), and an editor there can follow the sessions here (docs/session-shim.md).

  link.py loop          serve this host's main to the others, and every 2 minutes fetch theirs into
                        refs/remotes/hosts/<host> and take it in (bin/neom-land take); put the notes
                        that other hosts send on the bus of the role they are for; join an editor of
                        another host to the session it follows, reading only
  link.py pipe <host>   the transport of that fetch: stdin and stdout are joined to <host>'s git
  link.py note <role>@<host> <message>
                        send a note (what `neom-msg send <role>@<host> <message>` runs): exit 0
                        delivered, 1 refused or unreachable, with the reason

All go through the socket of the host's unit neomoon-run, which alone reaches the other hosts and lets
them in. It passes bytes on; git runs only here. A host sees main and no other branch.

The mechanic hears of editor code that came in (`join: took in ...`, a routine wake; other commits need
nothing of it and wake nobody) and of a join that is its to resolve (`join: conflict ...`), once per commit of the other host. state.json has the last answer
for each host.
"""

import json
import os
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SERVICES = Path(os.environ.get("CLAUDE_SERVICES_DIR") or Path.home() / "claude/.services")
REPO = Path(os.environ.get("REPO") or Path.home() / "claude/_tools/neomoon")
SOCKET = SERVICES / "remote-run/sock"
EVERY = 120
EDITOR = "container/emacs-next"  # what the mechanic loads into the running editor
MAIN_ONLY = ["-c", "transfer.hideRefs=refs/", "-c", "transfer.hideRefs=!refs/heads/main"]


def unit(request):
    """A connection to the host's unit that has been sent REQUEST."""
    s = socket.socket(socket.AF_UNIX)
    try:
        s.connect(str(SOCKET))
        s.sendall(json.dumps(request).encode() + b"\n")
    except OSError:
        s.close()
        raise
    return s


def ask(**request):
    """A connection to the unit that asks for commits."""
    return unit({"commits": True, **request})


def answer(s):
    """The JSON line S says next, and not a byte more: what follows is git's. None at its end."""
    line = b""
    while not line.endswith(b"\n"):
        if not (c := s.recv(1)):
            return None
        line += c
    return json.loads(line)


def git(*args, **kw):
    return subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=True, **kw)


def rev(ref):
    return git("rev-parse", "-q", "--verify", ref).stdout.strip()


def pipe(host):
    with ask(host=host) as s:
        said = answer(s) or {"refused": "the connection ended"}
        if "refused" in said:
            print(said["refused"], file=sys.stderr)
            return 1

        def up():
            while data := os.read(0, 65536):
                s.sendall(data)
            s.shutdown(socket.SHUT_WR)

        threading.Thread(target=up, daemon=True).start()
        while data := s.recv(65536):
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
    return 0


def serve_one():
    """Wait until another host fetches, and leave it to git."""
    with ask(serve=True) as s:
        if answer(s) is None:
            raise ConnectionError("the unit went away")
        repo = git("rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip()
        p = subprocess.Popen(["git", *MAIN_ONLY, "upload-pack", "--strict", "--timeout=60", repo], stdin=s, stdout=s)
    threading.Thread(target=p.wait, daemon=True).start()


def serve(one):
    while True:
        try:
            one()
        except (OSError, ValueError):  # no unit, or it was restarted
            time.sleep(15)


def put(note):
    """Put NOTE, `{"from": HOST, "to": ROLE, "msg": TEXT}` of the unit, on the role's bus. The answer
    for the sender. The unit has checked the note; only here are the roles known."""
    bus = Path(os.environ.get("NEOMOON_BUS") or SERVICES / "bus")
    roles = sorted(p.parent.name for p in bus.glob("*/reader-ok"))
    to = note["to"]
    if to == "manager":  # without its session the role in its place reads it
        to = os.environ.get("NEOMOON_SPEAKER") or to
    if to not in roles:
        return {"refused": f"no role {to} has a bus there; there are: {', '.join(roles) or 'none'}"}
    env = {k: v for k, v in os.environ.items() if k != "NEOMOON_VIA"}
    env.update(NEOMOON_BUS=str(bus), NEOMOON_ROLE=f"host:{note['from']}")
    p = subprocess.run(["neom-msg", "send", to, "host-message", note["msg"]], env=env, capture_output=True, text=True, timeout=10)
    # the bus door exits 0 when it could not deliver, and says so
    if p.returncode or p.stderr.strip():
        return {"refused": f"the bus there did not take it: {p.stderr.strip()[-200:]}"}
    # its session's reader touches reader-ok every minute
    reads = time.time() - (bus / to / "reader-ok").stat().st_mtime < 180
    return {"ok": f"delivered to {to}" + ("" if reads else ", whose session is not reading now: it gets it when it next runs")}


def answer_note(s, note):
    with s:
        try:
            said = put(note)
        except (OSError, subprocess.SubprocessError) as err:
            said = {"refused": f"the bus there did not take it: {err}"[:300]}
        s.sendall(json.dumps(said).encode() + b"\n")


def take_note():
    """Wait until another host sends a note, and answer it while the next one is waited for."""
    s = unit({"note": True, "serve": True})
    note = answer(s)
    if not note or "msg" not in note:  # the unit went away, or is one that knows no notes
        s.close()
        raise ConnectionError("no notes from this unit")
    threading.Thread(target=answer_note, args=(s, note), daemon=True).start()


def roles():
    """The roles here that have a session, in the registry's order."""
    file = os.environ.get("ROLES_FILE") or "/opt/neomoon-launcher/container/roles.json"
    known = json.loads(Path(file).read_text())
    try:
        known["manager"]["name"] = json.loads((SERVICES / "identities/agent.json").read_text())["name"]
    except (OSError, ValueError, KeyError, TypeError):
        pass  # the host gave the manager no name of its own
    return [{"key": key, "name": role.get("name") or key.capitalize(), "colour": role.get("colour")}
            for key, role in known.items() if (SERVICES / key / "stream/shim.sock").exists()]


def refusal(line):
    """None when LINE, one that a follower says to a session, only reads or marks what the user has
    read; else the answer to it."""
    try:
        said = json.loads(line)
        if said["op"] in ("hello", "snapshot", "get", "read"):
            return None
        return json.dumps({"type": "ack", "id": said.get("id"), "ok": False, "error": "from another host a session is only read"})
    except (ValueError, KeyError, TypeError):
        return json.dumps({"type": "error", "error": "that is no request"})


def follow(s, role, host):
    """Join S, a follower on HOST, to the session of ROLE until one of them goes. Only what
    reads is passed on; the rest is refused here."""
    with s, socket.socket(socket.AF_UNIX) as own:
        try:
            if not role:
                s.sendall(json.dumps({"you": host, "roles": roles()}).encode() + b"\n")
                return
            own.connect(str(SERVICES / role / "stream/shim.sock"))
        except (OSError, ValueError):
            return  # no session now: the follower sees the end and tries again
        lock = threading.Lock()

        def down():
            try:
                for line in own.makefile("rb"):
                    with lock:
                        s.sendall(line)
            except OSError:
                pass
            hang_up(s)

        threading.Thread(target=down, daemon=True).start()
        try:
            with s.makefile("rb") as says:
                while (line := says.readline(65536)).endswith(b"\n"):
                    if (no := refusal(line)) is None:
                        own.sendall(line)
                    else:
                        with lock:
                            s.sendall(no.encode() + b"\n")
        except OSError:
            pass
        hang_up(own)


def hang_up(s):
    try:
        s.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass


def serve_session():
    """Wait until another host follows a session, and serve it while the next one is waited for."""
    s = unit({"session": True, "serve": True})
    told = answer(s)
    if not told or "session" not in told:  # the unit went away, or is one that knows no sessions
        s.close()
        raise ConnectionError("no sessions from this unit")
    threading.Thread(target=follow, args=(s, told["session"], told["from"]), daemon=True).start()


def send(address, text):
    """Send TEXT to ADDRESS, `<role>@<host>`."""
    role, _, host = address.partition("@")
    mine = os.environ.get("NEOMOON_ROLE") or os.environ.get("CLAUDE_ROLE") or "host"
    try:
        with unit({"host": host, "note": {"to": role, "role": mine, "text": text}}) as s:
            said = answer(s) or {"refused": "the connection ended: it may or may not have arrived"}
    except (OSError, ValueError):
        said = {"refused": "no other host can be reached from here: the user sets it up (docs/remote-run.md)"}
    told = "".join(c if c.isprintable() else " " for c in str(said.get("ok") or said.get("refused")))
    if "ok" in said:
        print(f"{host}: {told}")
        return 0
    print(f"neom-msg: not delivered: {told}", file=sys.stderr)
    return 1


def hosts():
    """The hosts whose commits travel to and from here."""
    try:
        with ask() as s:
            return (answer(s) or {}).get("out", "").split()
    except (OSError, ValueError):
        return []


def tell(msg):
    msg = "".join(c if c.isprintable() else " " for c in msg)[:480]
    subprocess.run(["python3", str(REPO / "bin/claude-mechanic-request"), "repair", msg], check=False)


def take(host, last):
    """Fetch and take in HOST's main. LAST is this function's last answer for it; the new one."""
    ref = f"refs/remotes/hosts/{host}"
    r = git("-c", "protocol.ext.allow=always", "-c", "fetch.fsckObjects=true", "fetch", "-q", "--no-tags", "--no-write-fetch-head",
            f"ext::python3 -I {HERE / 'link.py'} pipe {host}", f"+refs/heads/main:{ref}", timeout=700)
    if r.returncode:
        return {**last, "fetch": r.stderr.strip()[-300:]}
    mine, theirs = rev("main"), rev(ref)
    seen = {"theirs": theirs, "mine": mine, "fetched": int(time.time())}
    if git("merge-base", "--is-ancestor", theirs, "main").returncode == 0:
        return {**seen, "state": "same" if mine == theirs else "ahead"}
    if last.get("state") in ("theirs", "conflict", "gate-failed") and (last["mine"], last["theirs"]) == (mine, theirs):
        return {**last, "fetched": seen["fetched"]}
    p = subprocess.run(["python3", str(REPO / "bin/neom-land"), "take", host, "wait", "600"], capture_output=True, text=True)
    if p.returncode == 0:
        news = git("log", "--no-merges", "--format=%s", f"{mine}..{theirs}", "--", EDITOR).stdout.splitlines()
        if news:
            tell(f"join: {p.stdout.strip()}, editor code: {' | '.join(news)}")
        return {**seen, "mine": rev("main"), "state": "joined"}
    state, _, text = p.stderr.strip().removeprefix("neom-land: ").partition(": ")
    if p.returncode == 1 and (last.get("told"), last.get("state")) != (theirs, state):
        tell(f"join: {state} with {host}: {text}")
        seen["told"] = theirs
    elif last.get("told") == theirs:
        seen["told"] = theirs
    return {**seen, "state": state, "text": text}


def loop():
    # an editor asks for all its sessions at once: several wait
    for one in (serve_one, take_note, serve_session, serve_session, serve_session):
        threading.Thread(target=serve, args=(one,), daemon=True).start()
    path = HERE / "state.json"
    try:
        state = json.loads(path.read_text())
    except (OSError, ValueError):
        state = {}
    while True:
        names = hosts() if REPO.is_dir() else []
        for host in names:
            last = state.get(host, {})
            try:
                new = take(host, last)
            except (OSError, subprocess.SubprocessError) as err:
                new = {**last, "fetch": str(err)[-300:]}
            shown = [new.get(k) for k in ("state", "text", "fetch", "theirs")]
            if shown != [last.get(k) for k in ("state", "text", "fetch", "theirs")]:
                print(time.strftime("%F %T"), host, *(x for x in shown if x), flush=True)
            state[host] = new
        if names:
            tmp = path.with_suffix(".tmp")
            tmp.write_text(json.dumps(state, indent=1))
            tmp.replace(path)
        time.sleep(EVERY)


if __name__ == "__main__":
    if sys.argv[1:2] == ["pipe"] and len(sys.argv) == 3:
        sys.exit(pipe(sys.argv[2]))
    if sys.argv[1:2] == ["note"]:
        if len(sys.argv) != 4 or "@" not in sys.argv[2]:
            print("usage: neom-msg send <role>@<host> <message>", file=sys.stderr)
            sys.exit(2)
        sys.exit(send(sys.argv[2], sys.argv[3]))
    if sys.argv[1:] != ["loop"]:
        sys.exit(__doc__)
    loop()
