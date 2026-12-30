# neomoon-approve [<proposal>]: show what the operator of 2.0 wants merged, and merge it when the user says so.
#
# The operator proposes with `neom-land propose`: a file that names a repository and a commit, nothing else is taken
# from it. The commit is read out of the operator's clone, which is not trusted: git runs there in a sandbox without
# network and hands out objects, which are checked and shown from a store of our own. What was shown is what is merged,
# by its commit id. This program comes with the host's configuration (nix/v2-trial.nix), not from a checkout.

import fcntl
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import termios
import unicodedata
from pathlib import Path

HOME = Path.home()
CLAUDE = HOME / "claude"
PROPOSALS = CLAUDE / ".services/mechanic/proposals"
QUEUE = CLAUDE / ".services/neomoon/merge-queue/.lock"
STORES = HOME / ".local/state/neomoon-approve"
REPOS = ("neomoon", "dotfiles")
MAX_PACK = 200 << 20
# what a path means outside the sandboxes, the first that fits
EFFECTS = {
    "neomoon": [
        (r"(run\.nu|lib/|bin/)", "runs on the host as soon as it is merged"),
        (r"(flake\.|nix/|core/|systemd/)", "runs on the host after a switch or a new generation"),
        (r"container/emacs-next/", "runs in the editor after a reload"),
        (r"container/", "runs in the containers, some of it as soon as it is merged"),
    ],
    "dotfiles": [
        (r".*\.kdl$", "niri reads it as soon as it is merged"),
        (r"", "runs on the host, some of it at once, the rest after a switch"),
    ],
}
# no configuration but the repository's own, and of that nothing that runs a program or hides a change
GIT = [os.path.realpath(shutil.which("git") or sys.exit("no git")), "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.pager=cat"]
GIT_ENV = {
    "PATH": os.environ["PATH"],
    "HOME": "/var/empty",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_NO_REPLACE_OBJECTS": "1",
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_COMMITTER_NAME": "neomoon-approve",
    "GIT_COMMITTER_EMAIL": "neomoon-approve@localhost",
}
EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"


class Refused(Exception):
    pass


def call(cmd, data=None, ok=(0,)):
    done = subprocess.run([str(c) for c in cmd], input=data, capture_output=True, env=GIT_ENV)
    if done.returncode not in ok:
        raise Refused(f"git failed: {clean(done.stderr.decode(errors='replace')).strip()[-600:]}")
    return done


def real(path):
    """`path`, unless a link is in it: containers can write in ~/claude."""
    if path.resolve() != path:
        raise Refused(f"{path} is or is under a link")
    return path


def inside(repo, *args, folders=(), write=False, data=None, ok=(0,)):
    """git in REPO, in a sandbox that holds REPO and FOLDERS alone: their configuration may name programs."""
    bind = "--bind" if write else "--ro-bind"
    mounts = [w for folder in (repo, *folders) for w in (bind, real(folder), folder)]
    walls = ["bwrap", "--unshare-all", "--die-with-parent", "--new-session", "--ro-bind", "/nix/store", "/nix/store",
             "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", *mounts, "--"]  # fmt: skip
    return call([*walls, *GIT, "-C", repo, *args], data, ok)


def text(done):
    return done.stdout.decode(errors="backslashreplace").strip()


def clean(shown):
    """Nothing that moves the cursor, colours, hides or reorders text."""
    return "".join(
        c if c in "\n\t" or unicodedata.category(c) not in ("Cc", "Cf", "Co", "Cs", "Zl", "Zp") else f"<U+{ord(c):04X}>"
        for c in shown
    )


class Repo:
    def __init__(self, name):
        self.name = name
        self.checkout = CLAUDE / "_tools" / name
        # neomoon is a worktree of a bare clone, the dotfiles are a clone of their own
        own = self.checkout / ".git"
        self.data = [] if own.is_dir() else [CLAUDE / ".bare" / f"{name}.git"]
        self.clone = CLAUDE / "operator" / f"{name}.git"
        self.store = STORES / f"{name}.git"
        if not self.store.exists():
            STORES.mkdir(parents=True, exist_ok=True, mode=0o700)
            call([*GIT, "init", "-q", "--bare", "--initial-branch=main", self.store])

    def git(self, *args, data=None, ok=(0,)):
        return call([*GIT, f"--attr-source={EMPTY_TREE}", "-C", self.store, *args], data, ok)

    def has(self, commit):
        return self.git("cat-file", "-e", f"{commit}^{{commit}}", ok=(0, 1, 128)).returncode == 0

    def in_checkout(self, *args, **more):
        return inside(self.checkout, *args, folders=self.data, **more)

    def take_main(self):
        """The checkout's main, with its history in our store."""
        main = text(self.in_checkout("rev-parse", "--verify", "refs/heads/main^{commit}"))
        if not self.has(main):
            old = text(self.git("rev-parse", "-q", "--verify", "refs/heads/main", ok=(0, 1)))
            known = old and self.in_checkout("cat-file", "-e", old, ok=(0, 1, 128)).returncode == 0
            pack = self.in_checkout("pack-objects", "-q", "--revs", "--stdout", data=revs(main, old if known else None))
            self.git("index-pack", "--stdin", data=pack.stdout)
        self.git("update-ref", "refs/heads/main", main)
        return main

    def take(self, commit, main):
        """COMMIT out of the operator's clone, whole and on top of MAIN."""
        if inside(self.clone, "cat-file", "-e", main, ok=(0, 1, 128)).returncode != 0:
            raise Refused("main moved on since: the operator has to propose it again")
        pack = inside(self.clone, "pack-objects", "-q", "--revs", "--stdout", data=revs(commit, main)).stdout
        self.git("index-pack", "--stdin", "--strict", f"--max-input-size={MAX_PACK}", data=pack)
        # every object is there, so nothing is missing from what is shown
        self.git("rev-list", "--objects", "--quiet", commit, f"^{main}")
        if self.git("merge-base", "--is-ancestor", main, commit, ok=(0, 1)).returncode != 0:
            raise Refused("main moved on since: the operator has to propose it again")

    def merge(self, commit, main):
        pack = self.git("pack-objects", "-q", "--revs", "--stdout", data=revs(commit, main)).stdout
        QUEUE.parent.mkdir(parents=True, exist_ok=True)
        # whoever lands holds this lock
        with os.fdopen(os.open(QUEUE, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o644), "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if text(self.in_checkout("symbolic-ref", "HEAD", ok=(0, 1, 128))) != "refs/heads/main":
                raise Refused(f"{self.checkout} is not on main")
            if text(self.in_checkout("rev-parse", "HEAD")) != main:
                raise Refused("main moved on while you read: run this again")
            if text(self.in_checkout("status", "--porcelain", "--untracked-files=no")):
                raise Refused(f"{self.checkout} has uncommitted changes")
            self.in_checkout("index-pack", "--stdin", write=True, data=pack)
            self.in_checkout("merge", "-q", "--ff-only", commit, write=True)
            if text(self.in_checkout("rev-parse", "refs/heads/main")) != commit:
                raise Refused(f"main is not at {commit} after the merge: look at {self.checkout}")


def revs(commit, known):
    return (f"{commit}\n" + (f"^{known}\n" if known else "")).encode()


def proposals():
    """[(name, repository, commit)] of the files that say it in the one way they can."""
    found = []
    for path in sorted(PROPOSALS.glob("*.json")):
        try:
            with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as file:
                if not stat.S_ISREG(os.fstat(file.fileno()).st_mode):
                    continue
                said = json.loads(file.read(4096))
            repo, commit = said["repo"], said["commit"]
        except (OSError, ValueError, KeyError, TypeError):
            print(f"left out, not a proposal: {clean(path.name)}", file=sys.stderr)
            continue
        if repo in REPOS and isinstance(commit, str) and re.fullmatch("[0-9a-f]{40}", commit):
            found.append((path.stem, repo, commit))
        else:
            print(f"left out, not a proposal: {clean(path.name)}", file=sys.stderr)
    return found


def summary(repo, commit, main):
    span = f"{main}..{commit}"
    commits = text(repo.git("log", "--reverse", "--format=%h %an: %s", span))
    diff = ("diff", "--no-renames", "--no-ext-diff", "--no-textconv", main, commit)
    paths = [p for p in repo.git(*diff, "--name-only", "-z").stdout.decode(errors="backslashreplace").split("\0") if p]
    effects = {}
    for path in paths:
        what = next((what for start, what in EFFECTS[repo.name] if re.match(start, path)), "runs nowhere by itself")
        effects.setdefault(what, []).append(path)
    lines = [commits, "", text(repo.git(*diff, "--stat=100", "--summary")), ""]
    for what, which in effects.items():
        lines.append(f"{what}: {', '.join(which[:6])}{f' and {len(which) - 6} more' if len(which) > 6 else ''}")
    return clean("\n".join(lines))


def show_diff(repo, commit, main):
    log = ("log", "--reverse", "--format=commit %H%nAuthor: %an%n%n%B", f"{main}..{commit}")
    diff = ("diff", "--no-renames", "--no-ext-diff", "--no-textconv", "--stat=100", "--patch", main, commit)
    shown = clean(text(repo.git(*log)) + "\n\n" + text(repo.git(*diff)) + "\n")
    colours = {"+": "32", "-": "31", "@": "36"}
    lines = [f"\033[{colours[line[0]]}m{line}\033[m" if line[:1] in colours else line for line in shown.split("\n")]
    env = {"PATH": os.environ["PATH"], "TERM": os.environ.get("TERM", "dumb"), "LESSSECURE": "1", "LESSHISTFILE": "-"}
    subprocess.run(["less", "-RFX"], input="\n".join(lines).encode(), env=env)


def ask():
    # what was typed or pasted before the question is no answer to it
    termios.tcflush(sys.stdin, termios.TCIFLUSH)
    try:
        return input("\nd shows the diff, merge merges it, anything else leaves it: ").strip()
    except EOFError:
        return ""


def one(name, repo_name, commit):
    """Show a proposal and do what the user says; whether there was something to ask."""
    repo = Repo(repo_name)
    main = repo.take_main()
    if repo.has(commit) and repo.git("merge-base", "--is-ancestor", commit, main, ok=(0, 1)).returncode == 0:
        return False
    print(f"\n{clean(name)}: {repo_name}, commit {commit}\n")
    repo.take(commit, main)
    print(summary(repo, commit, main))
    while (answer := ask()) == "d":
        show_diff(repo, commit, main)
    if answer == "merge":
        repo.merge(commit, main)
        print(f"merged: {repo_name}'s main is at {commit[:12]}")
    else:
        print("left as it is")
    return True


def main(args):
    if len(args) > 1 or args[:1] in (["-h"], ["--help"]):
        sys.exit("usage: neomoon-approve [<proposal>]")
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        sys.exit("neomoon-approve: only in a terminal")
    asked = failed = False
    for name, repo, commit in proposals():
        if args and name != args[0]:
            continue
        try:
            asked |= one(name, repo, commit)
        except Refused as why:
            asked = failed = True
            print(f"not merged: {why}", file=sys.stderr)
    if not asked:
        print("nothing to approve")
    return 1 if failed else 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        sys.exit("\nstopped")
