# neomoon-guard <targets> [<request>]: show what a sandbox wants to leave it, ask, and after a yes do it. 2.0's Guard
# knows one kind of request, a push.
#
# A request is a file that a sandbox writes: {"kind": "push", "repo": ..., "commit": ..., "to": ...}. `to` is a name in
# <targets>, a JSON file of the host: {"<name>": {"repo": ..., "url": ..., "branch": ..., "has": <the commit it is at>,
# "token": <a file with nothing but the token>}}. So no request can say where something goes, and what is shown is all
# that the target gets. The commit is read by ./untrusted.py. An answer counts only in the terminal this runs in.
#
# A push moves a branch that is there forward from `has` to the commit that was shown, never with force. Only the
# credential helper reads the token, only when git asks for one, and that is after the yes.
#
# What became of a request is a line in AUDIT, and alone in RESULTS under the request's file name: "refused", "left",
# "pushing" just before a push, then "pushed" or "failed". No container has that folder, and what cannot be recorded is
# not pushed. A "pushing" with nothing after it was stopped: only the target knows whether it came through.
# Not installed anywhere yet.

import json
import os
import re
import shlex
import stat
import sys
from datetime import datetime
from pathlib import Path

# python runs isolated (-I), so it does not look here by itself; last, so that nothing here stands in for its own modules
sys.path.append(str(Path(__file__).resolve().parent))
from untrusted import Refused, Store, ask, clean, label, page, read, real, summary, text, write  # noqa: E402

HOME = Path.home()
CLAUDE = HOME / "claude"
REQUESTS = CLAUDE / ".services/guard/requests"
STORES = HOME / ".local/state/neomoon-guard"
AUDIT = STORES / "audit.jsonl"
RESULTS = STORES / "results"
MAX_BODY = 4096
COMMIT = "[0-9a-f]{40}"
EFFECTS = [
    (r"\.github/workflows/", "runs at GitHub as soon as it is pushed"),
    (r"", "reaches whoever takes this branch"),
]
# to no other server than the one that the list names
REMOTE = [
    "-c",
    "protocol.allow=never",
    "-c",
    "protocol.https.allow=always",
    "-c",
    "protocol.file.allow=always",
    "-c",
    "http.followRedirects=false",
]


def targets(path):
    """The host's list, which nothing in a sandbox may have written."""
    path = Path(path).resolve()
    if path.is_relative_to(CLAUDE.resolve()):
        sys.exit(f"neomoon-guard: {path} is where containers can write")
    try:
        found = json.loads(path.read_bytes())
        for target in found.values():
            if set(target) != {"repo", "url", "branch", "has", "token"} or not re.fullmatch(COMMIT, target["has"]):
                raise ValueError("a target has repo, url, branch, token and has, a whole commit id")
            if not re.fullmatch(r"[A-Za-z0-9_-]+", target["repo"]):
                raise ValueError("a repo is a plain name")
            # a url is in arguments and on the screen: with a user in it, it may hold a token
            if not re.fullmatch(r"(https|file)://[^@\s]+", target["url"]):
                raise ValueError("a url is https:// or file://, with no user in it")
            if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_./-]*", target["branch"]):
                raise ValueError("a branch is a plain name")
            token = Path(target["token"]).resolve(strict=True)
            mode = token.stat().st_mode
            if not stat.S_ISREG(mode) or mode & 0o077 or token.is_relative_to(CLAUDE.resolve()):
                raise ValueError("a token is a file that only its owner can read, and no container")
            target["token"] = str(token)
    except (OSError, ValueError, TypeError, AttributeError) as why:
        sys.exit(f"neomoon-guard: {path} is no list of targets: {why}")
    return found


def request(path, known):
    """(commit, name of the target) of the request at PATH, which says it in the one way it can."""
    try:
        body = read(path, MAX_BODY + 1)
    except OSError as why:
        raise Refused(f"cannot be read: {why.strerror}") from None
    if body is None:
        raise Refused("not a regular file")
    if len(body) > MAX_BODY:
        raise Refused(f"longer than {MAX_BODY} bytes")
    try:
        said = json.loads(body)
    except (ValueError, RecursionError):
        raise Refused("not JSON") from None
    if not isinstance(said, dict) or set(said) != {"kind", "repo", "commit", "to"}:
        raise Refused("a request has kind, repo, commit and to, and nothing else")
    if not all(isinstance(value, str) for value in said.values()):
        raise Refused("a request holds only text")
    if said["kind"] != "push":
        raise Refused(f"no such kind: {said['kind']}")
    if not re.fullmatch(COMMIT, said["commit"]):
        raise Refused("commit is not a whole commit id")
    if said["to"] not in known:
        raise Refused(f"no such target: {said['to']}")
    if said["repo"] != known[said["to"]]["repo"]:
        raise Refused(f"{said['to']} does not take {said['repo']}")
    return said["commit"], said["to"]


def take(target, commit):
    """The repository with COMMIT and what the target has, both whole."""
    repo, clone, has = Store(STORES, target["repo"]), CLAUDE / "operator" / f"{target['repo']}.git", target["has"]
    # a ref of ours names what was found whole
    kept = f"refs/kept/{has}"
    if repo.git("show-ref", "--verify", "--quiet", kept, ok=(0, 1)).returncode != 0:
        repo.take(clone, has, None, "")
        repo.git("update-ref", kept, has)
    repo.take(clone, commit, has, "it is not on top of what the target has")
    return repo


def passing(repo, commit, has):
    """What the commits hold and the end result does not: a push sends that too."""
    names = ("--no-renames", "--no-ext-diff", "--no-textconv", "--name-only", "-z")
    every = repo.git("log", "--diff-merges=first-parent", "--format=", *names, f"{has}..{commit}")
    last = repo.git("diff", *names, has, commit)
    split = [set(done.stdout.decode(errors="backslashreplace").split("\0")) for done in (every, last)]
    return sorted(split[0] - split[1])


def show_commits(repo, commit, has):
    """Each commit with its own patch: all that a push sends."""
    form = "--format=commit %H%nAuthor: %an <%ae>%nCommitter: %cn <%ce>%n%n%B"
    how = (
        "--reverse",
        "--diff-merges=first-parent",
        "--no-renames",
        "--no-ext-diff",
        "--no-textconv",
        "--stat=100",
        "--patch",
    )
    page(text(repo.git("log", *how, form, f"{has}..{commit}")) + "\n")


def helper(token):
    """A credential helper for git, a line of shell, that reads the file TOKEN and hands it over through a pipe."""
    say = "printf 'username=x-access-token\\npassword=%s\\n' \"$token\""
    return f'!f() {{ test "$1" = get || return 0; read -r token < {shlex.quote(token)}; {say}; }}; f'


def record(name, said):
    """Write down what became of the request NAME; without that nothing goes on."""
    line = json.dumps({"time": datetime.now().astimezone().isoformat(timespec="seconds"), "request": name, **said})
    try:
        write(AUDIT, f"{line}\n".encode(), os.O_APPEND)
        write(RESULTS / name, f"{line}\n".encode(), os.O_TRUNC)
    except (OSError, Refused) as why:
        sys.exit(f"neomoon-guard: {clean(name)} cannot be recorded: {clean(str(why))}")


def push(repo, target, commit, starts):
    """Move the target's branch from what it has to COMMIT, which take() found to be on top of that. STARTS is called
    just before."""
    git = (*REMOTE, "-c", f"credential.helper={helper(target['token'])}")
    ref = f"refs/heads/{target['branch']}"
    lines = text(repo.git(*git, "ls-remote", target["url"], ref)).splitlines()
    # git takes the name for a pattern, which fits the end of others too
    now = next((sha for sha, name in (line.split("\t") for line in lines) if name == ref), None)
    if now is None:
        raise Refused(f"the target has no branch {target['branch']}, and none is made")
    if now != target["has"]:
        raise Refused(f"the target moved, its {target['branch']} is at {now}")
    starts()
    repo.git(*git, "push", "--porcelain", target["url"], f"{commit}:{ref}")


def one(path, known, said):
    """Show a request, ask, and do it after a yes. SAID gets what is to be recorded of it."""
    commit, to = request(path, known)
    target = known[to]
    has = target["has"]
    said |= {"commit": commit, "to": to, "url": target["url"], "branch": target["branch"], "over": has}
    if commit == has:
        raise Refused(f"{to} is at that commit already")
    repo = take(target, commit)
    print(
        clean(
            f"push {target['repo']} to {to}: {target['url']}, branch {target['branch']}\ncommit {commit}\n  over {has}\n"
        )
    )
    print(summary(repo, commit, has, EFFECTS))
    if gone := passing(repo, commit, has):
        print(f"in the commits, but not in the end result: {', '.join(map(label, gone))}")
    while (answer := ask("\nd shows each commit, push says yes, anything else leaves it: ")) == "d":
        show_commits(repo, commit, has)
    if answer != "push":
        said["outcome"] = "left"
        print("left as it is")
        return

    def starts():
        said["outcome"] = "pushing"
        record(path.name, said)

    push(repo, target, commit, starts)
    said["outcome"] = "pushed"
    print(clean(f"pushed {commit} to {to}"))


def main(args):
    if len(args) not in (1, 2) or args[0].startswith("-"):
        sys.exit("usage: neomoon-guard <targets> [<request>]")
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        sys.exit("neomoon-guard: only in a terminal")
    known = targets(args[0])
    try:
        found = [p for p in sorted(real(REQUESTS).glob("*.json")) if len(args) == 1 or p.stem == args[1]]
    except Refused as why:
        sys.exit(f"neomoon-guard: {why}")
    failed = False
    for path in found:
        print(f"\n{label(path.stem)}")
        said = {}
        try:
            one(path, known, said)
        except Refused as why:
            failed = True
            said |= {"outcome": "failed" if "outcome" in said else "refused", "why": str(why)}
            print(f"{said['outcome']}: {clean(str(why))}", file=sys.stderr)
        record(path.name, said)
    if not found:
        print("nothing asked for")
    return 1 if failed else 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        sys.exit("\nstopped")
