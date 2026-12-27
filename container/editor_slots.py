"""The editor's slots, the one Python reader (and, for sh, the CLI below).

A slot is {name, id, service, bus, container, code}: `id` is the daemon's $NEOMOON_SLOT and what its
registry reports, `code` is `live` (takes live reloads) or `promoted` (takes promotes, runs the good
checkout). The shipped ones are editor-slots.json beside this file. More come from the host config
(neomoon.slots); the launcher publishes the table it resolved to ~/claude/.services/editor/slots.json.
Every container can write that file, so only the name and code of an added slot are taken from it:
the rest is derived from the name, and a shipped slot is never redefined. The order matters: the
first slot is the default of `editor/use`.

editor_slots.py code <service dir>    print `live` or `promoted` (nothing for no slot)
"""

import json
import os
import re
import sys

SHIPPED = os.path.join(os.path.dirname(os.path.realpath(__file__)), "editor-slots.json")
NAME = re.compile(r"[a-z](?:[a-z0-9-]{0,22}[a-z0-9])?")
# the last five are entries of .services/editor/, where a slot's ui/ goes under its own id
RESERVED = ("gnu", "all", "live", "editor", "emacs", "none", "active", "good", "log", "servers", "use")
CODES = ("live", "promoted")


def words(slot):
    """The words that name SLOT: its name, and the older ones."""
    return [slot["name"], slot["id"], slot["bus"], *slot.get("aliases", [])]


def find(slots, word):
    return next((s for s in slots if word in words(s)), None)


def by_service(slots, service):
    """The slot whose service directory is named SERVICE (a path's last part counts)."""
    name = os.path.basename(str(service))
    return next((s for s in slots if s["service"] == name), None)


def names(slots):
    return [s["name"] for s in slots]


def load(services=None):
    """The shipped slots, then the added ones of SERVICES' published table."""
    services = str(services or os.path.expanduser("~/claude/.services"))
    with open(SHIPPED) as f:
        slots = json.load(f)
    try:
        with open(os.path.join(services, "editor", "slots.json")) as f:
            published = json.load(f)
    except (OSError, ValueError):
        published = []
    for entry in published if isinstance(published, list) else []:
        if not isinstance(entry, dict):
            continue
        name, code = entry.get("name"), entry.get("code")
        code = "live" if code is None else code
        taken = [w for s in slots for w in words(s)]
        if isinstance(name, str) and NAME.fullmatch(name) and name not in (*RESERVED, *taken) and code in CODES:
            slots.append({"name": name, "id": name, "service": f"claude-neomacs-{name}", "bus": name,
                          "container": f"claude-emacs-{name}", "code": code})
    return slots


def code(slot, services=None):
    """SLOT's code now: a file `stable` in its service directory makes it `promoted`."""
    services = str(services or os.path.expanduser("~/claude/.services"))
    return "promoted" if os.path.exists(os.path.join(services, slot["service"], "stable")) else slot["code"]


def dev(slots, services, active_service):
    """The development slot while ACTIVE_SERVICE is the user's: the first live slot that is not it,
    else the first other one."""
    others = [s for s in slots if s["service"] != active_service]
    return next((s for s in others if code(s, services) == "live"), others[0])


def main(argv):
    if len(argv) != 2 or argv[0] != "code":
        sys.exit("usage: editor_slots.py code <service dir>")
    directory = os.path.abspath(argv[1])
    services = os.path.dirname(directory)
    slot = by_service(load(services), directory)
    if slot:
        print(code(slot, services))


if __name__ == "__main__":
    main(sys.argv[1:])
