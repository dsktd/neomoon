# v2-stage.py <clone>: build 2.0 at the main of CLONE and run its tests, and keep what passed for the user's yes
# (docs/operating.md). Run by the unit neomoon-v2-stage (./v2-trial.nix) when it is its turn (neom-turn), with a time limit.
#
# Sandboxes can write CLONE, so git reads it behind walls (./untrusted.py), and the commit is any sandbox's: Nix
# evaluates it where nothing of the user's is mounted, and builds and tests it in its own build sandbox, without which
# nothing is built. Nothing goes into `generations`: the starter runs what is there.
#
# In STAGING, result.json has `tried`, the last commit and what became of it ("building" with no unit running: it was cut
# off), and `staged`, the last one that passed, with its package, which the link in roots/ keeps from the collector.

import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime
from pathlib import Path

# python runs isolated (-I), so it does not look here by itself; last, so that nothing here stands in for its own modules
sys.path.append(str(Path(__file__).resolve().parent))
from untrusted import Refused, Store, clean, inside, text, write  # noqa: E402

STAGING = Path.home() / ".local/state/neomoon-v2/staging"
RESULT = STAGING / "result.json"
ROOTS = STAGING / "roots"
HOME = STAGING / "home"
# what nix needs of the host: the store, the daemon, its settings, and how a host's address is found and trusted
SEEN = ["/nix/store", "/nix/var/nix/daemon-socket", "/etc/static", "/etc/nix/nix.conf", "/etc/ssl/certs", "/etc/passwd",
        "/etc/hosts", "/etc/resolv.conf", "/etc/nsswitch.conf", "/run/systemd/resolve", "/run/nscd",
        STAGING / "neomoon.git"]  # fmt: skip
MAIN = "refs/heads/main"


def nix(*args, **how):
    """nix, which asks the daemon for the builds. A flake may name any file as an input, and nix copies it into the store,
    which all can read, before it refuses: so it sees no file that is not public, and none of ours but its own."""
    seen = [w for path in SEEN for w in ("--ro-bind-try", path, path)]
    seen += [w for path in (HOME, ROOTS) for w in ("--bind", path, path)]
    walls = ["bwrap", "--unshare-all", "--share-net", "--die-with-parent", "--new-session", "--tmpfs", "/tmp",
             *seen, "--proc", "/proc", "--dev", "/dev", "--"]  # fmt: skip
    # the commit's own settings for nix are not taken
    flags = ["--extra-experimental-features", "nix-command flakes", "--option", "accept-flake-config", "false"]
    # another machine's sandbox is not known here
    flags += ["--option", "builders", ""]
    env = {"PATH": os.environ["PATH"], "HOME": str(HOME), "NIX_REMOTE": "daemon"}
    return subprocess.run([*walls, shutil.which("nix"), *flags, *args], env=env, stdin=subprocess.DEVNULL, **how)


def needs_sandbox():
    for name, wanted in (("sandbox", "true"), ("sandbox-fallback", "false")):
        done = nix("config", "show", name, capture_output=True, text=True)
        if done.returncode != 0 or done.stdout.strip() != wanted:
            found = done.stdout.strip() or clean(done.stderr).strip()[-300:]
            raise Refused(f"nothing is built: this host's Nix must have {name} = {wanted}, and it says {found}")


def take(clone):
    """The commit that main of CLONE is at, whole in a repository of ours, whose main it is then."""
    commit = text(inside(clone, "rev-parse", "--verify", f"{MAIN}^{{commit}}"))
    if not re.fullmatch("[0-9a-f]{40}", commit):
        raise Refused("main is at no commit")
    repo = Store(STAGING, "neomoon")
    has = text(repo.git("for-each-ref", "--format=%(objectname)", MAIN))
    if commit != has:
        try:
            repo.take(clone, commit, has, "main went back")
        except Refused:
            if not has:
                raise
            repo.take(clone, commit, None, "")
        repo.git("update-ref", MAIN, commit)
        repo.git("-c", "gc.autoDetach=false", "gc", "--auto", "--quiet")
    return repo.store, commit


def note(said):
    new = RESULT.with_name("result.new")
    write(new, f"{json.dumps(said)}\n".encode(), os.O_TRUNC)
    os.replace(new, RESULT)


def now():
    return datetime.now().astimezone().isoformat(timespec="seconds")


def stage(clone):
    needs_sandbox()
    store, commit = take(clone)
    said = json.loads(RESULT.read_bytes()) if RESULT.exists() else {}

    def tried(result):
        said["tried"] = {"commit": commit, "result": result, "time": now()}
        note(said)
        print(f"{commit}: {result}", flush=True)

    root = ROOTS / commit
    if said.get("staged", {}).get("commit") == commit and root.exists():
        tried("passed")
        return 0
    tried("building")
    flake = f"git+file://{store}?ref=main&rev={commit}"
    tests = f"checks.{os.uname().machine}-linux.neomoon-v2-tests"
    for what, args in (
        # ^out: by itself a package says which of its outputs are linked, and under other names
        ("package", ["--out-link", root, f"{flake}#neomoon-v2^out"]),
        ("tests", ["--no-link", f"{flake}#{tests}"]),
    ):
        if nix("build", *args).returncode != 0:
            root.unlink(missing_ok=True)
            tried(f"{what} failed")
            return 1
    said["staged"] = {"commit": commit, "package": os.readlink(root), "time": now()}
    tried("passed")
    for old in ROOTS.iterdir():
        if old != root:
            old.unlink()
    return 0


def main(args):
    if len(args) != 1:
        sys.exit("usage: v2-stage.py <clone>")
    for folder in (ROOTS, HOME):
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        return stage(Path(args[0]))
    except Refused as why:
        sys.exit(f"v2-stage: {clean(str(why))}")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
