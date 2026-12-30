# python3 -I trial.py [<role>] [start | stop | spec <folder>]: on the host, a role that 2.0 runs and 1.0's screens show, on a
# tab of its own. `start` makes what the role needs, signs it in once and starts it; `serve` keeps it running from then on.
# `stop` ends the session for good, `spec` only makes one for a container (`neomoon start --plain`).
#
# The roles: `trial` when none is named, an ordinary session to talk to, and `mechanic`, the operator. Needs
# programs.neomoon.v2Trial and `session.v2` for the role (docs/operating.md).

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
LAUNCHER = HERE.parents[2]
CLAUDE = Path.home() / "claude"
SERVICES = CLAUDE / ".services"
V2 = Path.home() / ".local/state/neomoon-v2"
STATE = V2 / "state"

TRIAL = """
# The trial role

You are the trial role of Neomoon 2.0: an ordinary session that the user talks to for some days, to find what
2.0 still does wrong before a role that has work moves there. You have no standing work. Do what the user asks,
answer briefly, and say it plainly when a tool, a file or a command is missing or behaves oddly here.

You run in a sandbox on the host, without the containers of 1.0 and their tools. Neomoon's code is in
~/claude/_tools/neomoon, read-only. You can write in ~/claude/trial.

Your session ends when it was idle for ten minutes, and the next message starts a new one that remembers
nothing: before you end a turn keep what matters in ~/claude/trial/notes.md, and read that file first.
"""

OPERATOR = """
# Where you run

Neomoon 2.0 runs you, in a sandbox on the host. No permission is asked and no command is refused: what is not in the
sandbox is what you may not touch. You can write in ~/claude in: operator (your clones and workspaces), context, design,
.build, and of .services in bus, locks, host/requests and, in mechanic, notes.md, requests, repairs.jsonl and the folders but
hello, stream, logs and handbacks: what else you make goes into one of those or into operator. You can read _tools/neomoon and _tools/dotfiles with their
git data, and .services/update, neomoon, manager, usage-db, identities and host/results. The user's words on the bus are
read-only. Nothing else of ~/claude is here: a folder that is missing is missing here, not on the host. So the gauge
here looks only at the manager's heartbeat, the daily gauge's last run, the load, build output and secrets in git; the daily
gauge, in your old container, looks at everything and sends you what it finds.

The checkouts in _tools are what the host, the editor and the other machines run, so nothing of yours goes there before
the user approved it: no commit, no landing, no lease. You work in clones of your own. Make one once, `git clone --bare
~/claude/.bare/neomoon.git ~/claude/operator/neomoon.git` (dotfiles: from ~/claude/_tools/dotfiles), take in what is new with
`git -C ~/claude/operator/neomoon.git fetch origin main:main`, and give each item a worktree of it,
~/claude/operator/<item>/neomoon. `neom-land propose <worktree>` rebases it on main, runs the gate and names its commit; then
tell the user what it does and that `neomoon-approve` on the host shows and merges it. Once it is in main, close its tracker entry.
A proposal that main has moved past cannot be merged: run `neom-land propose stale` at each start; it is silent when none is.

You start in /home/role: name files by their full path. The programs of _tools/neomoon/bin are on PATH. Never run
`claude-disk-hygiene clean` or `takeover handback` from here: your old container does the daily clean, the daily gauge and,
15 minutes after the manager is back, the handback.

There is no way from here to GitHub, to the desktop (`notify-send`) or to the host's own commands: ask the user or the
manager (`neom-msg send`). Of the editor you have two things, done for you by your old container: `python3
/opt/neomoon/mechanic/editor reload` loads what is in main into DEV, so only what the user approved, and the same with `errors`
prints its error list.
Where your guide speaks of an allowlist, of prompts or of your container, this section holds instead.
"""


def run(*args, **env):
    done = subprocess.run([str(a) for a in args], env=os.environ | env)
    if done.returncode != 0:
        sys.exit(f"{Path(str(args[0])).name} failed")


def newest():
    """The program of the newest generation."""
    all_ = [p for p in (V2 / "generations").glob("*") if re.fullmatch("[0-9]+", p.name)]
    if not all_:
        sys.exit("no generation yet: run neomoon-v2-add")
    return max(all_, key=lambda p: int(p.name)) / "bin/neomoon"


def trial(base):
    work = CLAUDE / "trial"
    work.mkdir(parents=True, exist_ok=True)
    real(work)
    (base / "guide.md").write_text(TRIAL.lstrip())
    inside = "/home/role/claude"
    return {
        "model": "sonnet",
        "ro": [f"{CLAUDE}/_tools/neomoon:{inside}/_tools/neomoon"],
        "rw": [f"{work}:{inside}/trial"],
    }


def below(top, path):
    """What keeps `path`, under the writable `top`, in its place: each folder between them as a mount of its own.
    A mount point cannot be renamed from inside, so nothing else can be put where the host looks for `path`."""
    return [str(p) for p in path.parents if top in p.parents]


def real(path):
    """`path`, unless a link is in it: the containers can write in ~/claude, and a link would show the role any folder."""
    if path.resolve() != path:
        sys.exit(f"{path} is or is under a link to {path.resolve()}")
    return path


def clone_of(checkout):
    """Where a permanent checkout keeps its git data: in itself, or in the bare clone it is a worktree of."""
    git = real(checkout / ".git")
    if git.is_dir():
        return git
    gitdir = git.read_text().removeprefix("gitdir:").strip()
    clone = (checkout / gitdir).resolve().parents[1]
    if clone.parent != CLAUDE / ".bare":
        sys.exit(f"{checkout} belongs to {clone}, which is not in .bare")
    return clone


def remember(home):
    """The memory of the operator's old container, copied into a home that no session has used yet: later a link in it
    could lead the copy elsewhere. claude names a project's folder after its git data, or its folder where it has none."""
    clone = clone_of(CLAUDE / "_tools/neomoon")
    projects = Path.home() / ".local/share/claude/mechanic/claude/projects"
    # an older name of the project may be a link to its folder, but only to one beside it
    old = (projects / re.sub("[^A-Za-z0-9]", "-", str(clone)) / "memory").resolve()
    if old.is_dir() and not os.path.lexists(home / ".claude"):
        if real(projects) not in old.parents:
            sys.exit(f"the operator's memory is at {old}, outside {projects}")
        # a link in it stays a link, or it would show the role any file
        shutil.copytree(old, home / ".claude/projects/-home-role/memory", symlinks=True)


def mechanic(base):
    """The folders are the user's choice of 2026-12-30, the checkouts read-only: what is in them runs on the host, in the
    editor and on the other hosts, so it changes only by what the user approved. Each has its path of the host."""
    tools = CLAUDE / "_tools"
    own = SERVICES / "mechanic"
    bus = SERVICES / "bus"
    requests = SERVICES / "host/requests"
    work = CLAUDE / "operator"
    checkouts = [tools / "neomoon", tools / "dotfiles"]
    rw = [work, *(CLAUDE / name for name in ("context", "design", ".build")), SERVICES / "locks", requests]
    # the old container and the host write by name in the folder itself and in these, and a link there would lead them on
    kept = ("hello", "stream", "logs", "handbacks")
    rw += [p for p in sorted(own.iterdir()) if p.is_dir() and not p.is_symlink() and p.name not in kept]
    files = [own / name for name in ("notes.md", "requests", "repairs.jsonl")]
    fixed = []
    # a folder among the requests to the host is for what only the user may ask
    theirs = [(requests, folder) for folder in requests.iterdir() if folder.is_dir()]
    if not theirs:
        sys.exit(f"no folder in {requests}: the launcher makes it, so start the containers first")
    fixed += theirs
    # the bus: a message goes into a box that is there; the user's words are read-only, also in the box of a role that
    # has none yet, and no box can be made for a later one
    for box in sorted(bus.iterdir()):
        if (box / "inbox.jsonl").is_file():
            rw.append(box)
            if box.name != "user":
                for name in ("user", "user-state"):
                    (box / name).mkdir(exist_ok=True)
                    fixed.append((box, box / name))
    ro = [own, bus, *checkouts, *map(clone_of, checkouts)]
    ro += [SERVICES / name for name in ("update", "neomoon", "manager", "usage-db", "identities", "host/results")]
    for folder in [work, *rw, *ro, own / "stream"]:
        folder.mkdir(parents=True, exist_ok=True)
    for file in files:
        real(file).touch()
    rw += files
    for path in [*rw, *ro, *(path for _, path in fixed)]:
        real(path)

    # what may hold a key is covered
    (base / "empty").mkdir(exist_ok=True)
    (base / "nothing").touch()
    hidden = [f for f in [SERVICES / "usage-db/env", *own.glob("*-token")] if f.exists()]
    masks = [f"{base}/nothing:{f}" for f in hidden]
    # its pipe takes the user's words, and a read-only mount does not keep a pipe from being written to
    masks.append(f"{base}/empty:{SERVICES}/manager/stream")
    # an executable `run` in a folder of .services is started in the manager's container
    locks = SERVICES / "locks"
    real(locks / "run").touch()
    masks.append(f"{base}/nothing:{locks}/run")
    config = CLAUDE / ".build/wow-addons/config"
    if config.is_dir():
        rw += below(CLAUDE / ".build", config)
        masks.append(f"{base}/empty:{config}")

    # the texts are copies: a prompt in a folder the role can write is refused
    voice = SERVICES / "identities/mechanic.md"
    guide = LAUNCHER / "container/mechanic"
    texts = [
        voice if voice.exists() else guide / "identity.md",
        guide / "CLAUDE.md",
        LAUNCHER / "container/playbook.md",
    ]
    (base / "guide.md").write_text("\n\n".join([real(t).read_text() for t in texts] + [OPERATOR]))
    (base / "settings.json").write_text('{"effortLevel": "low"}\n')
    # the plugin without the servers that read the bus, as 2.0 does that, and without the editor's
    plugin = base / "plugin"
    shutil.rmtree(plugin, ignore_errors=True)
    shutil.copytree(LAUNCHER / "container/channels/neomoon", plugin, symlinks=True)
    servers = json.loads((plugin / ".mcp.json").read_text())["mcpServers"]
    (plugin / ".mcp.json").write_text(json.dumps({"mcpServers": {"git": servers["git"]}}))

    home = base / "home/claude"
    if not home.is_symlink():
        home.symlink_to(CLAUDE)
    remember(base / "home")
    for top, path in fixed:
        rw += below(top, path)
    names = SERVICES / "identities/roles.json"
    called = json.loads(real(names).read_text()) if names.exists() else {}
    env = {"CLAUDE_ROLE": "mechanic", "NEOMOON_ROLE": "mechanic"}
    env["MECHANIC_CHECKS"] = "heartbeat runs load builddirs secrets"  # the gauge's others read what is not in here
    for who in ("AUTHOR", "COMMITTER"):
        env[f"GIT_{who}_NAME"] = called.get("mechanic", {}).get("name") or "mechanic"
        env[f"GIT_{who}_EMAIL"] = "mechanic@claude-mechanic.invalid"
    return {
        "model": "opus",
        "ro": [str(p) for p in ro]
        + [str(path) for _, path in fixed]
        + masks
        + [f"{LAUNCHER}/container:/opt/neomoon", f"{plugin}:/opt/plugin", f"{base}/settings.json:/opt/settings.json"],
        "rw": list(dict.fromkeys(str(p) for p in rw)),
        "limits": {"memory": "16G", "tasks": 4096, "cpus": f"0-{max(1, os.cpu_count() // 2) - 1}"},
        "env": env,
        "path": ["/opt/neomoon/shims", "/opt/neomoon/cmd", str(tools / "neomoon/bin")],
        "settings": "/opt/settings.json",
        "plugins": ["/opt/plugin"],
    }


ROLES = {"trial": trial, "mechanic": mechanic}
# what the operator's tools need beside the test role's
RUNTIME = os.environ.get("NEOMOON_RUNTIME_STORE") or f"path:{LAUNCHER}#runtime"
PACKAGES = {"mechanic": f"{RUNTIME} nixpkgs#gawk nixpkgs#util-linux nixpkgs#diffutils nixpkgs#procps nixpkgs#which"}


def spec(role, base, mode):
    """The test role's spec, with what makes it this role on 1.0's screens."""
    run("sh", HERE / "test-role.sh", base, mode, PACKAGES=PACKAGES.get(role, ""))
    for folder in (SERVICES / role / "stream", SERVICES / "bus" / role):
        folder.mkdir(parents=True, exist_ok=True)
    words = V2 / "words" / role
    for folder in ("user/host", "user/neomoon-desktop", "user-state"):
        (words / folder).mkdir(parents=True, exist_ok=True)
    file = base / "role.json"
    made = json.loads(file.read_text())
    more = ROLES[role](base)
    for key in ("ro", "rw"):
        made[key] += more.pop(key)
    made["env"] |= more.pop("env", {})
    # scripts begin with the one, and the editor's check works in the other
    made["links"] |= {"/usr/bin/env": str(Path(made["tools"]["cat"]).with_name("env")), "/var/tmp": "/tmp"}
    made["env"]["PATH"] = ":".join([*more.pop("path", []), made["env"]["PATH"]])
    made |= more
    made |= {
        "role": role,
        "rest": True,
        "prompt": [str(base / "guide.md")],
        "bus": {
            "words": str(words),
            "inbox": str(SERVICES / "bus" / role / "inbox.jsonl"),
            "stream": str(SERVICES / role / "stream"),
            "heartbeat": str(SERVICES / role / "heartbeat"),
        },
    }
    file.write_text(json.dumps(made, indent=2) + "\n")
    print(f"spec: {file}")
    return file


def follow(role):
    """The screens' socket; it starts with the container that runs the services."""
    script = SERVICES / f"{role}-follow" / "run"
    script.parent.mkdir(exist_ok=True)
    script.write_text(
        f"#!/bin/sh\n# {role}-follow: shows the screens the session that 2.0 runs\nexec neomoond session follow {role}\n"
    )
    script.chmod(0o755)


def main(*args):
    role, *args = args if args and args[0] in ROLES else ("trial", *args)
    verb = args[0] if args else "start"
    if verb not in ("start", "stop", "spec") or len(args) != (2 if verb == "spec" else min(1, len(args))):
        sys.exit(f"trial.py [{' | '.join(ROLES)}] [start | stop | spec <folder>]")
    if verb == "spec":
        spec(role, Path(args[1]).absolute(), "plain")
    elif verb == "stop":
        run(newest(), "stop", STATE, role)
    else:
        neomoon = newest()
        file = spec(role, V2 / role, "unit")
        follow(role)
        if not (file.parent / "home/.claude/.credentials.json").exists():
            print(f"the role {role} is not signed in yet")
            run(neomoon, "login", STATE, file)
        run(neomoon, "start", STATE, role, file)


if __name__ == "__main__":
    main(*sys.argv[1:])
