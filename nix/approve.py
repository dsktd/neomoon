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
import sys
from pathlib import Path

# python runs isolated (-I), so it does not look here by itself; last, so that nothing here stands in for its own modules
sys.path.append(str(Path(__file__).resolve().parent))
from untrusted import GIT_ENV, Refused, Store, ask, clean, inside, page, read, revs, summary, text  # noqa: E402

GIT_ENV.update(GIT_COMMITTER_NAME="neomoon-approve", GIT_COMMITTER_EMAIL="neomoon-approve@localhost")
HOME = Path.home()
CLAUDE = HOME / "claude"
PROPOSALS = CLAUDE / ".services/mechanic/proposals"
QUEUE = CLAUDE / ".services/neomoon/merge-queue/.lock"
STORES = HOME / ".local/state/neomoon-approve"
REPOS = ("neomoon", "dotfiles")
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


class Repo(Store):
    def __init__(self, name):
        super().__init__(STORES, name)
        self.checkout = CLAUDE / "_tools" / name
        # neomoon is a worktree of a bare clone, the dotfiles are a clone of their own
        own = self.checkout / ".git"
        self.data = [] if own.is_dir() else [CLAUDE / ".bare" / f"{name}.git"]
        self.clone = CLAUDE / "operator" / f"{name}.git"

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


def proposals():
    """[(name, repository, commit)] of the files that say it in the one way they can."""
    found = []
    for path in sorted(PROPOSALS.glob("*.json")):
        try:
            body = read(path, 4096)
            if body is None:
                continue
            said = json.loads(body)
            repo, commit = said["repo"], said["commit"]
        except (OSError, ValueError, KeyError, TypeError):
            print(f"left out, not a proposal: {clean(path.name)}", file=sys.stderr)
            continue
        if repo in REPOS and isinstance(commit, str) and re.fullmatch("[0-9a-f]{40}", commit):
            found.append((path.stem, repo, commit))
        else:
            print(f"left out, not a proposal: {clean(path.name)}", file=sys.stderr)
    return found


def show_diff(repo, commit, main):
    log = ("log", "--reverse", "--format=commit %H%nAuthor: %an%n%n%B", f"{main}..{commit}")
    diff = ("diff", "--no-renames", "--no-ext-diff", "--no-textconv", "--stat=100", "--patch", main, commit)
    page(text(repo.git(*log)) + "\n\n" + text(repo.git(*diff)) + "\n")


def one(name, repo_name, commit):
    """Show a proposal and do what the user says; whether there was something to ask."""
    repo = Repo(repo_name)
    main = repo.take_main()
    if repo.has(commit) and repo.git("merge-base", "--is-ancestor", commit, main, ok=(0, 1)).returncode == 0:
        return False
    print(f"\n{clean(name)}: {repo_name}, commit {commit}\n")
    repo.take(repo.clone, commit, main, "main moved on since: the operator has to propose it again")
    print(summary(repo, commit, main, EFFECTS[repo_name]))
    while (answer := ask("\nd shows the diff, merge merges it, anything else leaves it: ")) == "d":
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
