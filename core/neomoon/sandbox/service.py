# python3 -I service.py <service> [start | stop | spec <folder>] | list: on the host, a service of a container that 2.0 runs in a
# sandbox instead: one of the manager's container, an editor slot, by the name of its folder (claude-neomacs-b is dev), or
# neomoon-gateway, which the first slot's container has, or a service of the user's own (programs.neomoon.services).
# `start` hands it over: the container's copy is stopped only once the new one has said that it can work, and runs on if it
# cannot. On a service that 2.0 has it is a restart, with a new spec; if that copy cannot work, the spec before is started
# again, and the container has the service only when that fails too. `stop` gives it back. `spec` only makes the spec, for a
# container (`neomoon start --plain`). `list` names them all but the editor slots, which only this command hands over;
# `neom restart <service>` calls it for the others.
#
# Which side has it is said by the service's `only` file, and service.sh keeps a second copy from running. A service that
# moves needs a function here that names its folders, and a `run` that knows the word `check`. An editor has taken its turn
# only once its daemon answers on its socket; its open frames close. Needs
# programs.neomoon.v2Trial (docs/operating.md), and runs from a generation as trial.py does.

import contextlib
import fcntl
import functools
import http.client
import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import socket
import ssl
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parents[2] / "container")]
import editor_slots  # noqa: E402
import trial  # noqa: E402
from trial import CLAUDE, CONTAINERS, LAUNCHER, SERVICES, STATE, V2, clone_of, program, real, run  # noqa: E402

del sys.path[:2]

# what asks an editor's daemon whether it is up, at each of its starts; a program without a suffix
_loader = importlib.machinery.SourceFileLoader("start_watch", str(LAUNCHER / "container/start-watch"))
start_watch = importlib.util.module_from_spec(importlib.util.spec_from_loader("start_watch", _loader))
_loader.exec_module(start_watch)

SIDE = "2.0"
PATIENCE = 60  # seconds for the new copy to say that it can work
STEADY = 5  # that a service of the user's own has to run after its start
NOTE = 45  # for what a service has under way to end: a note of host-commits takes less
ANSWER = 90  # for an editor's daemon to answer: more than start-watch gives it, which then has written down what it waits for


def speaker():
    """The role that gets what is sent to the manager."""
    return trial.stand_in().get("NEOMOON_SPEAKER", "manager")


def follows(name):
    """Refuse a service that reads the speaker's session while that is in 1.0."""
    if not (V2 / speaker() / "role.json").exists():
        sys.exit(f"the {speaker()}'s session is in 1.0: {name} follows it to 2.0, not before")


def shipped(name):
    """What the container would start on the way back, in the folder that the sandbox can write."""
    files = [SERVICES / name / file.name for file in sorted((LAUNCHER / "container/services" / name).iterdir())]
    return [file for file in files if file.is_file()]


def way_back(name):
    """The same of a service whose `env` is covered, without the files that are written from outside."""
    return [file for file in shipped(name) if file.name not in ("env", "only", "disabled")]


def ours(*names):
    """Folders of .services, made where they are missing: one that comes later would not be in the sandbox."""
    folders = [SERVICES / name for name in names]
    for folder in folders:
        folder.mkdir(parents=True, exist_ok=True)
    return folders


def metrics_store():
    """The folder of the metrics store, to write, and in it, to read, what the container starts there as the service
    `metrics`, once it has that."""
    return ours("metrics")[0], [file for file in shipped("metrics") if file.exists()]


def words(role=None):
    """The user's, in the box that a service writes its alarms to: this role's, else the speaker's."""
    role = role or speaker()
    return f"bus/{role}/user", f"bus/{role}/user-state"


def sessions(base):
    """The stream and the beat of each session of 2.0, by which its agents are known."""
    (base / "nothing").touch()
    seen, masks = [], []
    for role in sorted(p.parent.name for p in V2.glob("*/role.json")):
        seen += [str(real(path)) for path in (SERVICES / role / "stream", SERVICES / role / "heartbeat") if path.exists()]
        if (SERVICES / role / "stream/in").exists():  # a pipe takes requests through a read-only mount too
            masks.append(f"{base}/nothing:{SERVICES}/{role}/stream/in")
    return seen + masks


def streams(base):
    """Where each session has its socket, and a mask over the pipe beside that, which takes requests through a read-only mount
    too."""
    (base / "nothing").touch()
    found = [path for path in sorted(SERVICES.glob("*/stream")) if path.is_dir() and path.resolve() == path]
    return found, [f"{base}/nothing:{path}/in" for path in found if (path / "in").exists()]


def words_of_2_0():
    """Mounts of the user's words to the roles of 2.0, (`rw`, `ro`): they lie outside ~/claude, over the bus's (run.nu,
    `v2-words-mounts`)."""
    files = (trial.config() / "roles").glob("*.json")
    declared = {file.stem for file in files if trial.manifest(file.stem).get("session", {}).get("v2")}
    marked = {path.name for path in (V2 / "moved").glob("*")}
    rw, ro = [], []
    for role in sorted(declared | marked):
        for name, kind in (("user", rw), ("user-state", ro)):
            said, box = V2 / "words" / role / name, SERVICES / "bus" / role / name
            for folder in (said, box):
                folder.mkdir(parents=True, exist_ok=True)
            kind.append(f"{real(said)}:{real(box)}")
    return rw, ro


def keep_set(base, packages):
    """As long as the spec names them, also when the home generation that brought them is gone."""
    run("nix-store", "--realise", packages, "--add-root", base / "editor")


def editor_set(base):
    """What the home generation brought for 2.0's editor, as it is now."""
    config = trial.config()
    if not (config / "editor").exists():
        sys.exit(
            f"no {config}/editor, from which 2.0 runs an editor: `just home` brings it, with v2Trial.enable and neomacs on in "
            'programs.neomoon (docs/operating.md, "The editor\'s packages")'
        )
    packages = (config / "editor").resolve()
    keep_set(base, packages)
    return packages


def errwatch(base):
    """It reads the services' logs, the host's status, the editor's errors, the sessions of 2.0 and Neomoon's commits; it
    writes its own folder, the metrics, and its alarms to the manager and the operator."""
    # whether an agent of a 1.0 session is stuck is seen by its processes, which only the container has
    follows("errwatch")
    store, kept = metrics_store()
    rw = [*ours("errwatch", *dict.fromkeys((f"bus/{speaker()}", "bus/mechanic"))), store]
    ro = [*ours("host", "tasks/records", "neomoon/merge-queue", *words(), *words("mechanic")), *kept]
    # a file by itself where its folder holds more: these are only ever appended to or cut in place
    errors = SERVICES / "emacs/errors.jsonl"
    logs = [run.with_name("log") for run in sorted(SERVICES.glob("*/run")) if os.access(run, os.X_OK)]
    logs = [log for log in logs if not log.parent.is_symlink() and log.parent.name != "errwatch"]
    for file in (errors, *logs):
        file.parent.mkdir(exist_ok=True)
        real(file).touch()
    ro += [errors, *logs]
    checkout = CLAUDE / "_tools/neomoon"
    ro += [checkout, clone_of(checkout), *shipped("errwatch")]
    masks = [f"{LAUNCHER}/container:/opt/neomoon", *sessions(base)]
    for role in sorted(p.parent.name for p in V2.glob("*/role.json")):
        projects = V2 / role / "home/.claude/projects"
        if projects.is_dir():
            masks.append(f"{real(projects)}:/mnt/{role}-claude/projects")
    shutil.copyfile(editor_slots.screen_file(), base / "screen.json")
    masks.append(f"{base}/screen.json:{editor_slots.MOUNT}")
    return {
        "ro": [str(real(path)) for path in dict.fromkeys(ro)] + masks,
        "rw": [str(real(path)) for path in rw],
        "network": False,
        "env": trial.stand_in(),
        "limits": {"memory": "1G", "tasks": 128, "cpus": "0-1"},
    }


def usage_db(_):
    """It reads the transcripts and usage samples of the manager and the mechanic, and the mechanic's repairs; it writes its
    own folder, where the forecast's readers find it."""
    follows("usage-db")  # the container's own Claude state is not in the sandbox
    repairs = SERVICES / "mechanic/repairs.jsonl"
    repairs.parent.mkdir(exist_ok=True)
    real(repairs).touch()
    ro = [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(file)) for file in [repairs, *shipped("usage-db")])]
    for role in ("manager", "mechanic"):  # as USAGE_EXTRA_ROOTS in its `run`
        state = V2 / role / "home/.claude" if (V2 / role / "role.json").exists() else CONTAINERS / role / "claude"
        if (state / "projects").is_dir():
            real(state / "usage.jsonl").touch()  # only ever appended to
            # the two alone: the sign-in lies beside them
            ro += [f"{real(state / name)}:/mnt/{role}-claude/{name}" for name in ("projects", "usage.jsonl")]
    return {
        "ro": ro,
        "rw": [str(real(SERVICES / "usage-db"))],
        "network": False,
        "limits": {"memory": "2G", "tasks": 128, "cpus": "0-1"},
    }


def agentstats(base):
    """It reads main of the launcher's clone, errwatch, the task records, the tracker, the merge queue and usage.sqlite; it
    writes its own folder."""
    checkout = CLAUDE / "_tools/neomoon"
    if not (checkout / ".git").exists():
        sys.exit(f"no checkout in {checkout}: there are no commits to count")
    clone = clone_of(checkout)
    context = CLAUDE / "context"  # the tracker is replaced whole
    context.mkdir(exist_ok=True)
    links = SERVICES / "tasks/links.jsonl"  # history, which nothing writes any more
    # usage-db's folder, not the file alone: without its journal a write that was cut off would be read as data
    ro = [*ours("errwatch", "tasks/records", "neomoon/merge-queue", "usage-db"), context, *shipped("agentstats")]
    ro += [links] if links.exists() else []
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(path)) for path in ro)]
        + bare_of_settings(base, clone, ("objects", "refs")),
        "rw": [str(real(path)) for path in ours("agentstats")],
        "network": False,
        # git is asked at the clone, where only our settings are
        "env": {"NEOMOON_REPO": str(clone), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"},
        "limits": {"memory": "1G", "tasks": 128, "cpus": "0-1"},
    }


def metrics(_):
    """It reads the host's status and the runs of its daily clean, both replaced whole in their folder; it writes its own
    folder, which is the store's: SQLite in WAL mode needs all of it, and locks it across the sandboxes, as they have one
    kernel."""
    store, kept = metrics_store()
    if not kept:
        sys.exit("the manager's container has no service `metrics` yet: neom restart services, then this again")
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(path)) for path in [*ours("host"), *kept])],
        "rw": [str(real(store))],
        "network": False,
        "limits": {"memory": "512M", "tasks": 128, "cpus": "0-1"},
    }


def budget_governor(base):
    """It reads the forecast, the host's status, the tracker, who is at work and when the old watch named the operator's
    next job; it writes its own folder, its table in usage.sqlite, for which SQLite needs the folder, and the boxes of the
    manager, the operator and each other role of 2.0, which it tells of their cards."""
    follows("budget-governor")  # the agents of a 1.0 session are seen by their transcripts too, which only the container has
    context = CLAUDE / "context"  # the tracker is replaced whole
    context.mkdir(exist_ok=True)
    briefs = CLAUDE / "briefs"  # `tracker next` gives the text of the file that an entry names
    others = sorted(p.parent.name for p in V2.glob("*/role.json"))
    others = [role for role in others if (SERVICES / "bus" / role / "inbox.jsonl").is_file()]
    roles = dict.fromkeys((speaker(), "mechanic", *others))
    boxes = [f"bus/{role}" for role in roles]
    ro = [*ours("host", "tasks/records", "mechanic/briefs", *(word for role in roles for word in words(role))), context]
    names = SERVICES / "identities/roles.json"  # `tracker` knows by it which role an assignee is
    ro += [names] if names.is_file() else []
    ro += [briefs] if briefs.is_dir() else []
    stamp = SERVICES / "mechanic/watch-queue"  # touched in place; where it is missing it is made as one long past
    if not stamp.exists():
        stamp.touch()
        os.utime(stamp, (0, 0))
    ro.append(stamp)
    ro += [*shipped("budget-governor"), *shipped("usage-db")]
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(path)) for path in dict.fromkeys(ro)), *sessions(base)],
        "rw": [str(real(path)) for path in ours("budget-governor", "usage-db", *boxes)],
        "network": False,
        "env": trial.stand_in(),
        "limits": {"memory": "1G", "tasks": 128, "cpus": "0-1"},
    }


def no_token(base):
    """The mask over the 1.0 channel's token, which lies in the scheduler's folder."""
    token = SERVICES / "scheduler/channel-token"
    os.close(os.open(token, os.O_CREAT | os.O_NOFOLLOW, 0o600))
    (base / "nothing").touch()
    return f"{base}/nothing:{real(token)}"


def scheduler(base):
    """It reads the schedules, the forecast and the manager's beat, and for a schedule with a `role` that role's budget by
    bin/claude-usage of the checkout; it writes its own folder, the event log and the manager's box."""
    follows("scheduler")  # a fire is `missed` by the beat that 2.0 keeps
    if not (SERVICES / "schedules/run").exists():  # handed over before that, the page would be gone
        sys.exit("the manager's container has no service `schedules` yet: neom restart services, then this again")
    rw = ours("scheduler", "bus/events", f"bus/{speaker()}", "sched/fire")  # fire: the requests to fire one now
    token = no_token(base)
    checkout = CLAUDE / "_tools/neomoon"
    ro = [*ours("sched", "usage-db", "budgets", *words()), SERVICES / speaker() / "heartbeat", *shipped("scheduler")]
    ro += [checkout] if checkout.is_dir() else []
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(path)) for path in ro), token],
        "rw": [str(real(path)) for path in rw],
        "network": False,
        "env": trial.stand_in(),
        "limits": {"memory": "1G", "tasks": 128, "cpus": "0-1"},
    }


def schedules(base):
    """The scheduler's page. It reads the schedules, the forecast and the beat; it writes its own folder, where its socket
    is, the scheduler's, for schedule.org is replaced whole there, and the requests to fire."""
    installed = SERVICES / "schedules/serve.py"  # the container's start brings it, with the proxy's route to the socket
    if not installed.is_file() or "SCHEDULES_SOCKET" not in installed.read_text():
        sys.exit("the manager's container has no page for 2.0 yet: neom restart services, then this again")
    own, state, fire = ours("schedules", "scheduler", "sched/fire")
    beat = SERVICES / speaker() / "heartbeat"
    ro = [*ours("sched", "usage-db"), *([beat] if beat.exists() else [])]
    ro += [*shipped("schedules"), *shipped("scheduler")]
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(path)) for path in ro), no_token(base)],
        "rw": [str(real(path)) for path in (own, state, fire)],
        "network": False,  # the proxy reaches its socket by the path
        "env": trial.stand_in() | {"SCHEDULES_SOCKET": str(real(own) / "sock")},
        "limits": {"memory": "512M", "tasks": 128, "cpus": "0-1"},
    }


def graphs(_):
    """Grafana, which serves its pages on the socket in its folder, where the proxy finds it. It reads the databases that its
    dashboards show and the host's status; it writes its folder, the metrics store and the keyboard's, whose database it
    makes where there is none."""
    installed = SERVICES / "graphs/run"  # the container's start brings it, with the proxy's route to the socket
    if not installed.is_file() or "GRAPHS_SOCKET" not in installed.read_text():
        sys.exit("the manager's container has no graphs for 2.0 yet: neom restart services, then this again")
    own, keyboard = ours("graphs", "keyboard")
    store, kept = metrics_store()
    ro = [*ours("usage-db", "agentstats", "status"), *shipped("graphs"), *kept]
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(path)) for path in ro)],
        "rw": [str(real(path)) for path in (own, keyboard, store)],
        "network": False,  # the proxy reaches its socket by the path
        "packages": "grafana",
        "env": {"GRAPHS_SOCKET": str(real(own) / "sock")},
        "limits": {"memory": "1G", "tasks": 256, "cpus": "0-1"},
    }


def host_roles(base):
    """This host's role files, for container/roles-merge.sh: the mount and the variable that names it."""
    roles = base / "host/neomoon-roles"
    shutil.rmtree(roles, ignore_errors=True)
    roles.mkdir(parents=True)
    for file in (trial.config() / "roles").glob("*.json"):  # a copy: its generation may be collected
        shutil.copyfile(file, roles / file.name)
    return f"{roles}:/run/neomoon-roles", {"NEOMOON_ROLES_DIR": "/run/neomoon-roles"}


def docs(base):
    """It reads what its documents are made from (core/neomoond/src/session/docs.rs); it writes its own folder, where its
    sockets are."""
    context = CLAUDE / "context"  # the tracker is replaced whole, as the files of these folders are
    context.mkdir(exist_ok=True)
    folders = ours("tasks/records", "reviews", "approve/requests", "ask/pending", "look", "warnings", "emacs")
    names = SERVICES / "identities/roles.json"  # for the roles' colours, with the host's role files
    ro = [context, *folders, *shipped("docs"), *([names] if names.exists() else [])]
    roles, env = host_roles(base)
    (base / "nothing").touch()
    # the document `doctor` stays empty: in here the doctor would report on the sandbox
    masks = [f"{LAUNCHER}/container:/opt/neomoon", roles, f"{base}/nothing:/opt/neomoon/shims/neomoon-doctor"]
    return {
        "ro": masks + [str(real(path)) for path in ro],
        "rw": [str(real(path)) for path in ours("docs")],
        "network": False,  # its sockets have a path, by which the gateway reaches them all the same
        "env": env,
        "limits": {"memory": "512M", "tasks": 256, "cpus": "0-1"},
    }


def host_commits(base):
    """The link between the user's hosts. It reads the clone, the dotfiles' git data, the roles' names and who reads the bus; it writes its own folder
    and the roles' boxes. Wider than any role: the socket of neomoon-run, by which it reads the other hosts and sends them notes
    under any role's name, and the socket of every session here, which would take more than the reading it passes on."""
    if not (SERVICES / "take-in/run").exists():  # handed over before that, nothing would take in what it fetches
        sys.exit("the manager's container has no service `take-in` yet: neom restart services, then this again")
    (own, bus, *read) = ours("host-commits", "bus", "remote-run", "identities")
    (base / "empty").mkdir(exist_ok=True)
    roles, env = host_roles(base)
    ro, rw = [bus, *read, *shipped("host-commits")], [own]
    # a call into the editor runs code there, and a socket can be reached through a read-only mount too
    masks = [f"{LAUNCHER}/container:/opt/neomoon", roles, f"{base}/empty:{ours('bus/editor/rpc')[0]}"]
    for box in sorted(inbox.parent for inbox in bus.glob("*/inbox.jsonl")):
        rw.append(box)
        ro += ours(f"bus/{box.name}/user", f"bus/{box.name}/user-state")
    sockets, pipes = streams(base)
    for checkout in (CLAUDE / "_tools/neomoon", CLAUDE / "_tools/dotfiles"):  # their git data alone, no file of theirs
        if (checkout / ".git").exists():
            ro += dict.fromkeys((checkout / ".git", clone_of(checkout)))
    return {
        "ro": [str(real(path)) for path in ro] + [str(path) for path in sockets] + masks + pipes,
        "rw": [str(real(path)) for path in rw],
        "network": False,  # neomoon-run reaches the other hosts for it
        "env": env | trial.stand_in(),
        "limits": {"memory": "1G", "tasks": 256, "cpus": "0-1"},
    }


# what git reads where the clone's own settings are
GIT_CONFIG = """[core]
\trepositoryformatversion = 0
\tbare = true
[gc]
\tauto = 0
\tworktreePruneExpire = never
[maintenance]
\tauto = false
"""


def bare_of_settings(base, clone, folders=("objects", "refs", "logs", "worktrees")):
    """The clone at its own place without its config, hooks and attributes, in which any role can name a program that git then
    runs. Those of its folders that hold data are mounts over a folder of ours. A mount over the file `config` would not
    last: git puts a new one in its place."""
    if clone.parent != CLAUDE / ".bare":
        sys.exit(f"{clone} is no clone in {CLAUDE}/.bare: only a checkout that is a worktree of one there can be taken in to")
    asked = ["git", "config", "--file", str(clone / "config"), "core.repositoryformatversion"]
    if subprocess.run(asked, capture_output=True, text=True).stdout.strip() not in ("", "0"):
        sys.exit(f"{clone} has another format than the one that is known here")
    own, whole = base / "git", "/mnt/clone"
    own.mkdir(exist_ok=True)
    (own / "config").write_text(GIT_CONFIG)
    shutil.copyfile(clone / "HEAD", own / "HEAD")
    for name in ("packed-refs", "shallow"):  # git replaces them in the folder that a link leads to
        if not (own / name).is_symlink():
            (own / name).symlink_to(f"{whole}/{name}")
    data = [clone / name for name in folders if (clone / name).is_dir()]
    for folder in data:  # where they are mounted: in a folder that is mounted read-only none can be made then
        (own / folder.name).mkdir(exist_ok=True)
    return [f"{own}:{clone}", f"{real(clone)}:{whole}", *(str(real(path)) for path in data)]


def take_in(base):
    """It takes in what the link has fetched, by neom-land of this generation, and has what a landing needs: the checkout,
    the clone, the merge queue, the metrics, the mechanic's folder for the lease, and its box of the bus without the user's words. No
    stream, no socket. The gate runs code of another host, in walls of its own (gate.py) that show it none of .services."""
    checkout = CLAUDE / "_tools/neomoon"
    if not (checkout / ".git").exists():
        sys.exit(f"no checkout in {checkout}: there is nothing to take in to")
    clone = clone_of(checkout)
    joins = CLAUDE / "operator/joins"  # where the operator's sandbox has them
    joins.mkdir(parents=True, exist_ok=True)
    own, queue, mechanic, box = ours("take-in", "neomoon/merge-queue", "mechanic", "bus/mechanic")
    metrics, kept = metrics_store()
    (base / "nothing").touch()
    (base / "empty").mkdir(exist_ok=True)
    (mechanic / "run").touch()  # an executable one is started in the manager's container
    masks = [f"{base}/nothing:{file}" for file in (mechanic / "run", *mechanic.glob("*-token"))]
    if (mechanic / "stream").is_dir():  # a pipe takes requests through a read-only mount too
        masks.append(f"{base}/empty:{mechanic}/stream")
    ro = [*ours("host-commits", *words("mechanic")), *shipped("take-in"), *kept]
    beat = SERVICES / "manager/heartbeat"  # a lease that is old is void unless its holder lives
    ro += [beat] if beat.exists() else []
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", f"{LAUNCHER}:/opt/launcher", *(str(real(path)) for path in ro), *masks],
        "rw": [str(real(path)) for path in (own, queue, metrics, mechanic, box, joins, checkout)]
        + bare_of_settings(base, clone),
        "store": "bubblewrap diffutils which",
        "links": {"/var/tmp": "/tmp"},  # where the editor's check works
        "env": {
            "GIT_COMMON_DIR": str(clone),  # not where a worktree's own data says, which a role can write
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
            "NEOMOON_GATE": "/opt/launcher/core/neomoon/sandbox/gate.py",
            "NEOMOON_LAND_BIN": "/opt/launcher/bin",
        },
        "limits": {"memory": "8G", "tasks": 4096, "cpus": f"0-{max(1, os.cpu_count() // 2) - 1}"},
    }


# where the sign-in of the manager's container lies in claude's file; beside it are those of its MCP servers, which stay
SIGN_IN = "claudeAiOauth"
SIGN_IN_AGAIN = "sign the manager in again (S in Neomoon's menu, or `podman exec -it claude-manager claude auth login`)"


def sign_in_files():
    """In the manager's container, and in the sandbox of haiku."""
    return CONTAINERS / "claude/.credentials.json", V2 / "services/haiku/home/.claude/.credentials.json"


def sign_in_file(file):
    """What is in it; empty for one that is missing or cut off. Whoever has the folder can write there, so no link is followed."""
    try:
        with open(os.open(real(file), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)) as opened:
            found = json.load(opened)
    except (OSError, ValueError):
        return {}
    return found if isinstance(found, dict) else {}


def sign_in(file):
    """The sign-in in it, None where there is none that could be renewed. Never to be printed."""
    found = sign_in_file(file).get(SIGN_IN)
    return found if isinstance(found, dict) and found.get("refreshToken") else None


def write_sign_in(file, found):
    """In place: the containers that hide this file have a mount over it, which a new file in its place would take away. What is
    there goes only once there is room for the new text: it may hold the one copy of an MCP sign-in."""
    real(file.parent).mkdir(mode=0o700, parents=True, exist_ok=True)
    text = json.dumps(found).encode()
    with open(os.open(real(file), os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600), "wb") as opened:
        os.fchmod(opened.fileno(), 0o600)
        os.posix_fallocate(opened.fileno(), 0, len(text))
        opened.write(text)
        opened.truncate()
        opened.flush()
        os.fsync(opened.fileno())


def pass_sign_in(name, to_sandbox):
    """haiku's sign-in goes to the side that runs it. claude renews it with a key that works once, so only one side may have
    it: it is taken away here once it is there. Cut off between the two, both have it, and the one renewed last is right: that
    ends last. The file's time says less, as claude writes the sign-ins of MCP servers there too."""
    if name != "haiku":
        return
    giver, taker = sign_in_files() if to_sandbox else reversed(sign_in_files())
    given, there = sign_in(giver), sign_in(taker)
    if not given:
        return

    def age(found, file):
        ends = found.get("expiresAt")
        return ends if isinstance(ends, int) else 0, file.stat().st_mtime_ns

    if not there or age(given, giver) > age(there, taker):
        write_sign_in(taker, sign_in_file(taker) | {SIGN_IN: given})
    write_sign_in(giver, {key: value for key, value in sign_in_file(giver).items() if key != SIGN_IN})


def haiku(base):
    """It has its own folder, claude and the network, and nothing else of ~/claude. Its sign-in is that of the manager's
    container, which `start` brings once the copy there has ended (pass_sign_in)."""
    if trial.host_config().get("manager") is not False:
        session = trial.manifest("manager").get("session", {})
        if not session.get("v2") and not (V2 / "moved/manager").exists():
            sys.exit("the manager's session is in 1.0 and uses the sign-in that haiku would take: haiku follows it to 2.0")
    if not any([sign_in(file) for file in sign_in_files()]):  # each is looked at: a link is refused before anything is stopped
        sys.exit(f"claude-manager has no Claude sign-in for haiku: {SIGN_IN_AGAIN}, then this again")
    own = real(ours("haiku")[0])
    # service.sh runs what is in `env`, which any role can write: that could read the sign-in
    env = real(own / "env")
    for file in (base / "nothing", env):
        os.close(os.open(file, os.O_CREAT | os.O_NOFOLLOW, 0o666))
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", f"{base}/nothing:{env}", *(str(real(file)) for file in shipped("haiku"))],
        "rw": [str(own)],
        "with_claude": True,
        "env": {"HAIKU_CLAUDE": "/opt/claude"},
        "limits": {"memory": "4G", "tasks": 512, "cpus": "0-1"},
    }


def haiku_fails(own):
    """Why it does not answer, None if it does: whether a sign-in still holds is known only by a call of the model."""
    body, replies = b'{"prompt": "Answer with the word yes."}', []

    def ask():
        with contextlib.suppress(OSError), socket.socket(socket.AF_UNIX) as conn:
            conn.settimeout(PATIENCE)
            conn.connect(str(own / "sock"))
            conn.sendall(b"POST / HTTP/1.0\r\nContent-Length: %d\r\n\r\n%s" % (len(body), body))
            replies.append(conn.makefile("rb").read())
        return replies

    if not wait(ask, PATIENCE):
        return "it does not answer on its socket"
    try:
        answer = json.loads(replies[-1].partition(b"\r\n\r\n")[2])
        if answer.get("text"):
            return None
        why = "".join(c for c in str(answer.get("error")) if c.isprintable())[:200]
    except (ValueError, AttributeError):
        why = "no answer that can be read"
    ended = re.fullmatch("Claude Code gave an error( 401)?", why)
    return why + (f". The sign-in may have ended: {SIGN_IN_AGAIN}, then this again" if ended else "")


def no_env(own, base):
    """The mask over a service's `env`, which any role can write and the container's start runs as a script."""
    (base / "nothing").touch()
    os.close(os.open(real(own / "env"), os.O_CREAT | os.O_NOFOLLOW, 0o666))
    return f"{base}/nothing:{own}/env"


def plain_settings(own, names, value="[A-Za-z0-9.-]+"):
    """What counts of that file all the same: these names alone, and only as plain words."""
    return dict(re.findall(f"^({names})=({value})$", (own / "env").read_text(errors="replace"), re.M))


GATEWAY = "neomoon-gateway"
GATEWAY_SETTINGS = "NEOMOON_DEVICE_LINK_HOST|NEOMOON_UPLOAD_MAX_MB|NEOMOON_DOWNLOAD_MAX_MB"
# in the editor's packages: the libraries that a device gets with Neomoon's own (bundleLibs in bundle.go)
ELPA = "share/emacs/site-lisp/elpa"
DEVICE_LIBS = ("evil", "goto-chg")


def pictures():
    """The folders of ~/claude that roles write in, for the pictures their replies show. Not the checkouts, and nothing whose
    name begins with a dot."""
    folders = [CLAUDE / name for name in ("assistant", "context", "design", "operator", "trial")]
    for role in sorted(file.stem for file in (trial.config() / "roles").glob("*.json")):
        given = trial.manifest(role).get("session", {}).get("folders", [])
        written = [Path(folder["path"]).expanduser() for folder in given if folder.get("mode") == "rw"]
        folders += [trial.workspace(role), *(path for path in written if trial.in_claude(path))]
    return [path for path in dict.fromkeys(folders) if path.is_dir() and path.resolve() == path]


def chats():
    """The box roles that a device can talk to (container/neomoon-gateway/boxchat.go): the folder of each one's socket, where
    that is in ~/claude, and the log of the talk."""
    sockets, logs = [], []
    for file in sorted((trial.config() / "roles").glob("*.json")):
        chat = trial.manifest(file.stem).get("box", {}).get("chat")
        folder = Path(chat.replace("@root", str(CLAUDE), 1)).parent if chat else CLAUDE
        if CLAUDE in folder.parents and folder != SERVICES and folder.is_dir():
            sockets.append(real(folder))
            logs += ours(f"{file.stem}-chat")
    return sockets, logs


def closure(packages):
    """The packages and all they need, each at its own place in the store."""
    asked = ["nix-store", "--query", "--requisites", str(packages)]
    return [Path(path) for path in subprocess.run(asked, stdout=subprocess.PIPE, text=True, check=True).stdout.split()]


def device_store(packages):
    """What of the editor's packages a device gets, the fonts and the libraries."""
    return [
        path
        for path in closure(packages)
        if (path / "share/fonts").is_dir() or any(any(path.glob(f"{ELPA}/{name}-[0-9]*")) for name in DEVICE_LIBS)
    ]


def gateway(base):
    """The door of the user's phone: on the internet for the notifications it pushes, with no port. What comes in comes
    through the two sockets in its own folder. It speaks as the user: it writes their words to every role, denials, and the
    requests that only they may make, and reaches every session and the editor's calls. Of ~/claude it reads what a device is
    shown, and not the transcripts, the keys of the other ways in or a Claude sign-in."""
    packages = editor_set(base)
    own, uploads, bus, answers = ours(GATEWAY, "uploads", "bus", "approve/answers")
    (base / "empty").mkdir(exist_ok=True)
    covered = no_env(own, base)
    settings = plain_settings(own, GATEWAY_SETTINGS)

    rw, ro = words_of_2_0()
    there = {entry.split(":")[1] for entry in rw}
    for box in sorted(path for path in bus.iterdir() if path.name not in ("user", "editor") and not path.is_symlink()):
        if (box / "user").is_dir() or (box / "inbox.jsonl").is_file():
            rw.append(box)
            ro += ours(f"bus/{box.name}/user-state") if str(box / "user") not in there else []
    journal = SERVICES / "approve/journal.jsonl"  # only ever appended to
    real(journal).touch()
    stage, widgets = CLAUDE / ".homun/state/stage", CLAUDE / ".homun/state/widgets"
    for folder in (stage, widgets):
        folder.mkdir(parents=True, exist_ok=True)
    rw += [own, uploads, answers, journal, widgets]
    asks = SERVICES / "host/requests/cockpit"  # the host service makes it: without one nobody would answer
    rw += [asks] if asks.is_dir() else []

    sockets, pipes = streams(base)
    boxes, logs = chats()
    rw += logs
    ro += ours("proxy/fwd/all")  # the names of what every device may open (forwards.go)
    ro += ours("approve/requests", "busy", "tasks/records", "docs", "remote-run", "signin", "emacs/next", "downloads/files", "editor")
    ro += [bus, stage, *ours("status")]  # status: whether what carries the phone's link is up (devlog.go)
    for file in (SERVICES / "proxy/root.crt", SERVICES / "identities/roles.json"):
        ro += [file] if file.exists() else []
    ro += way_back(GATEWAY)
    masks = [f"{LAUNCHER}/container:/opt/neomoon", covered]
    for folder in (uploads, *logs):  # an executable `run` in one would be started in the manager's container
        os.close(os.open(real(folder / "run"), os.O_CREAT | os.O_NOFOLLOW, 0o666))
        masks.append(f"{base}/nothing:{folder}/run")
    # `editor/active` has to lead somewhere, but not to a daemon's own socket, which would run any code: `neomoond rpc` falls
    # back to that
    masks += [f"{base}/empty:{SERVICES}/{name}" for name in SLOTS]
    key = SERVICES / "neomoon-iroh/secret"
    if key.exists():  # beside the files that say how a device comes in, which are replaced whole
        ro.append(key.parent)
        masks.append(f"{base}/nothing:{key}")
    shutil.copyfile(editor_slots.screen_file(), base / "screen.json")
    masks.append(f"{base}/screen.json:{editor_slots.MOUNT}")
    roles, env = host_roles(base)

    state = Path.home() / ".local/state"
    words, mirror = state / "neomoon/words", state / "neomoon-term/mirror"
    for folder in (words, mirror):
        folder.mkdir(parents=True, exist_ok=True)
    # one that is gone at a later start keeps the phone from nothing else. The folder that roles share files in may be a tmpfs,
    # empty after a boot: uploads go to the other one then
    gone = [*sockets, *boxes, *pictures()]
    tree = CLAUDE / "_tools/neomoon/container/emacs-next"  # for a device that follows the checkout
    gone += [real(tree)] if tree.is_dir() else []
    if (CLAUDE / ".tmp").is_dir():
        shared = CLAUDE / ".tmp/shared"
        shared.mkdir(exist_ok=True)
        rw.append(shared)
        gone.append(shared)
    ro += [path for path in gone if path not in rw]
    return {
        "ro": [*(str(path) if isinstance(path, str) else str(real(path)) for path in ro), *masks, *pipes, roles]
        + [f"{words}:/run/neomoon-words", str(mirror), *map(str, [packages, *device_store(packages)])],
        "rw": [str(path) if isinstance(path, str) else str(real(path)) for path in rw],
        "optional": [str(path) for path in gone],
        # the paths that it tells a role or a device are the host's, as they were
        "env": settings | env | trial.stand_in() | {"NEOMOON_ROOT": str(CLAUDE), "NEOMOON_EDITOR": str(packages)},
        "limits": {"memory": "2G", "tasks": 256, "cpus": "0-1"},
    }


def http_answers(own):
    with contextlib.suppress(OSError), socket.socket(socket.AF_UNIX) as conn:
        conn.settimeout(5)
        conn.connect(str(own / "sock"))
        conn.sendall(b"GET /roles HTTP/1.0\r\n\r\n")  # without a key it is refused, which is an answer
        return conn.recv(5) == b"HTTP/"
    return False


IROH = "neomoon-iroh"


def iroh_port():
    """The UDP port of the host by which a device on the same network reaches the node, None without one (lib/lan.nu)."""
    remote = trial.host_config().get("remote") or {}
    port = remote.get("iroh_port")
    return port if remote.get("iroh") is not False and type(port) is int and 0 < port < 65536 else None


def iroh(base):
    """The tunnel's node (docs/iroh-tunnel.md), on the internet. It has its own folder, where its key and the list of the devices
    are; the gateway's, for the socket `tunnel`, without the devices' keys; the open pairings, which it uses up; and the sockets
    of the services that a device may reach. Folders, as a service that starts again makes a new socket."""
    own, door, forwards = ours(IROH, GATEWAY, "proxy/fwd")
    for folder in (door / "pair", door / "devices"):
        real(folder).mkdir(mode=0o700, exist_ok=True)
    (base / "empty").mkdir(exist_ok=True)
    masks = [no_env(own, base), no_env(door, base), f"{base}/empty:{door}/devices"]
    settings = plain_settings(own, "NEOMOON_IROH_ADDRS", r"[0-9a-f.:,\[\]]+")
    port = iroh_port()
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", *(str(real(path)) for path in (door, forwards, *way_back(IROH))), *masks],
        "rw": [str(real(own)), str(door / "pair")],
        "env": settings | ({"NEOMOON_IROH_PORT": str(port)} if port else {}),
        "limits": {"memory": "512M", "tasks": 128, "cpus": "0-1"},
    } | ({"lan_ports": {"udp": [port]}} if port else {})


PROXY = "proxy"
# where it listens in the container, without and with TLS: the host's `ports` say by which ports of the host that is reached
PLAIN, TLS = 8080, 8443


def proxy_ports():
    """The host's ports that lead to the proxy, as (port, which of its two, scope): those its configuration names, and 8080 on the
    loopback, which each manager's container gets too (run.nu, DEFAULT_PORTS)."""
    named = [{"proto": "tcp", "from": "container", "scope": "host"} | entry for entry in trial.host_config().get("ports", [])]
    named = [entry for entry in named if (entry["proto"], entry["from"]) == ("tcp", "container")]
    found = [(entry["host"], entry["container"], entry["scope"]) for entry in named if entry["container"] in (PLAIN, TLS)]
    return found if any(entry["host"] == PLAIN for entry in named) else [*found, (PLAIN, PLAIN, "host")]


def pages():
    """The services with a page on the socket `sock` in their folder while 2.0 has them: Neomoon's own, and those of the user's."""
    theirs = trial.host_config().get("services", {})
    return ["graphs", "schedules", *sorted(name for name in theirs if theirs[name].get("page"))]


def out_of_reach():
    """The services that the container's proxy gives out and 2.0's cannot, as they listen on a port in the container."""
    found = []
    for env in sorted(SERVICES.glob("*/env")):
        name = env.parent.name
        ported = re.search("^PORT=", env.read_text(errors="replace"), re.M) and (env.parent / "run").exists()
        if ported and name != PROXY and not (name in pages() and said(env.with_name("only")) == SIDE):
            found.append(name)
    return found


def given():
    """The services that a line of the tunnel's `allowed` names for a device (allow.rs)."""
    allowed = SERVICES / IROH / "allowed"
    lines = allowed.read_text(errors="replace").splitlines() if allowed.exists() else []
    return {word[1:] for line in lines for word in line.partition("#")[0].split()[2:] if word.startswith("+")}


def proxy_login(own):
    """What of a request to a page is asked, as Caddy's directives; None where nobody is let in. The password's hash and the cookie are
    what `claude-services` made (proxy-password, proxy-open, proxy-rotate-session), each taken only in its plain form."""
    if (own / "open").exists():
        return ""
    users, secret = real(own / "users"), real(own / "session-secret")
    known = users.read_text(errors="replace") if users.exists() else ""
    accounts = re.findall(r"^[A-Za-z0-9_.@-]+ \$2[aby]\$[0-9]+\$[./A-Za-z0-9]+$", known, re.M)
    if not accounts:
        return None
    if not re.fullmatch("[0-9a-f]{64}", said(secret)):
        secret.unlink(missing_ok=True)
        with open(os.open(secret, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as made:
            made.write(os.urandom(32).hex())
    cookie = f"claude_session={said(secret)}"
    itself = " ".join(f"/{name}/*" for name in door_names())  # the gateway checks every request itself
    return f"""\t@nosession {{
\t\tnot header Cookie *{cookie}*
\t\tnot path {itself}
\t}}
\troute {{
\t\tbasic_auth @nosession {{
{"".join(f"\t\t\t{account}\n" for account in accounts)}\t\t}}
\t\theader @nosession +Set-Cookie "{cookie}; Path=/; Max-Age=7776000; HttpOnly; Secure; SameSite=Lax"
\t}}
"""


def door_names():
    """The gateway's, with the one that phones paired long ago still ask for."""
    return [GATEWAY, *(LAUNCHER / "container/services" / GATEWAY / "replaces").read_text().split()]


def caddyfile(own):
    """What 2.0's proxy serves, all from Unix sockets: on its ports the pages behind the login, and without one only the download
    that a live pairing code opens; and each page by itself on a socket in `fwd`, where the tunnel's node, which knows what a
    device may open, finds it."""
    plain, tls = ([port for port, inside, _ in proxy_ports() if inside == which] or [which] for which in (PLAIN, TLS))

    def page(name, service=None):
        folder = SERVICES / (service or name)
        handle = "handle" if (folder / "keep-prefix").exists() else "handle_path"  # it serves under its name itself
        return f"\tredir /{name} /{name}/\n\t{handle} /{name}/* {{\n\t\treverse_proxy unix/{folder}/sock\n\t}}\n"

    nothing = "\thandle {\n\t\trespond 404\n\t}\n"
    login, hosts = proxy_login(own), []
    if login is None:
        site = f"""\thandle /{GATEWAY}/client/pair/* {{
\t\turi strip_prefix /{GATEWAY}
\t\treverse_proxy unix/{SERVICES}/{GATEWAY}/sock
\t}}
\trespond "No proxy password is set." 403
"""
    else:
        names = real(own / "hosts")
        hosts = re.findall("^[A-Za-z0-9._-]+$", names.read_text(errors="replace") if names.exists() else "", re.M)
        hosts = [host for host in hosts if host not in ("127.0.0.1", "localhost")]
        index = "".join(f'<li><a href="/{name}/">{name}</a></li>' for name in pages())
        site = "".join([login, *(page(name, GATEWAY) for name in door_names()), *map(page, pages())])
        site += f"""\t@index path / /services /services/
\thandle @index {{
\t\theader Content-Type "text/html; charset=utf-8"
\t\trespond `<!doctype html><meta charset="utf-8"><title>Neomoon</title><ul>{index}</ul>` 200
\t}}
{nothing}"""
    # with names, a certificate for each, and the first one's for a client that dials an address and names none: that needs a
    # server of TLS alone, and no certificate made on demand, which Caddy would prefer for the address
    secure = ", ".join(f"https://{host}:{port}" for port in tls for host in hosts or [""])
    issuer = "issuer internal {\n\t\t\tlifetime 720h\n\t\t}" if hosts else "issuer internal\n\t\ton_demand"
    forwards = ""
    for name in pages():
        forwards += f"""
http://:80 {{
\tbind unix/{own}/fwd/{name}.sock|0600
\tredir / /{name}/
{page(name)}{nothing}}}
"""
    # the authority's root stays in `data`, and its long intermediate has a phone see the same certificate for weeks. HTTP/3 is
    # UDP, which no port here is
    return f"""{{
\tadmin off
\tpersist_config off
\tskip_install_trust
\tauto_https disable_redirects
\tgrace_period 5s
{f"\tdefault_sni {hosts[0]}\n" if hosts else ""}\torder route after redir
\tpki {{
\t\tca local {{
\t\t\tintermediate_lifetime 8760h
\t\t}}
\t}}
\tservers {{
\t\tprotocols h1 h2
\t}}
}}

(site) {{
\t@insecure {{
\t\tprotocol http
\t\tnot host 127.0.0.1 localhost
\t}}
\tredir @insecure https://{{host}}:{tls[0]}{{uri}} 308
{site}}}

{", ".join(f"http://:{port}" for port in plain)} {{
\timport site
}}

{secure} {{
\ttls {{
\t\t{issuer}
\t}}
\timport site
}}
{forwards}"""


def proxy(base):
    """Caddy, on the host's ports that its configuration names: on the LAN, and so with a network. It has its own folder, with its
    authority's key, and those of the services that it gives out, which it reaches by their sockets; of the gateway's not the
    devices' keys nor the open pairings. Its configuration is made here, where no role writes, for all pages that there can be:
    one that moves, and a device that is given one, needs no other."""
    own, forwards, all_devices, door, *shown = ours(PROXY, "proxy/fwd", "proxy/fwd/all", GATEWAY, *pages())
    real(forwards).chmod(0o700)
    away = out_of_reach() if said(own / "only") != SIDE else []
    lost = [name for name in away if name in given() and not (all_devices / f"{name}.sock").exists()]
    if lost:
        sys.exit(
            f"a paired device opens {', '.join(lost)}, by a port in the manager's container that 2.0's proxy cannot reach: move it "
            "first (neom restart <service>; one of your own by programs.neomoon.services), or take it from the device "
            "(neom device forward del)"
        )
    if away and proxy_login(own) is not None:
        print(f"{PROXY}: no longer in a browser, as it stays in the manager's container: {', '.join(away)}", flush=True)
    (base / "empty").mkdir(exist_ok=True)
    config = base / "Caddyfile"
    config.unlink(missing_ok=True)
    with open(os.open(config, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as made:
        made.write(caddyfile(own))
    masks = [no_env(own, base), no_env(door, base), f"{base}/empty:{all_devices}"]
    for folder in (door / "devices", door / "pair"):
        real(folder).mkdir(mode=0o700, exist_ok=True)
        masks.append(f"{base}/empty:{folder}")
    shown = [str(real(path)) for path in shown]
    ports = {scope: sorted({port for port, _, its in proxy_ports() if its == scope}) for scope in ("host", "lan")}
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", f"{config}:/opt/Caddyfile", *masks]
        + [*shown, *(str(real(path)) for path in (door, *way_back(PROXY)))],
        "rw": [str(real(own))],
        "optional": shown,  # a service that was removed since then keeps the others' pages
        "env": {"PROXY_CONFIG": "/opt/Caddyfile"},
        "ports": ports["host"],
        "lan_ports": {"tcp": ports["lan"]},
        "limits": {"memory": "512M", "tasks": 128, "cpus": "0-1"},
    }


def proxy_answers():
    """Whether it does on each of its ports, as the host reaches them. Any status is an answer."""
    unchecked = ssl.create_default_context()
    unchecked.check_hostname, unchecked.verify_mode = False, ssl.CERT_NONE
    for port, inside, _ in proxy_ports():
        secure = {"context": unchecked} if inside == TLS else {}
        kind = http.client.HTTPSConnection if secure else http.client.HTTPConnection
        with contextlib.closing(kind("127.0.0.1", port, timeout=5, **secure)) as conn:
            try:
                conn.request("GET", "/")
                conn.getresponse()
            except (OSError, http.client.HTTPException):
                return False
    return True


def shows(name):
    """Whether 2.0's proxy gives out the page of this service, or there is no such proxy or page."""
    if said(SERVICES / PROXY / "only") != SIDE or not asked_for(name).get("page"):
        return True
    return str(SERVICES / name) in json.loads((V2 / "services" / PROXY / "role.json").read_text())["ro"]


def relayed(name):
    """The host's ports that a relay leads into the container while that has the service (lib/ports.nu)."""
    if name == PROXY:
        return [("tcp", port, "0.0.0.0" if scope == "lan" else "127.0.0.1") for port, _, scope in proxy_ports()]
    return [("udp", iroh_port(), "0.0.0.0")] if name == IROH and iroh_port() else []


def free_port(name, proto, port, address):
    """End the relay of this port, as only one can have it. The host service makes it again within a minute, unless 2.0 has the
    service by then. Whether the port is free now."""
    subprocess.run(["systemctl", "--user", "stop", f"claude-port-{home(name)[0]}-in-{proto}-{port}-*.service"])
    subprocess.run(["pkill", "-f", f"claude-ns relay [0-9]+ inbound {proto} {port} "])  # the unit ends only its first process

    def free():
        kind = socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM
        with contextlib.suppress(OSError), socket.socket(socket.AF_INET, kind) as sock:
            if proto == "tcp":  # past connections that have ended, but no program that listens
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind((address, port))
            return True
        return False

    return wait(free, 5)


def gpu():
    """The device nodes that this host has of what an editor draws with, and what mesa reads about them."""
    nodes = [str(path) for path in (Path("/dev/dri"), Path("/dev/udmabuf")) if path.exists()]
    cards = {str(link.resolve()) for link in Path("/sys/class/drm").glob("renderD*/device")}
    return nodes, ["/sys/dev/char", *sorted(cards)] if cards else []


def editor(slot, base):
    """An editor slot. Unlike a role it has all of ~/claude, as its container had, and what else that was given: the user's
    words, the secrets they type, their display and session bus. Not the roles' Claude state. Its packages are read-only."""
    config, home = trial.config(), Path.home()
    packages = editor_set(base)
    own = SERVICES / slot["service"]

    # what the manager's container starts is not to be written; each folder on the way is a mount too, so none can be moved away
    runs = [file for file in sorted(SERVICES.glob("*/run")) if file.is_file() and not file.is_symlink()]
    runs = [file for file in runs if not file.parent.is_symlink()]
    rw = [real(CLAUDE), real(SERVICES), *(file.parent for file in runs)]
    ro = [f"{LAUNCHER}/container:/opt/neomoon", *runs]
    # THE NIX DAEMON would go here, for the projects' environments and language servers: /nix/var/nix/daemon-socket. The
    # user has not decided on it (tracker 288), and through it whatever runs in here could build as the user
    ro.append("/nix/store")

    runtime = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}")
    display, words = runtime / "claude-wayland.d", home / ".local/state/neomoon/words"
    secrets, mirror = home / ".local/share/claude-secrets/inbox", home / ".local/state/neomoon-term/mirror"
    for folder in (display, words, secrets, mirror):
        folder.mkdir(parents=True, exist_ok=True)
    for folder in (secrets, secrets.parent):
        folder.chmod(0o700)
    rw.append(f"{secrets}:/run/claude-secrets")
    ro += [f"{display}:/run/claude-wayland.d", f"{words}:/run/neomoon-words", mirror]
    env = {}
    bus = runtime / "homun-bus"  # the filtered session bus, which the launcher makes
    if bus.is_dir():
        ro.append(f"{bus}:/run/neomoon-bus")
        env["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=/run/neomoon-bus/bus"

    for kind, mounts in zip((rw, ro), words_of_2_0()):
        kind += mounts

    # what the host's configuration says, as in a container
    shutil.copyfile(editor_slots.screen_file(), base / "screen.json")
    ro.append(f"{base}/screen.json:{editor_slots.MOUNT}")
    copies = {f"neomoon-roles/{file.name}": file for file in sorted((config / "roles").glob("*.json"))}
    copies |= {"claude-config.json": trial.HOST_CONFIG, "claude-agent.json": home / ".config/claude/agent.json"}
    for place, file in copies.items():
        if file.exists():  # a copy: the generation that the file belongs to may be collected
            copy = base / "host" / place
            copy.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(file, copy)
            ro.append(f"{copy}:/run/{place}")
    # by this file the launcher's programs know that they are not on the host
    (base / "nothing").touch()
    ro.append(f"{base}/nothing:/run/.containerenv")
    # its programs come from the checkout, as its Elisp does; a generation has only container/
    checkout = CLAUDE / "_tools/neomoon"
    env |= trial.stand_in()
    devices, about = gpu()
    return {
        "ro": [str(entry) for entry in ro + about],
        "rw": [str(entry) for entry in dict.fromkeys(rw)],
        "devices": devices,
        # a service that was removed or a card that was unplugged since then keeps no editor from starting
        "optional": [str(path) for path in (*runs, *(file.parent for file in runs), *about)],
        # it had none in its container
        "limits": {"memory": "infinity", "tasks": 4096, "cpus": f"0-{os.cpu_count() - 1}"},
        "run": HERE / "editor.sh",
        "env": env
        | trial.cargo([CLAUDE])
        | trial.author("editor", "editor@claude-editor.invalid")
        | {
            "CLAUDE_ROLE": "editor",
            "COLORTERM": "truecolor",
            "NEOMOON_EDITOR": str(packages),
            "NEOMOON_LAUNCHER": str(checkout if (checkout / "bin").is_dir() else LAUNCHER),
            "NEOMOON_ROLES_DIR": "/run/neomoon-roles",
            "NEOMOON_ROOT": str(CLAUDE),
            "NEOMOON_SLOT": slot["id"],
            "NEOMOON_SLOT_DIR": str(own),
            "NEOMOON_TASK_WHERE": "editor",
            "NEOMOON_TERM_MIRROR": str(mirror),
        },
    }


def asked_for(name):
    """What the host's configuration says of a service of the user's own; nothing of Neomoon's."""
    return trial.host_config().get("services", {}).get(name, {})


def own_service(name, base):
    """One of the user's own, from the host's configuration alone: its folder, what that names, and the internet if it says so.
    Its program is the `run` in its folder, as in the container. What any sandbox of a role keeps from writing, it does too:
    the user's words, the hooks of a repository, and what the manager's container starts."""
    asked, where = asked_for(name), f"programs.neomoon.services.{name}"
    own = ours(name)[0]
    if not os.access(real(own / "run"), os.X_OK):
        sys.exit(f"{where}: no program {own}/run")
    rw, ro, tools = trial.folders(asked.get("folders", []), f"{where}.folders")
    for whole in (SERVICES, SERVICES / "bus"):
        if trial.within(whole, [*rw, *ro]):
            sys.exit(f"{where}.folders: one holds all of {whole}, with sockets that take orders: name those in it that it needs")
    (base / "nothing").touch()
    fixed, masks = trial.hooks(rw)
    for box in [path for path in rw if path.parent == SERVICES / "bus"]:
        fixed += [(box, path) for path in ours(*words(box.name))]
    for folder in [path for path in rw if path.parent == SERVICES and path != own]:
        os.close(os.open(real(folder / "run"), os.O_CREAT | os.O_NOFOLLOW, 0o666))
        masks.append(f"{base}/nothing:{folder}/run")
    for top, path in fixed:
        path.mkdir(exist_ok=True)
        rw += map(Path, trial.below(top, path))
    path, env = [str(tool) for tool in tools], trial.stand_in()
    store = asked.get("packages")
    if store:
        keep_set(base, store)
        path.append(f"{store}/bin")
        env["NEOMOON_PACKAGES"] = store
    if asked.get("page"):  # the proxy's route, which goes to the socket `sock` while 2.0 has the service (services.sh)
        with open(own / "env", "a+", opener=no_link) as file:
            file.seek(0)
            text = file.read()
            if not re.search("^(PORT|SOCKET)=", text, re.M):
                file.write(("" if text.endswith("\n") or not text else "\n") + "SOCKET=sock\n")
    return {
        "ro": [f"{LAUNCHER}/container:/opt/neomoon", str(own / "run"), *masks]
        + [str(real(path)) for path in [*ro, *(path for _, path in fixed)]]
        + [str(path) for path in (closure(store) if store else [])],
        "rw": list(dict.fromkeys(str(path) for path in [own, *rw])),
        "network": asked.get("internet", False),
        "path": path,
        "run": HERE / "own.sh",
        "env": env,
        "limits": {"memory": asked.get("memory", "4G"), "tasks": 1024, "cpus": f"0-{os.cpu_count() - 1}"},
    }


ROWS = {"errwatch": errwatch, "usage-db": usage_db, "budget-governor": budget_governor, "scheduler": scheduler, "docs": docs}
ROWS |= {"agentstats": agentstats, "host-commits": host_commits, "take-in": take_in, "haiku": haiku}
ROWS |= {"metrics": metrics, "schedules": schedules, "graphs": graphs}
SLOTS = {slot["service"]: slot for slot in editor_slots.load()}
ROWS |= {name: functools.partial(editor, slot) for name, slot in SLOTS.items()} | {GATEWAY: gateway, IROH: iroh, PROXY: proxy}
OWN = {name: functools.partial(own_service, name) for name in trial.host_config().get("services", {}) if name not in ROWS}
ROWS |= OWN


def spec(name, base, mode):
    """The test role's spec with the service in claude's place, beside role.json: one that runs is in use."""
    base.mkdir(parents=True, exist_ok=True)
    file = base / "role.json.new"
    more = ROWS[name](base)
    # a row that builds has a Nix store of its own, and in its PATH the tools that `store` names, as those that `packages` does
    store = more.pop("store", "")
    tools = f"runtime util-linux gawk procps {store} {more.pop('packages', '')}"
    inside = "claude" if more.pop("with_claude", False) else "1"
    run("sh", HERE / "test-role.sh", base, mode, PROGRAM=inside, STORE=store, PACKAGES=tools, SPEC=str(file))
    made = json.loads(file.read_text())
    for key in ("claude", "model", "prompt"):
        made.pop(key, None)
    # its programs are the host's, read-only, also where it has a store
    if inside != "claude":
        made["ro"] = [entry for entry in made["ro"] if not entry.endswith(":/opt/claude")]
    made["ro"] += more.pop("ro") + [f"{real(HERE / 'service.sh')}:/opt/service.sh"]
    program = f"/opt/neomoon/services/{name}/run"
    if "run" in more:  # one of its own
        made["ro"].append(f"{real(more.pop('run'))}:/opt/run.sh")
        program = "/opt/run.sh"
    made["ro"] = list(dict.fromkeys(made["ro"]))  # packages of the user's may be tools of the generation too
    made["rw"] = (made["rw"] if store else []) + more.pop("rw")
    made["links"] |= more.pop("links", {})
    made["links"]["/usr/bin/env"] = str(Path(made["tools"]["cat"]).with_name("env"))
    made["env"]["PATH"] = ":".join(["/opt/neomoon/shims", *more.pop("path", []), made["env"]["PATH"]])
    made["env"] |= more.pop("env", {})
    home = base / "home/claude"
    if not home.is_symlink():
        home.parent.mkdir(exist_ok=True)
        home.symlink_to(CLAUDE)
    made |= {
        "role": name,
        "program": ["/bin/sh", "/opt/service.sh", str(SERVICES / name), program],
    }
    file.write_text(json.dumps(made | more, indent=2) + "\n")
    return file


def no_link(path, flags):
    """For `open` in a service's folder, where any role can put a link: it is not followed."""
    return os.open(path, flags | os.O_NOFOLLOW, 0o666)


def said(file):
    return file.read_text().strip() if file.exists() else ""


def wait(done, seconds):
    until = time.monotonic() + seconds
    while not done():
        if time.monotonic() > until:
            return False
        time.sleep(0.1)
    return True


def locked(turn):
    try:
        fcntl.flock(turn, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    return True


def its_slot(name):
    """The editor slot whose container has the service, None for one of the manager's."""
    return next(iter(SLOTS.values())) if name == GATEWAY else SLOTS.get(name)


def home(name):
    """The container that has the service when 2.0 has not, and what `only` says then."""
    slot = its_slot(name)
    return (slot["container"], "editor") if slot else ("claude-manager", None)


def is_down(name):
    ps = ["podman", "ps", "--filter", f"name=^{home(name)[0]}$", "--format", "{{.Names}}"]
    shown = subprocess.run(ps, stdout=subprocess.PIPE, text=True)
    return shown.returncode == 0 and not shown.stdout.strip()


def container(verb, name):
    """Ask its container; one that is down runs nothing, and goes by `only` when it starts."""
    return is_down(name) or subprocess.run(["podman", "exec", home(name)[0], "claude-services", verb, name]).returncode == 0


@contextlib.contextmanager
def between(own):
    """Once what the service has under way is done, and while it can begin nothing: a copy that ends in here cuts no note. It
    holds its file `busy` for as long as it works on one. One that never lets go is ended all the same."""
    if not (own / "busy").exists():
        yield
        return
    with open(own / "busy", "a", opener=no_link) as busy:
        wait(lambda: locked(busy), NOTE)
        yield


def belongs(name, side):
    """Write whose the service is; None is the manager's container."""
    only = real(SERVICES / name) / "only"
    if side is None:
        only.unlink(missing_ok=True)
        return
    new = only.with_name("only.new")
    new.unlink(missing_ok=True)
    with open(new, "x") as made:  # O_EXCL: not through a link either
        made.write(f"{side}\n")
    new.replace(only)


def frames(name):
    if name in SLOTS:
        slot = SLOTS[name]["name"]
        print(f"the open frames of the editor {slot} close now; `neom emacs {slot}` opens one again", flush=True)


def log_from(log, size):
    """The log since it had this size, from the start of 2.0's last copy on; empty before that. The container's copy may still
    write how it ended."""
    text = log.read_bytes() if log.exists() else b""
    text = text[size if len(text) >= size else 0 :].decode(errors="replace")
    return text[text.rfind("claude-services: starting ") :] if "claude-services: starting " in text else ""


def start(name):
    own = real(SERVICES / name)
    if not own.is_dir():
        sys.exit(f"no {own}: {home(name)[0]} makes it")
    only, pid, ready, log = own / "only", own / "pid", own / "ready", own / "log"
    neomoon, base = program(), V2 / "services" / name
    new = spec(name, base, "unit")
    role = new.with_name("role.json")
    before = role.read_text() if said(only) == SIDE and role.exists() else None
    size = log.stat().st_size if log.exists() else 0

    def ended():
        return re.search("^claude-services: exit ", log_from(log, size), re.M)

    def answers():
        return start_watch.answers(str(own / "socket"), start_watch.ASK)

    def hand_over():
        """Why it failed, if it did."""
        with open(own / "turn", "a", opener=no_link) as turn:
            # the new copy waits for this lock, so that both are never at work
            theirs = said(only) != SIDE or said(pid) not in ("", SIDE)
            if theirs and not locked(turn):
                sys.exit(f"2.0 runs {name}, though its files say otherwise: `service.py {name} stop` first")
            ready.unlink(missing_ok=True)
            if not theirs:
                frames(name)
            else:
                for proto, port, address in relayed(name):
                    if not free_port(name, proto, port, address):
                        return f"another program of this host holds the {proto.upper()} port {port}"
            # it ends 2.0's copy, where that runs
            with contextlib.nullcontext() if theirs else between(own):
                if not theirs:  # what a handover that was cut off left in the container, or a later sign-in there
                    pass_sign_in(name, True)
                run(neomoon, "start", STATE, name, role, "--new", new)
            if not wait(ready.exists, PATIENCE):
                return "it cannot work there"
            if theirs:
                frames(name)
                belongs(name, SIDE)
                with between(own):
                    stopped = container("stop", name)
                if not stopped:
                    belongs(name, home(name)[1])
                    return "the container's copy does not stop"
                pass_sign_in(name, True)
                pid.unlink(missing_ok=True)
        if not wait(lambda: said(pid) == SIDE or ended(), PATIENCE):
            return "it did not take its turn"
        if name in SLOTS:
            wait(lambda: answers() or ended(), ANSWER)
            if ended():
                return "its daemon ended before it answered"
            if not answers():
                return f"its daemon does not answer on its socket after {ANSWER} s"
        if name in OWN and wait(ended, STEADY):  # its `run` has no `check`, which would have said so
            return "it ended at once"
        if name in (GATEWAY, "graphs") or asked_for(name).get("page"):
            wait(lambda: http_answers(own) or ended(), PATIENCE)
            return None if http_answers(own) else "it does not answer on its socket"
        if name == PROXY:
            wait(lambda: proxy_answers() or ended(), PATIENCE)
            return None if not ended() and proxy_answers() else "it does not answer on its ports"
        if name == IROH:
            wait(lambda: "\nneomoon-iroh: node " in log_from(log, size) or ended(), PATIENCE)
            if "\nneomoon-iroh: node " not in log_from(log, size):
                return "its node does not start"
            # a host that is offline keeps what it has: nothing says yet that the node can work there
            return "it reaches no relay" if theirs and "no home relay yet" in log_from(log, size) else None
        return haiku_fails(own) if name == "haiku" else None

    def works(back):
        """Hand it over; if that fails, say why and what it goes `back` to."""
        try:
            failed = hand_over()
        except KeyboardInterrupt:  # else a daemon that hangs would keep the slot
            failed = "interrupted"
        except OSError as error:
            failed = str(error)
        if failed:
            print(f"{name}: {failed}; back to {back} (why: journalctl --user -u 'neomoon-{name}-*' -n 20)", file=sys.stderr)
            for line in log_from(log, size).splitlines()[-5:]:
                print(f"  {line}", file=sys.stderr)
        return not failed

    if works("the copy before" if before else "the container"):
        print(f"2.0 runs {name}")
        return
    if before:
        new.write_text(before)
        size = log.stat().st_size if log.exists() else 0
        if works("the container"):
            env = json.loads(before)["env"]
            packages = env.get("NEOMOON_EDITOR") or env.get("NEOMOON_PACKAGES")
            if packages:
                keep_set(base, packages)
            sys.exit(1)
    stop(name)
    sys.exit(1)


def stop(name):
    own, (its, side) = real(SERVICES / name), home(name)
    # one that has no run is refused, which the lock then says better
    with between(own):
        subprocess.run([str(program()), "stop", str(STATE), name])
    with open(own / "turn", "a", opener=no_link) as turn:
        if not wait(lambda: locked(turn), PATIENCE):
            sys.exit(f"2.0's copy of {name} still runs: nothing is changed")
        pass_sign_in(name, False)
        belongs(name, side)
        if said(own / "pid") == SIDE:
            (own / "pid").unlink()
    if (own / "disabled").exists():  # as for the container's own start; the gateway's goes with the first pairing
        print(f"{its} has {name}, which is switched off there (`disabled` in its folder)")
        return
    if is_down(name):
        slot = its_slot(name)
        word = slot["name"] if slot else "services"
        print(
            f"{name} is {its}'s again, which is down: the host service starts it within a minute, or `neom start {word}`"
        )
        return
    if not container("start", name):
        sys.exit(f"{its} does not start {name}: claude-services logs {name} there")
    print(f"{its} has {name}")


def main(*args):
    verb = args[1] if len(args) > 1 else "start"
    if not args or verb not in ("start", "stop", "spec") or len(args) > 2 + (verb == "spec"):
        sys.exit(f"service.py {' | '.join(ROWS)} [start | stop | spec <folder>]")
    if verb == "spec":
        new = spec(args[0], Path(args[2]).absolute(), "plain")
        print(f"spec: {new.replace(new.with_name('role.json'))}")
    elif verb == "stop":
        frames(args[0])
        stop(args[0])
    else:
        start(args[0])
        if not shows(args[0]):  # a page that is new in the host's configuration
            start(PROXY)


if __name__ == "__main__":
    if sys.argv[1:] == ["list"]:
        sys.exit(print(*(name for name in ROWS if name not in SLOTS), sep="\n"))
    if sys.argv[1:] and sys.argv[1] not in ROWS:
        sys.exit(f"{sys.argv[1]} has not moved: 2.0 can run {', '.join(ROWS)}")
    main(*sys.argv[1:])
