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
                        delivered, 1 refused or unreachable, with the reason. Where the socket is
                        not (a 2.0 sandbox) the note is left in the role's box of the bus, and `loop`
                        sends it.

All go through the socket of the host's unit neomoon-run, which alone reaches the other hosts and lets
them in. It passes bytes on; git runs only here. A host sees main and no other branch.

The mechanic hears of editor code that came in (`join: took in ...`, a routine wake; other commits need
nothing of it and wake nobody) and of a join that is its to resolve (`join: conflict ...`), once per commit of the other host. state.json has the last answer
for each host.
"""

import json
import os
import re
import secrets
import socket
import stat
import subprocess
import sys
import threading
import time
from contextlib import suppress
from pathlib import Path

HERE = Path(__file__).resolve().parent
SERVICES = Path(os.environ.get("CLAUDE_SERVICES_DIR") or Path.home() / "claude/.services")
REPO = Path(os.environ.get("REPO") or Path.home() / "claude/_tools/neomoon")
SOCKET = SERVICES / "remote-run/sock"
EVERY = 120
EDITOR = "container/emacs-next"  # what the mechanic loads into the running editor
ANSWERED = 25  # how long `loop` waits for the unit's answer to a note from a folder
WAIT = 30  # how long the sender waits for `loop`
STALE = 300  # what is left in such a folder this long is removed, unsent
LONGEST = 4096  # bytes of a request or a reply
REQUEST = re.compile(r"([0-9a-f]{32})\.json")
UNREACHABLE = "no other host can be reached from here: the user sets it up (docs/remote-run.md)"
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


def bus_dir():
    return Path(os.environ.get("NEOMOON_BUS") or SERVICES / "bus")


def put(note):
    """Put NOTE, `{"from": HOST, "to": ROLE, "msg": TEXT}` of the unit, on the role's bus. The answer
    for the sender. The unit has checked the note; only here are the roles known."""
    bus = bus_dir()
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


def through(host, note, wait=None):
    """Hand NOTE to the unit for HOST; what it said. OSError when the unit cannot be reached."""
    s = unit({"host": host, "note": note})
    with s:
        s.settimeout(wait)
        try:
            return answer(s) or {"refused": "the connection ended: it may or may not have arrived"}
        except (OSError, ValueError):
            return {"refused": "no answer: it may or may not have arrived"}


def notes(box):
    """The folder in the box BOX of the bus where notes wait for `loop`, open. No link is gone through:
    others can write there."""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    top = os.open(box, flags)
    try:
        return os.open("hosts", flags, dir_fd=top)
    finally:
        os.close(top)


def read(folder, name):
    """What the plain file NAME in FOLDER says, or ValueError. It never waits, as on a pipe."""
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise ValueError("no plain file")
        data = os.read(fd, LONGEST + 1)
    finally:
        os.close(fd)
    if len(data) > LONGEST:
        raise ValueError("too long")
    return json.loads(data)


def write(folder, name, value):
    """Make the new file NAME in FOLDER with VALUE; it is there whole or not at all."""
    tmp = f"{name}.tmp"
    with suppress(FileNotFoundError):
        os.unlink(tmp, dir_fd=folder)
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    with os.fdopen(fd, "w") as f:
        json.dump(value, f)
    os.replace(tmp, name, src_dir_fd=folder, dst_dir_fd=folder)


def leave(role, note):
    """Leave NOTE in ROLE's box for `loop`, and wait for what it says."""
    name = secrets.token_hex(16)
    request, reply = f"{name}.json", f"{name}.reply"
    try:
        box = bus_dir() / role
        (box / "hosts").mkdir(exist_ok=True)
        folder = notes(box)
    except OSError:
        return {"refused": UNREACHABLE}
    try:
        write(folder, request, note)
        end = time.monotonic() + WAIT
        while time.monotonic() < end:
            with suppress(FileNotFoundError):
                return read(folder, reply)
            time.sleep(0.2)
        try:
            os.unlink(request, dir_fd=folder)
        except FileNotFoundError:
            return {"refused": f"no answer in {WAIT} s: it may or may not have arrived"}
        return {"refused": f"no answer in {WAIT} s, so it was not sent: does host-commits run?"}
    except (OSError, ValueError) as err:
        return {"refused": f"the note's folder failed, it may or may not have arrived: {err}"}
    finally:
        for left in (request, reply):
            with suppress(OSError):
                os.unlink(left, dir_fd=folder)
        os.close(folder)


def send(address, text):
    """Send TEXT to ADDRESS, `<role>@<host>`."""
    role, _, host = address.partition("@")
    mine = os.environ.get("NEOMOON_ROLE") or os.environ.get("CLAUDE_ROLE") or "host"
    try:
        said = through(host, {"to": role, "role": mine, "text": text})
    except OSError:
        said = leave(mine, {"to": address, "text": text})
    if not isinstance(said, dict):
        said = {"refused": "the answer was none: it may or may not have arrived"}
    told = "".join(c if c.isprintable() else " " for c in str(said.get("ok") or said.get("refused")))
    if "ok" in said:
        print(f"{host}: {told}")
        return 0
    print(f"neom-msg: not delivered: {told}", file=sys.stderr)
    return 1


def forward(role, folder, request):
    """Send the note that REQUEST holds, as ROLE's. Only its `to` and `text` are taken over."""
    try:
        said = read(folder, request)
    except (OSError, ValueError, RecursionError):
        said = None
    os.unlink(request, dir_fd=folder)  # before it is sent: never twice. Gone: the sender took it back
    to, text = (said.get("to"), said.get("text")) if isinstance(said, dict) else (None, None)
    if not (isinstance(to, str) and isinstance(text, str) and "@" in to):
        return {"refused": "that is no note"}
    to, _, host = to.partition("@")
    try:
        return through(host, {"to": to, "role": role, "text": text}, ANSWERED)
    except OSError:
        return {"refused": UNREACHABLE}


def carry():
    """Send the notes left in the roles' boxes, one of each box, and remove what is old there."""
    with os.scandir(bus_dir()) as boxes:
        roles = [box.name for box in boxes]
    for role in roles:
        try:
            folder = notes(bus_dir() / role)
        except OSError:
            continue  # no folder of notes, or not a real one
        try:
            with os.scandir(folder) as entries:
                for entry in entries:
                    try:
                        if time.time() - entry.stat(follow_symlinks=False).st_mtime > STALE:
                            os.unlink(entry.name, dir_fd=folder)
                        elif found := REQUEST.fullmatch(entry.name):
                            write(folder, f"{found[1]}.reply", forward(role, folder, entry.name))
                            break
                    except OSError:
                        pass  # gone meanwhile, or a folder, or one that cannot be written
        finally:
            os.close(folder)


def post():
    while True:
        try:
            carry()
        except Exception as err:  # what is in those folders never ends this thread
            print(time.strftime("%F %T"), "notes:", repr(err)[:300], flush=True)
        time.sleep(1)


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
    threading.Thread(target=post, daemon=True).start()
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
