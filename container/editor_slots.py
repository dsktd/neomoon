"""The editor's slots, the one Python reader of screen.json (and, for sh, the CLI below).

A slot is {name, id, service, bus, container, code, roles}: `id` is the daemon's $NEOMOON_SLOT and
what its registry reports, `code` is `live` (takes live reloads) or `good` (takes promotes, runs the
good checkout). nix/screen.nix renders the file from the host's config, which run.nu mounts read-only
at /run/neomoon-screen.json; without one, screen.json beside this file. The order matters: the first
slot is the default of `editor/use`.

editor_slots.py code|roles <service dir>    print the slot's code, or its roles comma-separated
                                            (nothing for no slot)
"""

import json
import os
import sys

SHIPPED = os.path.join(os.path.dirname(os.path.realpath(__file__)), "screen.json")
MOUNT = "/run/neomoon-screen.json"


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


def screen_file():
    """NEOMOON_SCREEN_JSON, else the mounted one, else the switch's, else the shipped one."""
    config = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    paths = (os.environ.get("NEOMOON_SCREEN_JSON"), MOUNT, os.path.join(config, "neomoon", "screen.json"))
    return next((p for p in paths if p and os.path.exists(p)), SHIPPED)


def load():
    with open(screen_file()) as f:
        return json.load(f)["slots"]


def dev(slots, active_service):
    """The development slot while ACTIVE_SERVICE is the user's: the first live slot that is not it,
    else the first other one."""
    others = [s for s in slots if s["service"] != active_service]
    return next((s for s in others if s["code"] == "live"), others[0])


def main(argv):
    if len(argv) != 2 or argv[0] not in ("code", "roles"):
        sys.exit("usage: editor_slots.py code|roles <service dir>")
    slot = by_service(load(), os.path.abspath(argv[1]))
    if slot:
        print(slot["code"] if argv[0] == "code" else ",".join(slot["roles"]))


if __name__ == "__main__":
    main(sys.argv[1:])
