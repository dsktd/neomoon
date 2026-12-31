# What neomoon-guard reads with: git objects out of a clone that a sandbox can write, checked in a store
# of our own, shown on a terminal, and a question there; and how it writes a file. Installed beside the program
# that uses it.

import os
import re
import shutil
import stat
import subprocess
import sys
import termios
import unicodedata

MAX_PACK = 200 << 20
# no configuration but the repository's own, and of that nothing that runs a program or hides a change
GIT = [
    os.path.realpath(shutil.which("git") or sys.exit("no git")),
    "-c",
    "core.hooksPath=/dev/null",
    "-c",
    "core.fsmonitor=false",
    "-c",
    "core.pager=cat",
]
GIT_ENV = {
    "PATH": os.environ["PATH"],
    "HOME": "/var/empty",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_NO_REPLACE_OBJECTS": "1",
    "GIT_TERMINAL_PROMPT": "0",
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


def label(name):
    """The name of a file, clean and in one line: it may hold a line end, and so what looks like words of ours."""
    return clean(name).replace("\n", "<U+000A>")


def read(path, most):
    """The first MOST bytes of a file; a link is an OSError, a pipe or a device is None."""
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as file:
        if not stat.S_ISREG(os.fstat(file.fileno()).st_mode):
            return None
        return file.read(most)


def write(path, line, how):
    """LINE into the file at PATH, ours alone, HOW is os.O_APPEND or os.O_TRUNC; anything but a file is an OSError."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    real(path.parent)
    flags = os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK | how
    with os.fdopen(os.open(path, flags, 0o600), "wb") as file:
        file.write(line)


def revs(commit, known):
    return (f"{commit}\n" + (f"^{known}\n" if known else "")).encode()


class Store:
    """A repository of ours in FOLDER, for the objects of the repository NAME."""

    def __init__(self, folder, name):
        self.name = name
        self.store = folder / f"{name}.git"
        if not self.store.exists():
            folder.mkdir(parents=True, exist_ok=True, mode=0o700)
            call([*GIT, "init", "-q", "--bare", "--initial-branch=main", self.store])

    def git(self, *args, data=None, ok=(0,)):
        return call([*GIT, f"--attr-source={EMPTY_TREE}", "-C", self.store, *args], data, ok)

    def has(self, commit):
        return self.git("cat-file", "-e", f"{commit}^{{commit}}", ok=(0, 1, 128)).returncode == 0

    def take(self, clone, commit, base, behind):
        """COMMIT out of CLONE, whole; on top of BASE, when there is one, which is here already, else refused for BEHIND."""
        if base and inside(clone, "cat-file", "-e", base, ok=(0, 1, 128)).returncode != 0:
            raise Refused(behind)
        pack = inside(clone, "pack-objects", "-q", "--revs", "--stdout", data=revs(commit, base)).stdout
        self.git("index-pack", "--stdin", "--strict", f"--max-input-size={MAX_PACK}", data=pack)
        # git takes a tag for the commit it names, and would send the tag's own words too
        if text(self.git("cat-file", "-t", commit)) != "commit":
            raise Refused("not a commit")
        # every object is there, so nothing is missing from what is shown
        self.git("rev-list", "--objects", "--quiet", commit, *([f"^{base}"] if base else []))
        if base and self.git("merge-base", "--is-ancestor", base, commit, ok=(0, 1)).returncode != 0:
            raise Refused(behind)


def summary(repo, commit, base, effects):
    """The commits from BASE to COMMIT, their files, and of EFFECTS [(path pattern, what it means)] the first that fits each."""
    span = f"{base}..{commit}"
    commits = text(repo.git("log", "--reverse", "--format=%h %an: %s", span))
    diff = ("diff", "--no-renames", "--no-ext-diff", "--no-textconv", base, commit)
    paths = [p for p in repo.git(*diff, "--name-only", "-z").stdout.decode(errors="backslashreplace").split("\0") if p]
    found = {}
    for path in paths:
        what = next((what for start, what in effects if re.match(start, path)), "runs nowhere by itself")
        found.setdefault(what, []).append(label(path))
    lines = [commits, "", text(repo.git(*diff, "--stat=100", "--summary")), ""]
    for what, which in found.items():
        lines.append(f"{what}: {', '.join(which[:6])}{f' and {len(which) - 6} more' if len(which) > 6 else ''}")
    return clean("\n".join(lines))


def page(patch):
    """PATCH in less, cleaned and coloured."""
    colours = {"+": "32", "-": "31", "@": "36"}
    lines = [
        f"\033[{colours[line[0]]}m{line}\033[m" if line[:1] in colours else line for line in clean(patch).split("\n")
    ]
    env = {"PATH": os.environ["PATH"], "TERM": os.environ.get("TERM", "dumb"), "LESSSECURE": "1", "LESSHISTFILE": "-"}
    subprocess.run(["less", "-RFX"], input="\n".join(lines).encode(), env=env)


def ask(question):
    # what was typed or pasted before the question is no answer to it
    termios.tcflush(sys.stdin, termios.TCIFLUSH)
    try:
        return input(question).strip()
    except EOFError:
        return ""
