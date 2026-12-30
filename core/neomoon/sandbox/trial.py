# python3 -I trial.py [<role>] [login | start | stop | spec <folder>]: on the host, a role that 2.0 runs and 1.0's screens show, on a
# tab of its own. `start` makes what the role needs, signs it in once and starts it; `serve` keeps it running from then on.
# `start` restarts one that runs, and only once the newest generation accepts its new spec. `login` only signs it in, `stop` ends the session for good, `spec` only makes one for a container (`neomoon start --plain`).
#
# The roles: `trial` when none is named, an ordinary session to talk to, `mechanic`, the operator, and `manager`, the
# assistant. Needs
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
OURS = [CLAUDE / "_tools/neomoon", CLAUDE / "_tools/dotfiles"]
CONTAINERS = Path.home() / ".local/share/claude"  # what the containers of 1.0 keep, the manager's in the folder itself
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
        "prompt": [f"{base}/guide.md"],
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


def remember(home, state, project):
    """The memory of the role's old container, whose claude had its files in `state`, copied into a home that no session has
    used yet: later a link in it could lead the copy elsewhere. claude names a project's folder after its git data, or its
    folder where it has none."""
    projects = state / "claude/projects"
    # an older name of the project may be a link to its folder, but only to one beside it
    old = (projects / re.sub("[^A-Za-z0-9]", "-", str(project)) / "memory").resolve()
    if old.is_dir() and not os.path.lexists(home / ".claude"):
        if real(projects) not in old.parents:
            sys.exit(f"the role's memory is at {old}, outside {projects}")
        # a link in it stays a link, or it would show the role any file
        shutil.copytree(old, home / ".claude/projects/-home-role/memory", symlinks=True)


def declared(role):
    """The folders this host gives the role beside its own, (`rw`, `ro`): `session.folders` of its file in the host's config,
    which no sandbox and no container can write. None is made: one that is missing is a wrong path."""
    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    file = config / "neomoon/roles" / f"{role}.json"
    folders = json.loads(file.read_text()).get("session", {}).get("folders", []) if file.exists() else []
    found = {"rw": [], "ro": []}
    for folder in folders:
        path = Path(folder["path"]).expanduser()
        if not path.is_absolute() or not path.is_dir():
            sys.exit(f"{file}: no folder {path}")
        found[folder.get("mode", "ro")].append(real(path))
    return found["rw"], found["ro"]


def settings(base, effort):
    """The settings of a role with work, as a mount: what it needs of 1.0's managed-settings.json. A hook is one command
    line, never `args`: claude would start that outside the cage. Its `env` has the limits of a conversation."""
    managed = json.loads(real(LAUNCHER / "managed-settings.json").read_text())
    guard = {"type": "command", "command": "python3 -I /opt/neomoon/poll-guard"}
    made = {"effortLevel": effort, "env": managed["env"], "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [guard]}]}}
    (base / "settings.json").write_text(json.dumps(made, indent=2) + "\n")
    return f"{base}/settings.json:/opt/settings.json"


def moved(role, base, *, rw, ro, fixed, masks, texts, env, memory):
    """What the roles that had a container of 1.0 have in common, around the folders each may write (`rw`) and read (`ro`).
    `fixed` are read-only folders with the writable one they lie in, `masks` further read-only mounts, `texts` the prompt
    between its voice and the playbook. Each path is the host's."""
    bus = SERVICES / "bus"
    more_rw, more_ro = declared(role)
    rw, ro, fixed, masks = [*rw, *more_rw], [bus, *ro, *more_ro], [*fixed], [*masks]
    # the bus: a message goes into a box that is there; the user's words are read-only, also in the box of a role that
    # has none yet, and no box can be made for a later one
    for box in sorted(bus.iterdir()):
        if (box / "inbox.jsonl").is_file():
            rw.append(box)
            if box.name != "user":
                for name in ("user", "user-state"):
                    (box / name).mkdir(exist_ok=True)
                    fixed.append((box, box / name))
    for folder in [*rw, *ro, *(path for _, path in fixed)]:
        folder.mkdir(parents=True, exist_ok=True)
    for path in [*rw, *ro, *(path for _, path in fixed)]:
        real(path)

    # what may hold a key is covered
    (base / "empty").mkdir(exist_ok=True)
    (base / "nothing").touch()
    if (SERVICES / "usage-db/env").exists():
        masks.append(f"{base}/nothing:{SERVICES}/usage-db/env")
    # an executable `run` in a folder of .services is started in the manager's container
    for folder in [path for path in rw if path.parent == SERVICES]:
        real(folder / "run").touch()
        masks.append(f"{base}/nothing:{folder}/run")
    config = CLAUDE / ".build/wow-addons/config"
    if config.is_dir():
        rw += below(CLAUDE / ".build", config)
        masks.append(f"{base}/empty:{config}")

    # the plugin without the servers that read the bus, as 2.0 does that, and without the editor's
    plugin = "channels/neomoon"
    servers = json.loads(real(LAUNCHER / "container" / plugin / ".mcp.json").read_text())["mcpServers"]
    (base / "mcp.json").write_text(json.dumps({"mcpServers": {"git": servers["git"]}}))
    masks.append(f"{base}/mcp.json:/opt/neomoon/{plugin}/.mcp.json")

    home = base / "home/claude"
    if not home.is_symlink():
        home.symlink_to(CLAUDE)
    remember(base / "home", *memory)
    for top, path in fixed:
        rw += below(top, path)
    return {
        "model": "opus",
        "ro": [str(p) for p in ro]
        + [str(path) for _, path in fixed]
        + masks
        + [f"{LAUNCHER}/container:/opt/neomoon", settings(base, "low")],
        "rw": list(dict.fromkeys(str(p) for p in rw)),
        "limits": {"memory": "16G", "tasks": 4096, "cpus": f"0-{max(1, os.cpu_count() // 2) - 1}"},
        "env": {"CLAUDE_ROLE": role, "NEOMOON_ROLE": role} | env,
        "path": ["/opt/neomoon/shims", "/opt/neomoon/cmd", str(CLAUDE / "_tools/neomoon/bin")],
        # read anew at each start of the session, as the plugin is, so that a change in main needs no new spec
        "prompt": [str(real(t)) for t in texts],
        "settings": "/opt/settings.json",
        "plugins": [f"/opt/neomoon/{plugin}"],
    }


def author(name, email):
    return {f"GIT_{who}_{key}": value for who in ("AUTHOR", "COMMITTER") for key, value in (("NAME", name), ("EMAIL", email))}


def asked():
    """The folder of the requests to the host, and in it the folders for what only the user may ask."""
    requests = SERVICES / "host/requests"
    theirs = [(requests, folder) for folder in requests.iterdir() if folder.is_dir()]
    if not theirs:
        sys.exit(f"no folder in {requests}: the launcher makes it, so start the containers first")
    return requests, theirs


def mechanic(base):
    """The folders are the user's choice of 2026-12-30. The checkouts are writable, as the operator owns Neomoon: what it
    lands runs on the host, in the editor and on the other hosts, and no one is asked."""
    own = SERVICES / "mechanic"
    requests, theirs = asked()
    rw = [CLAUDE / name for name in ("operator", "context", "design", ".build")] + [SERVICES / "locks", requests]
    rw += [own, SERVICES / "neomoon/merge-queue", *OURS, *map(clone_of, OURS)]
    # the old container and the host write by name in these, and a link there would lead them on
    fixed = [(own, own / name) for name in ("hello", "stream", "logs", "handbacks")]
    masks = [f"{base}/nothing:{f}" for f in own.glob("*-token")]
    # its pipe takes the user's words, and a read-only mount does not keep a pipe from being written to
    masks.append(f"{base}/empty:{SERVICES}/manager/stream")
    voice = SERVICES / "identities/mechanic.md"
    guide = LAUNCHER / "container/mechanic"
    names = SERVICES / "identities/roles.json"
    called = json.loads(real(names).read_text()) if names.exists() else {}
    return moved(
        "mechanic",
        base,
        rw=rw,
        # what the manager hands over lies in its workspaces
        ro=[CLAUDE / "assistant"]
        + [SERVICES / name for name in ("update", "neomoon", "manager", "usage-db", "identities", "host/results")],
        fixed=fixed + theirs,
        masks=masks,
        texts=[
            voice if voice.exists() else guide / "identity.md",
            guide / "CLAUDE.md",
            LAUNCHER / "container/playbook.md",
            HERE / "operator.md",
        ],
        # the gauge's other checks read what is not in here
        env={"MECHANIC_CHECKS": "heartbeat runs load builddirs secrets"}
        | author(called.get("mechanic", {}).get("name") or "mechanic", "mechanic@claude-mechanic.invalid"),
        memory=(CONTAINERS / "mechanic", clone_of(CLAUDE / "_tools/neomoon")),
    )


# The user's choice of 2026-12-30: what the manager's role may write in ~/claude, beside the boxes of the bus, the requests to
# the host and the git data of the user's projects.
MANAGER_WRITES = [
    "assistant",  # its worktrees, one folder per task
    "context",  # the tracker and the decision log
    "design",  # plans and mock-ups
    ".build",  # build output
    ".bin",  # scripts for the host: `neom cmd` shows the user one and asks before it runs
    ".services/locks",  # one build at a time
    ".services/ask/pending",  # questions that can wait
    ".services/sched",  # its schedules, the user's reminders
    ".services/tasks",  # the board's list of its agents and long commands
    ".services/reviews",  # results for the user to read
]
MANAGER_READS = [
    *("update", "usage-db", "identities", "host/results", "ask/answered"),
    *("mechanic/briefs", "mechanic/reports"),  # the queued work, and what the operator found
]


def manager(base):
    """Neomoon and the dotfiles are read-only, as the operator owns them. The git data of every other project is writable but
    for its settings and hooks, which the user's own git on the host obeys."""
    ours = [*OURS, *map(clone_of, OURS)]
    requests, theirs = asked()
    # a link there is an older name of a clone, not one more
    clones = [real(c) for c in sorted((CLAUDE / ".bare").glob("*.git")) if c not in ours and not c.is_symlink()]
    # its name and pronouns are filled into its voice here, so a change of them needs a new spec
    ids = SERVICES / "identities"
    voice = ids / "manager.md" if (ids / "manager.md").exists() else LAUNCHER / "container/identity.md"
    files = [Path.home() / ".config/claude/agent.json", ids / "agent.json", LAUNCHER / "container/agent.json"]
    agent = json.loads(next(f for f in files if f.exists()).read_text())
    text = real(voice).read_text()
    for key, value in (agent | agent["pronouns"]).items():
        text = text.replace("{{%s}}" % key, str(value))
    (base / "voice.md").write_text(text)
    # commits in the user's projects have the author they have today
    ask = ["git", "config", "--file", str(CONTAINERS / "git/config")]
    name, email = (
        subprocess.run([*ask, key], capture_output=True, text=True).stdout.strip() for key in ("user.name", "user.email")
    )
    # a new branch would write its upstream into the settings, and worktrees that are not in here are not gone
    git = {"branch.autoSetupMerge": "false", "gc.worktreePruneExpire": "never"}
    env = {"GIT_CONFIG_COUNT": str(len(git))}
    for n, (key, value) in enumerate(git.items()):
        env |= {f"GIT_CONFIG_KEY_{n}": key, f"GIT_CONFIG_VALUE_{n}": value}
    host = CLAUDE / "CLAUDE.md"  # what is true on this host alone
    return moved(
        "manager",
        base,
        rw=[CLAUDE / name for name in MANAGER_WRITES] + [requests] + clones,
        ro=[*ours, *(SERVICES / name for name in MANAGER_READS)],
        fixed=[(clone, clone / "hooks") for clone in clones] + theirs,
        masks=[str(real(clone / "config")) for clone in clones],
        texts=[
            base / "voice.md",
            LAUNCHER / "container/manager/CLAUDE.md",
            LAUNCHER / "container/playbook.md",
            *([host] if host.exists() else []),
            HERE / "manager.md",
        ],
        env=env | author(name or agent["name"], email or "manager@claude-manager.invalid"),
        memory=(CONTAINERS, CLAUDE),
    ) | {
        "rest": False
    }  # it waits for its agents, and a rested session forgets them


ROLES = {"trial": trial, "mechanic": mechanic, "manager": manager}
# what the tools of a role that moved need beside the test role's
RUNTIME = os.environ.get("NEOMOON_RUNTIME_STORE") or f"path:{LAUNCHER}#runtime"
PACKAGES = f"{RUNTIME} nixpkgs#gawk nixpkgs#util-linux nixpkgs#diffutils nixpkgs#procps nixpkgs#which"


def spec(role, base, mode):
    """The test role's spec, with what makes it this role on 1.0's screens, beside role.json: one that runs is in use."""
    file = base / "role.json.new"
    run("sh", HERE / "test-role.sh", base, mode, PACKAGES="" if role == "trial" else PACKAGES, SPEC=str(file))
    for folder in (SERVICES / role / "stream", SERVICES / "bus" / role):
        folder.mkdir(parents=True, exist_ok=True)
    words = V2 / "words" / role
    for folder in ("user/host", "user/neomoon-desktop", "user-state"):
        (words / folder).mkdir(parents=True, exist_ok=True)
    made = json.loads(file.read_text())
    more = ROLES[role](base)
    for key in ("ro", "rw"):
        made[key] += more.pop(key)
    made["env"] |= more.pop("env", {})
    # scripts begin with the one, and the editor's check works in the other
    made["links"] |= {"/usr/bin/env": str(Path(made["tools"]["cat"]).with_name("env")), "/var/tmp": "/tmp"}
    made["env"]["PATH"] = ":".join([*more.pop("path", []), made["env"]["PATH"]])
    made |= {"rest": True} | more
    made |= {
        "role": role,
        "bus": {
            "words": str(words),
            "inbox": str(SERVICES / "bus" / role / "inbox.jsonl"),
            "stream": str(SERVICES / role / "stream"),
            "heartbeat": str(SERVICES / role / "heartbeat"),
            "busy": str(SERVICES / "busy" / f"{role}.json"),
        },
    }
    file.write_text(json.dumps(made, indent=2) + "\n")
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
    if verb not in ("login", "start", "stop", "spec") or len(args) != (2 if verb == "spec" else min(1, len(args))):
        sys.exit(f"trial.py [{' | '.join(ROLES)}] [login | start | stop | spec <folder>]")
    if verb == "spec":
        new = spec(role, Path(args[1]).absolute(), "plain")
        print(f"spec: {new.replace(new.with_name('role.json'))}")
    elif verb == "stop":
        run(newest(), "stop", STATE, role)
    else:
        neomoon = newest()
        new = spec(role, V2 / role, "unit")
        if not (new.parent / "home/.claude/.credentials.json").exists():
            print(f"the role {role} is not signed in yet")
            run(neomoon, "login", STATE, new)
        if verb == "login":
            return
        follow(role)
        run(neomoon, "start", STATE, role, new.with_name("role.json"), "--new", new)


if __name__ == "__main__":
    main(*sys.argv[1:])
