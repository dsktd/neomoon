"""python3 gate.py <dir> fast | help: bin/neom-gate in a sandbox of its own, inside that of the service take-in (NEOMOON_GATE
there, service.py). The gate runs code of another host before it is on main. That code sees what the service does, but for
~/claude/.services, and has the network; it writes a join's worktree, the Nix store, a home of its own and /tmp, no more.
A process it leaves behind ends with it."""

import subprocess
import sys
from pathlib import Path

GATE = Path(__file__).resolve().parents[3] / "bin/neom-gate"
HOME = Path.home()


def main(tree, *more):
    home = HOME / "gate"
    home.mkdir(exist_ok=True)
    walls = ["bwrap", "--unshare-user", "--uid", "1000", "--gid", "100", "--unshare-pid", "--unshare-ipc", "--die-with-parent"]
    walls += ["--new-session", "--ro-bind", "/", "/", "--dev", "/dev", "--tmpfs", "/tmp", "--bind", "/nix", "/nix"]
    walls += ["--proc", "/proc"]  # its own processes: the sandbox of a Nix build looks for them there
    walls += ["--tmpfs", (HOME / "claude/.services").resolve()]
    walls += ["--unsetenv", "GIT_COMMON_DIR"]  # what it runs may make repositories of its own
    if tree != "help":
        tree = Path(tree).resolve()  # the link to it is in the home that is covered
        if tree.parents[1].name == "joins":  # never the checkout, which it is given too; git goes where the file .git says
            walls += ["--bind", tree, tree, "--ro-bind", tree / ".git", tree / ".git"]
    walls += ["--bind", home, HOME, "--chdir", HOME, "--"]
    done = subprocess.run([*walls, "python3", GATE, tree, *more], capture_output=True, text=True)
    # with the tree's name: what main's own gate says too would let a join through that nothing has looked at
    if done.returncode and not done.stdout.strip():
        done.stdout = f"{tree}: the gate did not run: {done.stderr.strip()[-300:]}\n"
    print(done.stdout, end="")
    return done.returncode


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
