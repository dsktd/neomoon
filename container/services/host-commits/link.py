"""host-commits: each of the user's hosts has the others' launcher commits within minutes (docs/host-commits.md).

  link.py loop          serve this host's main to the others, and every 2 minutes fetch theirs into
                        refs/remotes/hosts/<host> and take it in (bin/neom-land take)
  link.py pipe <host>   the transport of that fetch: stdin and stdout are joined to <host>'s git

Both go through the socket of the host's unit neomoon-run, which alone reaches the other hosts and lets
them in. It passes bytes on; git runs only here. A host sees main and no other branch.

The mechanic hears of commits that came in (`join: took in ...`, a routine wake) and of a join that is
its to resolve (`join: conflict ...`), once per commit of the other host. state.json has the last answer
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
MAIN_ONLY = ["-c", "transfer.hideRefs=refs/", "-c", "transfer.hideRefs=!refs/heads/main"]


def ask(**request):
    """A connection to the host's unit that has been sent REQUEST."""
    s = socket.socket(socket.AF_UNIX)
    try:
        s.connect(str(SOCKET))
        s.sendall(json.dumps({"commits": True, **request}).encode() + b"\n")
    except OSError:
        s.close()
        raise
    return s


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


def serve():
    while True:
        try:
            serve_one()
        except (OSError, ValueError):  # no unit, or it was restarted
            time.sleep(15)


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
        subjects = git("log", "--no-merges", "--format=%s", f"{mine}..{theirs}").stdout.splitlines()
        news = [s for s in subjects if not s.startswith("plugin ")]
        tell(f"join: {p.stdout.strip()}: {' | '.join(news)}")
        return {**seen, "mine": rev("main"), "state": "joined"}
    state, _, text = p.stderr.strip().removeprefix("neom-land: ").partition(": ")
    if p.returncode == 1 and (last.get("told"), last.get("state")) != (theirs, state):
        tell(f"join: {state} with {host}: {text}")
        seen["told"] = theirs
    elif last.get("told") == theirs:
        seen["told"] = theirs
    return {**seen, "state": state, "text": text}


def loop():
    threading.Thread(target=serve, daemon=True).start()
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
    if sys.argv[1:] != ["loop"]:
        sys.exit(__doc__)
    loop()
