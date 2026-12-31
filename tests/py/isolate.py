"""Imported first by every test module: no test can reach a live spool. HOME points at a temp
dir, so ~/claude/.services (approve, host requests, questions, asks, todos...) is a scratch copy;
the bus has its own variables (neom-msg reads NEOMOON_BUS, the channel NEOMOON_BUS_DIR)."""

import atexit
import os
import shutil
import tempfile

import tmpsafe  # noqa: F401

REAL_HOME = os.environ.get("HOME", "")
HOME = tempfile.mkdtemp(prefix="neom-test-home-")
os.environ.setdefault(
    "XDG_CONFIG_HOME", f"{REAL_HOME}/.config"
)  # git identity for tests that commit
os.environ["HOME"] = HOME
BUS = os.path.join(HOME, "bus")
os.makedirs(BUS)
os.environ["NEOMOON_BUS"] = os.environ["NEOMOON_BUS_DIR"] = BUS
os.environ.pop("NEOMOON_SPEAKER", None)  # this host's own choice, not the shipped default
os.environ.pop("MECHANIC_CHECKS", None)  # the operator's 2.0 sandbox sets it
atexit.register(shutil.rmtree, HOME, ignore_errors=True)


def _neomoond():
    """The neomoond under test: $NEOMOOND, else the checkout's cargo build, else the target-dir of
    the user's cargo config (Neomoon containers build there)."""
    if os.environ.get("NEOMOOND"):
        return os.environ["NEOMOOND"]
    local = os.path.join(os.path.dirname(__file__), "../../core/neomoond/target/debug/neomoond")
    try:
        import tomllib

        with open(f"{REAL_HOME}/.cargo/config.toml", "rb") as f:
            target = tomllib.load(f).get("build", {}).get("target-dir")
    except (OSError, ValueError):
        target = None
    return os.path.join(target, "debug/neomoond") if target and not os.path.exists(local) else local


NEOMOOND = _neomoond()  # tests that need it skip when it does not exist
